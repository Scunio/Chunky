import CoreData
import SwiftUI

/// Root of the app. It's the only place where navigation diverges between platforms:
/// the rest of the views don't know which system they're running on.
struct ContentView: View {
    #if !os(tvOS)
    @State private var selection: LibrarySelection = .all
    #if os(iOS)
    /// Above both layouts, so the reader stays open when the window changes size class.
    @State private var readerPresenter = ReaderPresenter()
    #endif
    /// Open or closed as it was left: closing the sidebar to read the grid full width and
    /// finding it open again at every launch was a chore. Only the user's choice is kept
    /// (closed = `.detailOnly`); anything else opens it as before.
    @State private var columnVisibility: NavigationSplitViewVisibility =
        UserDefaults.standard.bool(forKey: ContentView.sidebarCollapsedKey) ? .detailOnly : .all
    static let sidebarCollapsedKey = "sidebarCollapsed"
    #endif
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    @EnvironmentObject private var viewModel: LibraryViewModel
    @Environment(\.managedObjectContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var tracker = ICloudDownloadTracker.shared

    /// Coalesces updates to `tracker.allRelativePaths`: during the initial gathering of a
    /// non-trivial iCloud library, `NSMetadataQuery` publishes many incremental updates
    /// in rapid succession — without waiting for them to settle, each one
    /// would trigger a full library rescan.
    @State private var debounceTask: Task<Void, Never>?
    /// Safety net on top of `NSMetadataQuery`'s live updates: in practice the
    /// query doesn't always notify a change that happened while the app was in the background, so
    /// a low-frequency periodic rescan covers that case without relying on the event alone.
    @State private var periodicRescanTask: Task<Void, Never>?
    /// CloudKit's remote changes arrive in bursts of notifications: as with the tracker,
    /// a single deduplication pass after they've settled down.
    @State private var deduplicationTask: Task<Void, Never>?
    /// Same logic for comics that finish downloading from iCloud: see
    /// `scheduleDebouncedPlaceholderBackfill`.
    @State private var placeholderBackfillTask: Task<Void, Never>?

    var body: some View {
        rootNavigation
            // Started only once for the entire lifetime of the app (the query is inert if iCloud
            // isn't active): stopping and restarting it when entering/leaving the reader would force
            // a new gathering phase every time.
            .onAppear {
                // UI-test fixtures are written before the root view appears. Scan them now
                // regardless of whether the user's library lives locally or in iCloud.
                if CommandLine.arguments.contains(UITestSeed.launchArgument)
                    || CommandLine.arguments.contains(UITestSeed.multiLaunchArgument) {
                    // The fixtures are written into local Documents (the app's iCloud
                    // library may be elsewhere). Queue adoption then an additive scan on
                    // the same serial worker so the comic is registered before UI queries.
                    viewModel.adoptFilesDroppedInDocuments(context: context)
                    viewModel.rebuildLibrary(context: context)
                }
                UITestSeed.seedRemoteAccountIfRequested(in: context)
                #if DEBUG
                CloudKitSchemaSeed.seedIfRequested(in: context)
                #endif
                ICloudDownloadTracker.shared.start()
                RemoteProgressSync.logAccountStatus()
                // Once per process (guarded inside), however many library windows exist.
                RemoteProgressSync.startObservingAccountChanges()
                // Crea una volta la subscription ai cambi della zona progressi: da qui
                // in poi gli update dell'altro dispositivo arrivano via silent push
                // (fetch immediato) invece che solo al poll ogni ~3 minuti.
                RemoteProgressSync.ensurePushSubscription()
                // Catches imports that landed while the app was closed (the remote-change
                // notification above only fires while we're alive to observe it).
                MirrorHistoryLogger.logNewImports(in: context)
                // A move between iCloud Drive and the device cut short by the app being killed:
                // finished first (same serial worker), before the Documents adoption below could
                // carry the file in flight back to iCloud, and before the rebuild judges the comic.
                viewModel.finishInterruptedLocationMove(context: context)
                #if os(macOS)
                // One pass per launch, *before* the rebuild is queued (same serial worker):
                // comics imported while iCloud Drive was off sit in the sandbox's local
                // Documents, and once the root is the ubiquity container their records point
                // at files the rebuild can't see. Moving them in first keeps those records
                // valid. A no-op when there's nothing there; when iCloud is off, local
                // Documents *is* the root and this only registers unknown files.
                viewModel.adoptFilesDroppedInDocuments(context: context)
                #endif
                syncSyncFolderIfNeeded()
                adoptFilesDroppedInDocuments()
                viewModel.deduplicateLibrary(context: context)
                // At startup the metadata query starts from scratch, so its first
                // update is always a growth and doesn't trigger anything: a comic downloaded
                // from the Files app while Chunky was closed would stay without a cover until the
                // next download. This pass is a no-op when there are no placeholders.
                viewModel.backfillPlaceholderMetadata(context: context)
                startPeriodicRescan()
            }
            .onDisappear {
                debounceTask?.cancel()
                periodicRescanTask?.cancel()
                deduplicationTask?.cancel()
                placeholderBackfillTask?.cancel()
            }
            // Duplicates don't only originate here: the other device with the same account creates
            // its own record for the same file, and it arrives via CloudKit. This is the notification
            // that signals the arrival of remote changes — the sync folder can also be
            // disabled, so hooking into `rebuildLibrary` alone isn't enough.
            .onReceive(NotificationCenter.default.publisher(for: .NSPersistentStoreRemoteChange)) { _ in
                scheduleDebouncedDeduplication()
                scheduleDebouncedPlaceholderBackfill()
                MirrorHistoryLogger.logNewImports(in: context)
            }
            // CloudKit import/export lifecycle (mirrored store): the only visibility into
            // whether progress actually leaves/enters this device. Logged (end events only,
            // not begins) so Diagnostica can tell "never sent" apart from "never received".
            .onReceive(NotificationCenter.default.publisher(
                for: NSPersistentCloudKitContainer.eventChangedNotification
            )) { notification in
                guard let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                    as? NSPersistentCloudKitContainer.Event,
                    event.endDate != nil
                else { return }
                let kind: String
                switch event.type {
                case .setup: kind = "setup"
                case .import: kind = "import"
                case .export: kind = "export"
                @unknown default: kind = "sconosciuto"
                }
                if event.succeeded {
                    // Successes aren't logged: they happen on every sync and said nothing new.
                    // Failures below are, with CloudKit's per-record detail.
                    // The first startup backfill can run before CloudKit has downloaded the
                    // library rows. Re-run after a completed import so local covers are built
                    // as soon as their records and iCloud files are both available.
                    if event.type == .import {
                        scheduleDebouncedPlaceholderBackfill()
                    }
                } else {
                    DiagnosticLog.log("CloudKit \(kind) fallito: \(event.error.map(CloudKitErrorSummary.describe) ?? "?")")
                }
            }
            // ContentView is the root that's always alive for the whole session: updates to
            // `allRelativePaths` trigger the rescan here regardless of what the user
            // is currently looking at, instead of depending on a specific screen being open.
            .onChange(of: tracker.allRelativePaths) { _, _ in
                scheduleDebouncedSync()
                // The initial iCloud metadata gathering can finish after the startup
                // backfill. Retry when the query reveals its files, including files that
                // are already local and therefore never appear in pendingRelativePaths.
                scheduleDebouncedPlaceholderBackfill()
            }
            // A comic that stops being "to download" is a file that just arrived
            // locally: this is the moment to open it and extract its cover and page count, which
            // weren't available at registration time (see `registerComic`). Only the
            // shrinking of the set is watched: when it grows, new placeholders have appeared, and
            // there's nothing to read there.
            .onChange(of: tracker.pendingRelativePaths) { previous, current in
                guard !previous.subtracting(current).isEmpty else { return }
                scheduleDebouncedPlaceholderBackfill()
            }
            #if os(macOS)
            // On macOS `scenePhase` doesn't flip when the user just switches back to the app from
            // another one (the window stays "active"), so the fetch above never ran on return:
            // progress made on the iPhone only arrived with the 3-minute rescan.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                RemoteProgressSync.resumePush()
                RemoteProgressSync.flushPush()
                RemoteProgressSync.fetchAndApply(in: context)
            }
            #endif
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                syncSyncFolderIfNeeded()
                // The moment when files dragged from the Finder may have appeared is
                // exactly this one: the user copies them while the app is in the background and then reopens it.
                adoptFilesDroppedInDocuments()
                viewModel.deduplicateLibrary(context: context)
                viewModel.backfillPlaceholderMetadata(context: context)
                // Pages read while there was no network go out first, then the other devices' progress
                // comes in (an unsent local page is newer than the server's, so order is harmless,
                // but this way the server is current as early as possible).
                RemoteProgressSync.resumePush()
                RemoteProgressSync.flushPush()
                RemoteProgressSync.pushRecentProgress(in: context)
                // Progress made on other devices while away (throttled internally).
                RemoteProgressSync.fetchAndApply(in: context)
            }
    }

    private func scheduleDebouncedSync() {
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            syncSyncFolderIfNeeded()
        }
    }

    /// As with the other hooks into `NSMetadataQuery`: when downloading several comics together
    /// the files become local one after another, and without waiting for the burst to settle each
    /// single arrival would trigger a pass over the entire library.
    private func scheduleDebouncedPlaceholderBackfill() {
        placeholderBackfillTask?.cancel()
        placeholderBackfillTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            viewModel.backfillPlaceholderMetadata(context: context)
        }
    }

    private func scheduleDebouncedDeduplication() {
        deduplicationTask?.cancel()
        deduplicationTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            viewModel.deduplicateLibrary(context: context)
        }
    }

    /// iOS only: on macOS there's no File Sharing and the app's Documents folder isn't
    /// a destination the user can drag something into.
    private func adoptFilesDroppedInDocuments() {
        #if os(iOS)
        viewModel.adoptFilesDroppedInDocuments(context: context)
        #endif
    }

    private func syncSyncFolderIfNeeded() {
        #if os(tvOS)
        // No ubiquity container on tvOS: shared comics synced from other devices are kept and
        // hidden by the rebuild (never deleted: the deletion would reach those devices), and
        // the comics kept here are judged against the local folder.
        viewModel.rebuildLibrary(context: context, cloudKnownPaths: [])
        #else
        // Always, not only with iCloud available: comics kept on this device need the same
        // reconcile (files deleted from Files/Finder, files added there), and without iCloud Drive
        // the rebuild keeps the shared comics it can't see instead of judging them.
        // Whenever iCloud is available the shared library lives in the iCloud container, and
        // gating the reconcile on a toggle that defaulted to off left comics deleted from iCloud
        // Drive in the library forever (and synced them, fileless, to every other device).
        // Deletions are still guarded: unknown cloud state → add-only, and `MissingFileGrace`
        // delays removing anything that just went missing.
        // `nil` finché la query sta ancora censendo (avvio a freddo, dopo un
        // aggiornamento di iOS): il rebuild aggiunge soltanto, senza cancellare ciò che
        // in cloud esiste ma in locale non si vede ancora.
        viewModel.rebuildLibrary(context: context, cloudKnownPaths: tracker.trustedPathsForRebuild)
        #endif
    }

    private func startPeriodicRescan() {
        periodicRescanTask?.cancel()
        periodicRescanTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 180_000_000_000) // 3 minutes
                guard !Task.isCancelled else { return }
                syncSyncFolderIfNeeded()
                // Re-picks up files that adoption had skipped because the Finder was still
                // copying them: without this, staying in the foreground during a long transfer
                // would leave them out of the library until the app restarts.
                adoptFilesDroppedInDocuments()
                // Retry cover extraction for iCloud files whose local materialization
                // completed without a pending-download transition while Chunky was active.
                viewModel.backfillPlaceholderMetadata(context: context)
                // No true background execution on any platform this app ships on: remote
                // accounts (SMB/WebDAV/OPDS) only get scanned while the app is open and in the
                // foreground, same limitation as the rest of this loop.
                await RemoteAccountScanner.scanAllEnabledAccounts(context: context)
                // Freshly scanned library = the right moment to match fetched progress
                // records against local comics (forced: scans run at most every ~3 min).
                RemoteProgressSync.fetchAndApply(in: context, force: true)
            }
        }
    }

    @ViewBuilder
    private var rootNavigation: some View {
        #if os(macOS)
        // On Mac the library lives in the main window and the sidebar lists the series.
        NavigationSplitView(columnVisibility: $columnVisibility) {
            LibrarySidebarView(selection: $selection)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 340)
        } detail: {
            LibraryView(selection: selection)
                .navigationSplitViewColumnWidth(min: 520, ideal: 900)
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: columnVisibility) { _, visibility in rememberSidebar(visibility) }
        #elseif os(tvOS)
        TVRootTabView()
        #else
        Group {
        if horizontalSizeClass == .regular {
            // iPad with room for it: the same sidebar as the Mac (sources, series), so a large
            // NAS import has its own place instead of a toolbar menu.
            NavigationSplitView(columnVisibility: $columnVisibility) {
                LibrarySidebarView(selection: $selection)
            } detail: {
                NavigationStack {
                    LibraryView(selection: selection)
                }
            }
            .onChange(of: columnVisibility) { _, visibility in rememberSidebar(visibility) }
        } else {
            NavigationStack {
                LibraryView()
            }
        }
        }
        .modifier(ReaderPresentation(presenter: readerPresenter))
        #endif
    }
}

#if !os(tvOS)
private extension ContentView {
    func rememberSidebar(_ visibility: NavigationSplitViewVisibility) {
        UserDefaults.standard.set(visibility == .detailOnly, forKey: Self.sidebarCollapsedKey)
    }
}
#endif

#Preview {
    let controller = PersistenceController(inMemory: true)
    return ContentView()
        .environment(\.managedObjectContext, controller.container.viewContext)
        .environmentObject(LibraryViewModel())
}

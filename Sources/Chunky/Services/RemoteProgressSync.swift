import CloudKit
import CoreData
import Foundation
#if os(macOS)
import Security
#endif

#if canImport(UIKit)
import UIKit
#endif

/// Syncs reading progress across devices, Infuse-style: only lightweight progress
/// records travel via the app's CloudKit private database.
/// Two populations share this engine and its zone:
/// - remote-library comics (SMB/WebDAV/OPDS): files stay on the share, keyed by
///   `RemoteProgressSyncKey` (deterministic on every device);
/// - iCloud-library comics: files already sync via Drive in the shared ubiquity
///   container, so `relativePath` is identical on every device and needs no pairing —
///   the key is `localLibrarySyncKey` + `relativePath`. This covers what the Core Data
///   mirror can't: near-realtime progress (~10s + manual flush/fetch) instead of
///   Apple's opaque minute-scale latency, with logs showing who wrote which page last.
///
/// Why a separate mechanism instead of relying on the existing Core Data mirroring:
/// remote-sourced comics live in the local-only store that is never mirrored
/// (`ComicEntity.create`), and their `sourceAccountID` is a per-device random UUID that
/// cannot match anywhere else. So progress travels as explicit `CKRecord`s keyed by
/// `RemoteProgressSyncKey` (deterministic on every device), in a dedicated zone.
///
/// Deliberately best-effort and silent: like `RemoteAccountScanner` (which never fails
/// outward), every CloudKit error is logged via `DiagnosticLog` and never surfaced —
/// sync degrades to "this device only" instead of breaking reading.
///
/// Threading: only `snapshots(of:)` / `requestPush(_:)` are `@MainActor` (they read
/// managed objects) — call them via `Task { @MainActor in }` from synchronous UI code,
/// the same idiom used for `RemoteAccountScanner` (see `RemoteBrowserView`). Everything
/// else (`flushPush`, `fetchAndApply`, …) is thread-safe by construction and callable
/// from anywhere: snapshots are value types captured on main before any queue hop, so
/// nothing managed crosses threads.
///
/// CloudKit I/O itself is intentionally unit-untestable (needs entitlements + network);
/// every *decision* (keys, record names, last-writer-wins) lives in the pure
/// `RemoteProgressSyncKey` and is covered by `RemoteProgressSyncKeyTests`.
enum RemoteProgressSync {
    // MARK: - Configuration

    /// Explicit (not `CKContainer.default()`): the app has exactly one container, but the
    /// default one is resolved from entitlements order — spelling it out removes doubt.
    /// Present in all three targets' entitlements (tvOS: CloudKit only, no Drive).
    static let containerIdentifier = "iCloud.com.scunio.Chunky"
    /// Custom zone (not the default one): only custom zones support change tokens, which
    /// is what makes fetch incremental instead of a full query every time.
    static let zoneName = "RemoteProgress"
    static let recordType = "RemoteReadingProgress"
    static let defaultsTokenKey = "ckRemoteProgressZoneToken"
    /// Flag: la `CKRecordZoneSubscription` è già stata salvata lato server (una volta
    /// basta, resta lì finché la zona esiste).
    static let subscriptionSavedKey = "ckRemoteProgressSubscriptionSaved"
    /// ID fisso della subscription: ri-salvarla è un upsert idempotente.
    static let pushSubscriptionID = "remote-progress-changes"

    /// Whether a remote notification payload comes from our progress subscription. Matched by
    /// subscription ID first: it's what we registered and `CKNotification` reads it reliably,
    /// while `recordZoneID` comes back nil for payloads whose zone keys it doesn't recognise —
    /// a zone-name-only check would then drop our pushes silently. Pure, so it's unit-tested.
    static func isProgressPush(_ userInfo: [AnyHashable: Any]) -> Bool {
        var dict: [String: NSObject] = [:]
        for (key, value) in userInfo {
            guard let key = key as? String, let value = value as? NSObject else { continue }
            dict[key] = value
        }
        // `note as?` senza optional binding: l'inizializer è failable solo su alcuni
        // SDK, il cast condizionale funziona in entrambi i casi.
        let note = CKNotification(fromRemoteNotificationDictionary: dict)
        if note?.subscriptionID == pushSubscriptionID { return true }
        return (note as? CKRecordZoneNotification)?.recordZoneID?.zoneName == zoneName
    }
    /// Sync key for iCloud-library comics (see the enum docs). Disjoint by construction
    /// from every remote key: derived ones start with `smb/`, `webdav/` or `opds/`,
    /// manual overrides with `custom/`.
    static let localLibrarySyncKey = "icloud-library"

    /// Manual pairing-key override, stored in UserDefaults per account UUID — deliberately
    /// *not* a Core Data attribute, so adding it needs no model migration (and it never
    /// touches the CloudKit-mirrored store). Keyed by the account's stable per-device id:
    /// deleting and re-adding the account loses the override, by design (fail-closed).
    static func overrideDefaultsKey(forAccountID id: UUID) -> String {
        "remoteProgressSyncKeyOverride_" + id.uuidString
    }

    /// Raw override text ("" when unset). Normalization happens in
    /// `RemoteProgressSyncKey.effectiveAccountSyncKey`, so readers never diverge.
    static func syncKeyOverride(forAccountID id: UUID) -> String {
        UserDefaults.standard.string(forKey: overrideDefaultsKey(forAccountID: id)) ?? ""
    }

    /// Persists the override; a blank value removes it (back to the derived key).
    static func setSyncKeyOverride(_ override: String, forAccountID id: UUID) {
        let key = overrideDefaultsKey(forAccountID: id)
        if override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(override, forKey: key)
        }
    }

    static func clearSyncKeyOverride(forAccountID id: UUID) {
        UserDefaults.standard.removeObject(forKey: overrideDefaultsKey(forAccountID: id))
    }

    /// The key actually used for matching: manual override when set, derived otherwise.
    /// Nil only when the account has no usable derived identity (fail-closed).
    static func effectiveSyncKey(for account: RemoteAccountEntity) -> String? {
        guard let descriptor = RemoteProgressSyncKey.descriptor(for: account),
              let id = account.id
        else { return nil }
        return RemoteProgressSyncKey.effectiveAccountSyncKey(
            descriptor: descriptor, override: syncKeyOverride(forAccountID: id)
        )
    }

    // MARK: - Push

    /// Value-type capture of a comic's progress, taken on main before any queue hop.
    struct Snapshot: Sendable {
        let recordName: String
        let accountSyncKey: String
        let serverPath: String
        let lastReadPage: Int
        let pageCount: Int
        let updatedAt: Date
        let title: String
        let deviceName: String
    }

    /// The snapshots to push for a comic: none when it must not sync (fail-closed).
    /// A remote-account comic pushes under its account key; if its file is a download an
    /// earlier version left in the iCloud root, it *also* pushes under the iCloud-library key,
    /// because other devices know that same file as an iCloud comic (`LibraryStorage.isLegacyRootDownload`).
    @MainActor
    static func snapshots(of comic: ComicEntity) -> [Snapshot] {
        if comic.sourceAccountID != nil {
            var result: [Snapshot] = []
            if let remote = remoteSnapshot(of: comic) { result.append(remote) }
            if let relativePath = comic.relativePath,
               LibraryStorage.isLegacyRootDownload(relativePath: relativePath, sourceAccountID: comic.sourceAccountID) {
                result.append(libraryKeySnapshot(of: comic, relativePath: relativePath))
            }
            if result.isEmpty {
                logUnsyncableOnce(comic, reason: remoteUnsyncableReason(of: comic))
            }
            return result
        }
        // Kept on this device only: there is no "same comic" anywhere else, and its file name
        // could match a *different* iCloud comic on another device, which would then trade
        // progress with it under the iCloud-library key.
        if comic.isStoredOnDevice {
            return []
        }
        // iCloud-library comic: no account to resolve, `relativePath` is the key.
        guard let relativePath = comic.relativePath, !relativePath.isEmpty else {
            logUnsyncableOnce(comic, reason: "percorso del file vuoto")
            return []
        }
        return [libraryKeySnapshot(of: comic, relativePath: relativePath)]
    }

    @MainActor
    private static func libraryKeySnapshot(of comic: ComicEntity, relativePath: String) -> Snapshot {
        let progressKey = RemoteProgressSyncKey.progressKey(accountSyncKey: localLibrarySyncKey, serverPath: relativePath)
        return Snapshot(
            recordName: RemoteProgressSyncKey.recordName(forProgressKey: progressKey),
            accountSyncKey: localLibrarySyncKey,
            serverPath: relativePath,
            lastReadPage: Int(comic.lastReadPage),
            pageCount: Int(comic.pageCount),
            // `dateLastOpened` is the local progress clock (touched on every page turn):
            // an explicit "mark unread" nils it, and `Date()` then propagates the reset
            // as newer than any previous record instead of losing to it.
            updatedAt: comic.dateLastOpened ?? Date(),
            title: comic.title ?? "",
            deviceName: currentDeviceName
        )
    }

    /// Why `remoteSnapshot` gave up, in the user's terms (Diagnostica only).
    @MainActor
    private static func remoteUnsyncableReason(of comic: ComicEntity) -> String {
        let path = "percorso \"\(comic.relativePath ?? "")\""
        guard let context = comic.managedObjectContext, let accountID = comic.sourceAccountID else {
            return "fumetto senza contesto, \(path)"
        }
        let request = RemoteAccountEntity.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", accountID as CVarArg)
        request.fetchLimit = 1
        guard let account = try? context.fetch(request).first else {
            return "legato all'account \(accountID.uuidString), che non esiste più su questo dispositivo, \(path)"
        }
        if effectiveSyncKey(for: account) == nil {
            return "l'account \"\(account.name ?? "?")\" non ha una chiave di abbinamento, \(path)"
        }
        return "percorso sul server non ricavabile dall'account \"\(account.name ?? "?")\", \(path)"
    }

    /// Comics already reported as unsyncable this session: a reader calls `snapshot` on every
    /// page turn, and one line per comic is enough to explain why its progress never leaves.
    @MainActor private static var reportedUnsyncable: Set<NSManagedObjectID> = []

    @MainActor
    private static func logUnsyncableOnce(_ comic: ComicEntity, reason: String) {
        guard reportedUnsyncable.insert(comic.objectID).inserted else { return }
        DiagnosticLog.log("RemoteProgress: progresso di \"\(comic.title ?? "?")\" non sincronizzabile: \(reason)")
    }

    /// Snapshot for a remote-account comic (see the enum docs for why these need
    /// a derived account identity instead of `relativePath`).
    @MainActor
    private static func remoteSnapshot(of comic: ComicEntity) -> Snapshot? {
        guard let context = comic.managedObjectContext,
              let sourceAccountID = comic.sourceAccountID,
              let sourceAbsoluteString = comic.sourceRelativePath,
              !sourceAbsoluteString.isEmpty
        else { return nil }
        let request = RemoteAccountEntity.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", sourceAccountID as CVarArg)
        request.fetchLimit = 1
        guard let account = try? context.fetch(request).first,
              let root = account.serverURL?.absoluteString,
              let serverPath = RemoteProgressSyncKey.serverPath(
                  rootAbsoluteString: root, sourceAbsoluteString: sourceAbsoluteString
              ),
              let syncKey = effectiveSyncKey(for: account)
        else { return nil }
        let progressKey = RemoteProgressSyncKey.progressKey(accountSyncKey: syncKey, serverPath: serverPath)
        return Snapshot(
            recordName: RemoteProgressSyncKey.recordName(forProgressKey: progressKey),
            accountSyncKey: syncKey,
            serverPath: serverPath,
            lastReadPage: Int(comic.lastReadPage),
            pageCount: Int(comic.pageCount),
            // `dateLastOpened` is the local progress clock (touched on every page turn):
            // an explicit "mark unread" nils it, and `Date()` then propagates the reset
            // as newer than any previous record instead of losing to it.
            updatedAt: comic.dateLastOpened ?? Date(),
            title: comic.title ?? "",
            deviceName: currentDeviceName
        )
    }

    /// Enqueues a push for comics with syncable progress (remote and iCloud-library;
    /// anything else is silently ignored). Debounced per
    /// record (~10s): page turns already arrive throttled from the reader, this only
    /// coalesces bursts (bulk status changes, multi-window Mac).
    @MainActor
    static func requestPush(_ comics: [ComicEntity]) {
        for comic in comics {
            for snapshot in snapshots(of: comic) {
                Engine.requestPush(snapshot)
            }
        }
    }

    @MainActor
    static func requestPush(_ comic: ComicEntity) {
        requestPush([comic])
    }

    /// Sends again the progress of the comics read in the last two days: the pushes made with no
    /// network are only in memory, and the server hands back only records that changed, so a stale
    /// one would never be noticed. Each push compares timestamps with the server's record and
    /// leaves it alone when it is current, so this costs one small fetch per comic.
    @MainActor
    static func pushRecentProgress(in context: NSManagedObjectContext) {
        let request = ComicEntity.fetchRequest()
        request.predicate = NSPredicate(format: "dateLastOpened > %@ AND lastReadPage > 0", Date().addingTimeInterval(-2 * 86_400) as NSDate)
        request.sortDescriptors = [NSSortDescriptor(key: "dateLastOpened", ascending: false)]
        request.fetchLimit = 10
        guard let comics = try? context.fetch(request), !comics.isEmpty else { return }
        requestPush(comics)
    }

    /// Lets pushes try again after they were suspended (iCloud full or signed out, see
    /// `RemoteProgressRetryPolicy`) and restarts the retry delays. Only for moments when the cause
    /// may be gone: the app comes back to the foreground, the account changes, the user asks to
    /// sync. Sends nothing by itself: follow with `flushPush`.
    static func resumePush() {
        Engine.resumePush()
    }

    /// Pushes anything debounced immediately (best-effort, async). Called on exit and
    /// backgrounding so the last pages are never left only in memory.
    static func flushPush(completion: (() -> Void)? = nil) {
        Engine.flush(completion: completion)
    }

    #if os(iOS)
    /// `flushPush` held open by a UIKit background task: on backgrounding iOS suspends the
    /// app within moments, usually before the CloudKit round-trip (fetch + save) finishes, so
    /// the last pages read never left the device. The task ends when every push reached a
    /// terminal outcome, or when the system's allowance expires — whichever comes first.
    @MainActor
    static func flushPushInBackgroundTask() {
        var taskID = UIBackgroundTaskIdentifier.invalid
        var ended = false
        // Main thread only (expiration handler and the hop below), so the flag needs no lock.
        let end = {
            guard !ended else { return }
            ended = true
            if taskID != .invalid {
                UIApplication.shared.endBackgroundTask(taskID)
                taskID = .invalid
            }
        }
        taskID = UIApplication.shared.beginBackgroundTask(withName: "RemoteProgressFlush") { end() }
        flushPush {
            DispatchQueue.main.async { end() }
        }
    }
    #endif

    // MARK: - Fetch

    /// Pulls remote changes and applies last-writer-wins. Foreground-triggered calls are
    /// throttled (~60s); post-scan calls pass `force: true` (scans already run at most
    /// every ~3 minutes, plus manual scans). Push-triggered calls always pass `force: true`
    /// with a completion so the AppDelegate can answer the system. `completion` reports
    /// how many comics were updated (0 also when the fetch found nothing or failed).
    static func fetchAndApply(in context: NSManagedObjectContext, force: Bool = false, completion: ((Int) -> Void)? = nil) {
        Engine.fetchAndApply(in: context, force: force, completion: completion)
    }

    /// Creates the server-side zone subscription once, so zone changes arrive as silent
    /// pushes instead of only via polling. Cheap to call on every launch: gated by the
    /// saved flag, CloudKit untouched otherwise. No-op on tvOS (no push delivery there).
    static func ensurePushSubscription() {
        #if os(tvOS)
        return
        #else
        Engine.ensureSubscription()
        #endif
    }

    /// Entry point for the AppDelegate silent-push callbacks (iOS/macOS). Parses the
    /// payload, ignores anything not from our zone, and fetches immediately instead of
    /// waiting for the next poll. The fetch runs on the shared view context directly so
    /// it works even with no UI mounted (background wake). `completion` reports how many
    /// comics were updated.
    static func handlePushNotification(_ userInfo: [AnyHashable: Any], completion: @escaping (Int) -> Void) {
        Engine.handlePushNotification(userInfo, completion: completion)
    }

    /// Drops the zone change token so the next fetch is a full one. Recovery path for
    /// token expiration/corruption (also handled automatically on `.changeTokenExpired`).
    static func resetFetchToken() {
        Engine.resetToken()
    }

    /// One-shot CloudKit account check, logged to Diagnostica at launch: tells "different
    /// iCloud account / sync disabled" apart from delivery problems when mirrored imports
    /// never arrive. Gated like every other entry point (entitlement-less builds never
    /// touch `CKContainer`).
    static func logAccountStatus() {
        Engine.logAccountStatus()
    }

    /// Current `CKAccountStatus` for the status panel, delivered on main; `nil` when this
    /// build can't touch CloudKit at all (entitlement-less) or the check itself failed.
    static func fetchAccountStatus(completion: @escaping (CKAccountStatus?) -> Void) {
        Engine.fetchAccountStatus(completion: completion)
    }

    /// Installs (once per process) the `CKAccountChanged` observer: after a sign-out or a
    /// switch to another Apple ID, the saved zone change token and the "subscription saved"
    /// flag belong to the previous account's database. Both are reset so the next fetch is
    /// a full one and the push subscription is recreated in the new account.
    static func startObservingAccountChanges() {
        Engine.startObservingAccountChanges()
    }

    // MARK: - Private

    private static var currentDeviceName: String {
        #if canImport(UIKit)
        // Since iOS 16 `name` is just "iPhone"/"iPad" without a special entitlement: then
        // the hardware model ("iPhone (iPhone15,2)") at least tells two devices apart in the
        // progress logs and the "page N on another device" banner.
        let name = UIDevice.current.name
        guard name == UIDevice.current.model else { return name }
        var systemInfo = utsname()
        uname(&systemInfo)
        let machine = withUnsafeBytes(of: &systemInfo.machine) { buffer in
            String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return machine.isEmpty ? name : "\(name) (\(machine))"
        #else
        return Host.current().localizedName ?? "Mac"
        #endif
    }

    /// All CloudKit I/O and mutable engine state live here, behind one serial queue plus
    /// a lock: exactly one in-flight fetch-modify-save per record, no overlapping races
    /// between concurrent readers (multi-window Mac) or a push racing a fetch.
    ///
    /// `nonisolated(unsafe)` statics: every access is serialized through `lock`/`queue`
    /// (same pattern as `TestStore.cachedModel`).
    private enum Engine {
        private static let queue = DispatchQueue(
            label: "com.scunio.Chunky.remoteProgress", qos: .utility
        )
        private static let lock = NSLock()
        /// Progress fetches and pushes are something the user is waiting on (a page read on the
        /// other device). Left unset, a CloudKit operation inherits the `.utility` QoS of `queue`,
        /// and Apple lets the system mark utility/background operations *discretionary* and hold
        /// them — seen as a push applied 90 s after it arrived.
        /// Zone and subscription setup keep the inherited QoS: nothing waits on them.
        private static let progressQoS: QualityOfService = .userInitiated
        /// Cached result of `checkCloudKitUsable` (entitlements don't change at runtime).
        nonisolated(unsafe) private static var cachedUsable: Bool?
        /// Latest requested snapshot per record: `pushLatest` pops it, so `flush()`
        /// pushes exactly the not-yet-pushed values and nothing stale.
        nonisolated(unsafe) private static var latest: [String: RemoteProgressSync.Snapshot] = [:]
        nonisolated(unsafe) private static var scheduled: [String: DispatchWorkItem] = [:]
        nonisolated(unsafe) private static var lastPush: [String: Date] = [:]
        /// Guarded by `lock`, like the rest.
        nonisolated(unsafe) private static var retryPolicy = RemoteProgressRetryPolicy()
        /// A retry of the pushes that found no network is already scheduled (see `deferPush`).
        nonisolated(unsafe) private static var retryWork: DispatchWorkItem?
        nonisolated(unsafe) private static var lastFetch = Date.distantPast
        private static let pushDebounce: TimeInterval = 10
        private static let fetchThrottle: TimeInterval = 60

        /// False when this build cannot use CloudKit at all — ad-hoc signing without
        /// the iCloud entitlement (UI tests, sideloaded builds with stripped
        /// entitlements). `CKContainer(identifier:)` doesn't fail gracefully there: it
        /// traps (EXC_BREAKPOINT) instead of returning errors, so every entry point
        /// bails out before touching it. Production builds (App Store/TestFlight/dev
        /// signed, entitlement present) are unaffected.
        static var cloudKitUsable: Bool {
            lock.lock()
            defer { lock.unlock() }
            if let cachedUsable { return cachedUsable }
            let usable = checkCloudKitUsable()
            cachedUsable = usable
            return usable
        }

        private static func checkCloudKitUsable() -> Bool {
            // UI automation runs the app without CloudKit entitlements and with local-only
            // persistence. Keep every CloudKit entry point inert on iOS too; unlike macOS,
            // iOS has no public entitlement-introspection API to detect the stripped build.
            if CommandLine.arguments.contains("--uitesting") { return false }

            #if os(macOS)
            // SecTask is macOS-only (unavailable on iOS/tvOS): verified by probe that
            // `CKContainer(identifier:)` traps (SIGTRAP) instead of failing when the
            // entitlement is missing, so an explicit check is mandatory here.
            guard let task = SecTaskCreateFromSelf(nil),
                  let value = SecTaskCopyValueForEntitlement(
                      task,
                      "com.apple.developer.icloud-container-identifiers" as CFString,
                      nil
                  ) as? [String]
            else { return false }
            return value.contains(RemoteProgressSync.containerIdentifier)
            #else
            // No public entitlement-introspection API on iOS/tvOS; failures there surface
            // as regular CloudKit errors (handled per-operation), never traps — observed
            // on ad-hoc-signed simulator builds. If that ever changes, gate like above.
            return true
            #endif
        }

        private static var database: CKDatabase {
            CKContainer(identifier: RemoteProgressSync.containerIdentifier).privateCloudDatabase
        }

        private static var zoneID: CKRecordZone.ID {
            CKRecordZone.ID(zoneName: RemoteProgressSync.zoneName, ownerName: CKCurrentUserDefaultName)
        }

        // MARK: Push

        static func requestPush(_ snapshot: RemoteProgressSync.Snapshot) {
            guard cloudKitUsable else { return }
            lock.lock()
            latest[snapshot.recordName] = snapshot
            // Suspended: it only waits in `latest` for `resumePush`.
            if retryPolicy.isSuspended {
                lock.unlock()
            } else if Date().timeIntervalSince(lastPush[snapshot.recordName] ?? .distantPast) >= pushDebounce {
                lastPush[snapshot.recordName] = Date()
                scheduled[snapshot.recordName]?.cancel()
                scheduled[snapshot.recordName] = nil
                lock.unlock()
                queue.async { pushLatest(snapshot.recordName) }
            } else if scheduled[snapshot.recordName] == nil {
                let name = snapshot.recordName
                let work = DispatchWorkItem {
                    lock.lock()
                    scheduled[name] = nil
                    lastPush[name] = Date()
                    lock.unlock()
                    pushLatest(name)
                }
                scheduled[snapshot.recordName] = work
                lock.unlock()
                queue.asyncAfter(deadline: .now() + pushDebounce, execute: work)
            } else {
                lock.unlock()
            }
        }

        /// `completion` (any thread) runs exactly once, when every flushed snapshot reached
        /// a terminal outcome (saved, superseded, or failed) — or right away when there was
        /// nothing to push. Lets the iOS caller hold a background task for exactly that long.
        static func flush(completion: (() -> Void)? = nil) {
            guard cloudKitUsable else { completion?(); return }
            lock.lock()
            guard !retryPolicy.isSuspended else {
                lock.unlock()
                completion?()
                return
            }
            let snaps = latest
            latest = [:]
            for (_, work) in scheduled { work.cancel() }
            scheduled = [:]
            for name in snaps.keys { lastPush[name] = Date() }
            lock.unlock()
            guard !snaps.isEmpty else { completion?(); return }
            let group = DispatchGroup()
            for snapshot in snaps.values {
                group.enter()
                queue.async { push(snapshot, done: once { group.leave() }) }
            }
            if let completion {
                group.notify(queue: .global(qos: .utility), execute: completion)
            }
        }

        /// Wraps `body` so it runs at most once, whatever path calls it: the push chain has
        /// several terminal points (and retries that re-enter `push`), and a `DispatchGroup`
        /// leave too many would crash.
        private static func once(_ body: @escaping () -> Void) -> () -> Void {
            let onceLock = NSLock()
            var called = false
            return {
                onceLock.lock()
                let shouldRun = !called
                called = true
                onceLock.unlock()
                if shouldRun { body() }
            }
        }

        /// Puts a snapshot that couldn't be saved back in the queue: the pages read offline must
        /// reach the other devices as soon as possible, not only when the next page turn pushes
        /// again (which, after the last page, never comes). Without network it retries by itself,
        /// each time after a longer wait; with iCloud full or signed out it stops until
        /// `resumePush`. A newer snapshot for the same record (the user kept reading) is not replaced.
        private static func deferPush(_ snapshot: RemoteProgressSync.Snapshot, after code: CKError.Code) {
            lock.lock()
            if let queued = latest[snapshot.recordName], queued.updatedAt >= snapshot.updatedAt {
                // A newer one is already waiting.
            } else {
                latest[snapshot.recordName] = snapshot
            }
            if RemoteProgressRetryPolicy.needsUser(code) {
                let isNew = retryPolicy.suspend()
                lock.unlock()
                // Logged once: every push already on its way fails the same way.
                if isNew {
                    DiagnosticLog.log("RemoteProgress push sospesi (\(code.rawValue)): si riprova alla riapertura")
                }
                return
            }
            guard retryWork == nil, !retryPolicy.isSuspended else {
                lock.unlock()
                return
            }
            let delay = retryPolicy.nextRetryDelay()
            let work = DispatchWorkItem {
                lock.lock()
                retryWork = nil
                lock.unlock()
                flush()
            }
            retryWork = work
            lock.unlock()
            DiagnosticLog.log("RemoteProgress push rinviato (\(code.rawValue)): nuovo tentativo tra \(Int(delay)) s")
            queue.asyncAfter(deadline: .now() + delay, execute: work)
        }

        static func resumePush() {
            lock.lock()
            // A long wait already scheduled would hold back the next retry despite the restart.
            retryWork?.cancel()
            retryWork = nil
            retryPolicy.resume()
            lock.unlock()
        }

        private static func pushSucceeded() {
            lock.lock()
            retryPolicy.succeeded()
            lock.unlock()
        }

        /// Pops the latest snapshot for one record and pushes it (no-op if a flush
        /// already consumed it).
        private static func pushLatest(_ recordName: String) {
            lock.lock()
            let snapshot = retryPolicy.isSuspended ? nil : latest.removeValue(forKey: recordName)
            lock.unlock()
            guard let snapshot else { return }
            push(snapshot)
        }

        /// `done` is called once the push reaches a terminal outcome (see `flush(completion:)`).
        /// A zone-not-found retry re-enters `push` with the same `done`.
        private static func push(_ snapshot: RemoteProgressSync.Snapshot, done: @escaping () -> Void = {}) {
            let recordID = CKRecord.ID(recordName: snapshot.recordName, zoneID: zoneID)
            fetchRecord(id: recordID) { result in
                switch result {
                case .success(let existing):
                    guard let existing else {
                        saveRecord(newRecord(id: recordID, from: snapshot), done: done, deferred: { deferPush(snapshot, after: $0) }) { push(snapshot, done: done) }
                        return
                    }
                    guard snapshot.updatedAt > (existing["updatedAt"] as? Date ?? .distantPast) else {
                        done()
                        return // Remote is newer (or our own echo): nothing to do.
                    }
                    fill(record: existing, from: snapshot)
                    saveRecord(existing, done: done, deferred: { deferPush(snapshot, after: $0) }) { push(snapshot, done: done) }
                case .failure(let error):
                    handlePushError(error, done: done, deferred: { deferPush(snapshot, after: $0) }) { push(snapshot, done: done) }
                }
            }
        }

        private static func newRecord(id: CKRecord.ID, from snapshot: RemoteProgressSync.Snapshot) -> CKRecord {
            let record = CKRecord(recordType: RemoteProgressSync.recordType, recordID: id)
            fill(record: record, from: snapshot)
            return record
        }

        private static func fill(record: CKRecord, from snapshot: RemoteProgressSync.Snapshot) {
            record["accountSyncKey"] = snapshot.accountSyncKey as CKRecordValue
            record["serverPath"] = snapshot.serverPath as CKRecordValue
            record["lastReadPage"] = NSNumber(value: snapshot.lastReadPage)
            record["pageCount"] = NSNumber(value: snapshot.pageCount)
            record["updatedAt"] = snapshot.updatedAt as CKRecordValue
            record["deviceName"] = snapshot.deviceName as CKRecordValue
            record["title"] = snapshot.title as CKRecordValue
        }

        /// Refined-for-Swift CloudKit API: per-record outcomes arrive on
        /// `perRecordResultBlock`, the overall block only reports operation-level failure
        /// (auth, zone missing, …). The `completed` flag routes exactly one of them to
        /// `completion` — both fire on success.
        private static func fetchRecord(id: CKRecord.ID, completion: @escaping (Result<CKRecord?, Error>) -> Void) {
            let operation = CKFetchRecordsOperation(recordIDs: [id])
            operation.qualityOfService = progressQoS
            let completedLock = NSLock()
            var completed = false
            let completeOnce: (Result<CKRecord?, Error>) -> Void = { result in
                completedLock.lock()
                defer { completedLock.unlock() }
                guard !completed else { return }
                completed = true
                completion(result)
            }
            operation.perRecordResultBlock = { recordID, result in
                guard recordID == id else { return }
                switch result {
                case .success(let record):
                    completeOnce(.success(record))
                case .failure(let error as CKError) where error.code == .unknownItem:
                    completeOnce(.success(nil))
                case .failure(let error):
                    completeOnce(.failure(error))
                }
            }
            operation.fetchRecordsResultBlock = { result in
                if case .failure(let error) = result {
                    completeOnce(.failure(error))
                }
            }
            database.add(operation)
        }

        /// Same exactly-once routing for saves: `.serverRecordChanged` surfaces per
        /// record (not just overall), which is precisely the conflict signal the
        /// `.ifServerRecordUnchanged` policy below is chosen to produce.
        private static func saveRecord(_ record: CKRecord, done: @escaping () -> Void, deferred: @escaping (CKError.Code) -> Void = { _ in }, retryZoneNotFound retry: @escaping () -> Void) {
            let operation = CKModifyRecordsOperation(recordsToSave: [record], recordIDsToDelete: nil)
            operation.qualityOfService = progressQoS
            // Explicit conflict detection (not blind last-write): concurrent pushes from
            // two devices surface as `.serverRecordChanged`, resolved below by timestamp.
            operation.savePolicy = .ifServerRecordUnchanged
            let completedLock = NSLock()
            var completed = false
            let completeOnce: (Result<Void, Error>) -> Void = { result in
                completedLock.lock()
                defer { completedLock.unlock() }
                guard !completed else { return }
                completed = true
                if case .failure(let error) = result {
                    handleSaveError(error, record: record, done: done, deferred: deferred, retryZoneNotFound: retry)
                } else {
                    pushSucceeded()
                    done()
                }
            }
            operation.perRecordSaveBlock = { recordID, result in
                guard recordID == record.recordID else { return }
                switch result {
                case .success:
                    completeOnce(.success(()))
                case .failure(let error):
                    completeOnce(.failure(error))
                }
            }
            operation.modifyRecordsResultBlock = { result in
                completeOnce(result)
            }
            database.add(operation)
        }

        private static func handleSaveError(_ error: Error, record: CKRecord, done: @escaping () -> Void, deferred: @escaping (CKError.Code) -> Void, retryZoneNotFound retry: @escaping () -> Void) {
            guard let ckError = error as? CKError else {
                DiagnosticLog.log("RemoteProgress push fallito: \(error.localizedDescription)")
                done()
                return
            }
            switch ckError.code {
            case .serverRecordChanged:
                // The other device won the race but may still be older: re-evaluate by
                // timestamp against the authoritative server record, single retry — if it
                // conflicts again, the other side was newer and correctly wins.
                guard let serverRecord = ckError.userInfo[CKRecordChangedErrorServerRecordKey] as? CKRecord,
                      let ours = record["updatedAt"] as? Date,
                      ours > (serverRecord["updatedAt"] as? Date ?? .distantPast)
                else { done(); return }
                // Rebuild our values onto the server record (same field set `fill` writes).
                serverRecord["accountSyncKey"] = record["accountSyncKey"]
                serverRecord["serverPath"] = record["serverPath"]
                serverRecord["lastReadPage"] = record["lastReadPage"]
                serverRecord["pageCount"] = record["pageCount"]
                serverRecord["updatedAt"] = record["updatedAt"]
                serverRecord["deviceName"] = record["deviceName"]
                serverRecord["title"] = record["title"]
                saveRecordOnce(serverRecord, done: done)
            case .zoneNotFound:
                createZone(onFailure: done, completion: retry)
            case .notAuthenticated, .networkFailure, .networkUnavailable, .quotaExceeded:
                deferred(ckError.code)
                done()
            default:
                DiagnosticLog.log("RemoteProgress push fallito: \(ckError.localizedDescription)")
                done()
            }
        }

        /// Single save without further conflict retry (the retry of a retry).
        private static func saveRecordOnce(_ record: CKRecord, done: @escaping () -> Void) {
            let operation = CKModifyRecordsOperation(recordsToSave: [record], recordIDsToDelete: nil)
            operation.qualityOfService = progressQoS
            operation.savePolicy = .ifServerRecordUnchanged
            operation.modifyRecordsResultBlock = { result in
                if case .failure(let error) = result {
                    DiagnosticLog.log("RemoteProgress push (retry) fallito: \(error.localizedDescription)")
                }
                done()
            }
            database.add(operation)
        }

        private static func handlePushError(_ error: Error, done: @escaping () -> Void, deferred: @escaping (CKError.Code) -> Void, retryZoneNotFound retry: @escaping () -> Void) {
            guard let ckError = error as? CKError else {
                DiagnosticLog.log("RemoteProgress push fallito: \(error.localizedDescription)")
                done()
                return
            }
            switch ckError.code {
            case .zoneNotFound:
                createZone(onFailure: done, completion: retry)
            case .notAuthenticated, .networkFailure, .networkUnavailable, .quotaExceeded:
                deferred(ckError.code)
                done()
            default:
                DiagnosticLog.log("RemoteProgress push fallito: \(ckError.localizedDescription)")
                done()
            }
        }

        private static func createZone(onFailure: @escaping () -> Void = {}, completion: @escaping () -> Void) {
            let operation = CKModifyRecordZonesOperation(
                recordZonesToSave: [CKRecordZone(zoneName: RemoteProgressSync.zoneName)],
                recordZoneIDsToDelete: nil
            )
            operation.modifyRecordZonesResultBlock = { result in
                if case .failure(let error) = result {
                    DiagnosticLog.log("RemoteProgress zona non creata: \(error.localizedDescription)")
                    onFailure()
                    return
                }
                // Ricreare la zona invalida anche la subscription ai suoi cambi (es. zona
                // persa dopo un aggiornamento di iOS o un ripristino): la si ricrea, così
                // i push realtime ripartono invece di restare muti col flag già salvato.
                UserDefaults.standard.set(false, forKey: RemoteProgressSync.subscriptionSavedKey)
                saveSubscription()
                completion()
            }
            database.add(operation)
        }

        // MARK: Push subscription (realtime async)

        /// Saves the server-side `CKRecordZoneSubscription` once, so zone changes arrive
        /// as silent pushes instead of only via polling. Gated by the saved flag: the
        /// launch-time call costs nothing once subscribed. Ensures the zone first —
        /// saving the zone is idempotent, so this also heals the "zone never created"
        /// state without a separate code path.
        static func ensureSubscription() {
            guard cloudKitUsable else { return }
            guard !UserDefaults.standard.bool(forKey: RemoteProgressSync.subscriptionSavedKey) else { return }
            let zone = CKRecordZone(zoneName: RemoteProgressSync.zoneName)
            let operation = CKModifyRecordZonesOperation(recordZonesToSave: [zone], recordZoneIDsToDelete: nil)
            operation.modifyRecordZonesResultBlock = { _ in saveSubscription() }
            database.add(operation)
        }

        private static func saveSubscription() {
            let info = CKSubscription.NotificationInfo()
            // Solo content-available: nessun alert/suono/badge, wake silenzioso.
            info.shouldSendContentAvailable = true
            let subscription = CKRecordZoneSubscription(
                zoneID: zoneID, subscriptionID: RemoteProgressSync.pushSubscriptionID
            )
            subscription.notificationInfo = info
            let operation = CKModifySubscriptionsOperation(
                subscriptionsToSave: [subscription], subscriptionIDsToDelete: nil
            )
            operation.modifySubscriptionsResultBlock = { result in
                switch result {
                case .success:
                    UserDefaults.standard.set(true, forKey: RemoteProgressSync.subscriptionSavedKey)
                case .failure(let error as CKError) where error.code == .serverRecordChanged:
                    // Già esistente (es. flag perso): la si considera valida.
                    UserDefaults.standard.set(true, forKey: RemoteProgressSync.subscriptionSavedKey)
                case .failure(let error):
                    DiagnosticLog.log("RemoteProgress subscription non creata: \(error.localizedDescription)")
                }
            }
            database.add(operation)
        }

        /// Handles an incoming silent push: parses the payload, ignores anything not
        /// from our zone, and fetches immediately. Runs on the shared view context
        /// directly (via `perform`, as the polled path does) so it works with no UI
        /// mounted, e.g. on background wake. `completion` reports applied comics.
        static func handlePushNotification(_ userInfo: [AnyHashable: Any], completion: @escaping (Int) -> Void) {
            guard cloudKitUsable else { completion(0); return }
            guard RemoteProgressSync.isProgressPush(userInfo) else {
                // Core Data's own mirroring pushes land here too: not ours, just noise.
                completion(0)
                return
            }
            fetchAndApply(in: PersistenceController.shared.container.viewContext, force: true, completion: completion)
        }

        // MARK: Fetch

        /// One fetch at a time. Push, foreground, the periodic rescan and deduplication all ask
        /// for one, often within the same second (a page turned on the Mac: the progress push and
        /// the Core Data import that triggers dedup land together). Run in parallel they started
        /// from the same change token, so each downloaded the same record: the first applied it,
        /// the second found it already applied and the push logged "nessun progresso applicato".
        /// Now a request arriving mid-fetch is folded into a single follow-up pass, run right after
        /// with the updated token (so a change saved meanwhile isn't lost); its callers get the
        /// total applied by both passes.
        nonisolated(unsafe) private static var fetchStartedAt: Date?
        nonisolated(unsafe) private static var followUp: (context: NSManagedObjectContext, completions: [(Int) -> Void])?
        /// A fetch that never reports back (stuck operation) must not block the next ones forever.
        private static let fetchStaleAfter: TimeInterval = 90

        static func fetchAndApply(in context: NSManagedObjectContext, force: Bool, completion: ((Int) -> Void)? = nil) {
            guard cloudKitUsable else { completion?(0); return }
            lock.lock()
            if !force, Date().timeIntervalSince(lastFetch) < fetchThrottle {
                lock.unlock()
                completion?(0)
                return
            }
            if let startedAt = fetchStartedAt, Date().timeIntervalSince(startedAt) < fetchStaleAfter {
                var pending = followUp ?? (context: context, completions: [])
                pending.context = context
                if let completion { pending.completions.append(completion) }
                followUp = pending
                lock.unlock()
                return
            }
            fetchStartedAt = Date()
            lastFetch = Date()
            lock.unlock()
            runFetch(in: context, completion: completion)
        }

        private static func runFetch(in context: NSManagedObjectContext, completion: ((Int) -> Void)?) {
            let finish: (Int) -> Void = { applied in
                lock.lock()
                let pending = followUp
                followUp = nil
                fetchStartedAt = pending == nil ? nil : Date()
                lock.unlock()
                completion?(applied)
                guard let pending else { return }
                runFetch(in: pending.context) { more in
                    pending.completions.forEach { $0(applied + more) }
                }
            }
            // No remote accounts and no local comics → no record can ever match: skip
            // before touching CloudKit at all. Besides saving pointless traffic for empty
            // libraries, this keeps entitlement-less builds (UI tests) off CloudKit APIs
            // entirely — `CKContainer(identifier:)` traps instead of failing there.
            // (iCloud-library comics match by filename with no account involved, so the
            // gate must count them too, not just remote accounts.)
            // `perform` (not `performAndWait`): safe from any thread, no deadlock risk.
            context.perform {
                let accountCount = (try? context.count(for: RemoteAccountEntity.fetchRequest())) ?? 0
                let comicCount = (try? context.count(for: ComicEntity.fetchRequest())) ?? 0
                guard accountCount > 0 || comicCount > 0 else { finish(0); return }
                queue.async {
                    fetchPage(accumulated: [], thenApplyIn: context, completion: finish)
                }
            }
        }

        static func resetToken() {
            UserDefaults.standard.removeObject(forKey: RemoteProgressSync.defaultsTokenKey)
        }

        nonisolated(unsafe) private static var accountChangeObserver: (any NSObjectProtocol)?

        static func startObservingAccountChanges() {
            guard cloudKitUsable else { return }
            lock.lock()
            defer { lock.unlock() }
            guard accountChangeObserver == nil else { return }
            accountChangeObserver = NotificationCenter.default.addObserver(
                forName: .CKAccountChanged, object: nil, queue: nil
            ) { _ in
                DiagnosticLog.log("CloudKit account cambiato: azzero token progressi e subscription")
                resetToken()
                UserDefaults.standard.set(false, forKey: RemoteProgressSync.subscriptionSavedKey)
                #if !os(tvOS)
                ensureSubscription()
                #endif
                resumePush()
                flush()
            }
        }

        static func fetchAccountStatus(completion: @escaping (CKAccountStatus?) -> Void) {
            guard cloudKitUsable else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            CKContainer(identifier: RemoteProgressSync.containerIdentifier).accountStatus { status, error in
                DispatchQueue.main.async { completion(error == nil ? status : nil) }
            }
        }

        /// Reports `CKContainer.accountStatus` to Diagnostica (see `logAccountStatus`), only when it
        /// differs from the last state logged on this device: at every launch the same two lines
        /// ("disponibile", same user) said nothing new. A changed state — signed out, another Apple
        /// ID, iCloud restricted — is exactly what Diagnostica needs to show. Errors always log.
        /// The completion handler runs off-main; `DiagnosticLog` is thread-safe.
        static func logAccountStatus() {
            guard cloudKitUsable else {
                logAccountStateIfChanged("CloudKit account: non verificabile (build senza entitlement)")
                return
            }
            let container = CKContainer(identifier: RemoteProgressSync.containerIdentifier)
            container.accountStatus { status, error in
                if let error {
                    DiagnosticLog.log("CloudKit account: errore verifica (\(error.localizedDescription))")
                    return
                }
                switch status {
                case .available:
                    break
                case .noAccount:
                    logAccountStateIfChanged("CloudKit account: nessun account iCloud su questo device")
                    return
                case .restricted:
                    logAccountStateIfChanged("CloudKit account: con restrizioni")
                    return
                case .couldNotDetermine:
                    logAccountStateIfChanged("CloudKit account: non determinabile")
                    return
                case .temporarilyUnavailable:
                    logAccountStateIfChanged("CloudKit account: temporaneamente non disponibile")
                    return
                @unknown default:
                    logAccountStateIfChanged("CloudKit account: stato sconosciuto")
                    return
                }
                // Opaque per-account identifier (local log only): equal on two devices
                // means the same iCloud account, which is what mirrored sync requires.
                container.fetchUserRecordID { recordID, error in
                    if let recordID {
                        logAccountStateIfChanged("CloudKit account: disponibile, utente \(recordID.recordName)")
                    } else if let error {
                        DiagnosticLog.log("CloudKit utente: non leggibile (\(error.localizedDescription))")
                    }
                }
            }
        }

        private static let lastLoggedAccountStateKey = "remoteProgressLastLoggedAccountState"

        private static func logAccountStateIfChanged(_ line: String) {
            guard UserDefaults.standard.string(forKey: lastLoggedAccountStateKey) != line else { return }
            UserDefaults.standard.set(line, forKey: lastLoggedAccountStateKey)
            DiagnosticLog.log(line)
        }

        private static func storedToken() -> CKServerChangeToken? {
            guard let data = UserDefaults.standard.data(forKey: RemoteProgressSync.defaultsTokenKey),
                  let token = try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: data)
            else { return nil }
            return token
        }

        private static func storeToken(_ token: CKServerChangeToken?) {
            guard let token,
                  let data = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true)
            else { return }
            UserDefaults.standard.set(data, forKey: RemoteProgressSync.defaultsTokenKey)
        }

        /// Fetches one page of zone changes, following `moreComing` recursively, then
        /// applies everything once on the context's queue. Record callbacks for a zone
        /// precede its fetch-result callback, so `changed` is complete when examined.
        ///
        /// The change token is persisted only *after* `apply` succeeded: storing it as soon
        /// as CloudKit handed it over meant a failed save (or a crash/suspension before the
        /// apply ran) skipped those records forever — the next fetch started past them.
        /// Between pages the newest token travels in `pendingToken` instead of UserDefaults,
        /// so `moreComing` still advances instead of re-fetching the same page.
        /// Records that match nothing locally still advance the token (as before): they are
        /// dropped, and a comic added later picks its progress up from the next push.
        private static func fetchPage(
            accumulated: [CKRecord],
            pendingToken: CKServerChangeToken? = nil,
            thenApplyIn context: NSManagedObjectContext,
            completion: ((Int) -> Void)? = nil
        ) {
            let configuration = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
            configuration.previousServerChangeToken = pendingToken ?? storedToken()
            let operation = CKFetchRecordZoneChangesOperation(
                recordZoneIDs: [zoneID],
                configurationsByRecordZoneID: [zoneID: configuration]
            )
            operation.qualityOfService = progressQoS
            let appendLock = NSLock()
            var changed = accumulated
            var latestToken = pendingToken
            // Refined name (the `recordChangedBlock` spelling is the deprecated one):
            // per-record errors arrive here as `.failure` and are logged, never fatal.
            operation.recordWasChangedBlock = { _, result in
                switch result {
                case .success(let record):
                    appendLock.lock()
                    changed.append(record)
                    appendLock.unlock()
                case .failure(let error):
                    DiagnosticLog.log("RemoteProgress record scartato: \(error.localizedDescription)")
                }
            }
            operation.recordWithIDWasDeletedBlock = { _, _ in /* tombstones ignored: we never delete */ }
            operation.recordZoneChangeTokensUpdatedBlock = { _, token, _ in
                appendLock.lock()
                if let token { latestToken = token }
                appendLock.unlock()
            }
            operation.recordZoneFetchResultBlock = { _, result in
                switch result {
                case .success(let outcome):
                    appendLock.lock()
                    let page = changed
                    let token = outcome.serverChangeToken
                    latestToken = token
                    appendLock.unlock()
                    if outcome.moreComing {
                        fetchPage(accumulated: page, pendingToken: token, thenApplyIn: context, completion: completion)
                    } else {
                        context.perform {
                            guard let applied = apply(records: page, in: context) else {
                                // Save failed: keep the old token so the next fetch retries
                                // these records instead of skipping past them.
                                completion?(0)
                                return
                            }
                            storeToken(token)
                            completion?(applied)
                        }
                    }
                case .failure(let error):
                    handleFetchError(error)
                    completion?(0)
                }
            }
            database.add(operation)
        }

        private static func handleFetchError(_ error: Error) {
            guard let ckError = error as? CKError else {
                DiagnosticLog.log("RemoteProgress fetch fallito: \(error.localizedDescription)")
                return
            }
            switch ckError.code {
            case .zoneNotFound:
                // Nobody pushed yet (or zone deleted): nothing to fetch, not an error.
                break
            case .changeTokenExpired:
                resetToken()
                DiagnosticLog.log("RemoteProgress token scaduto, prossimo fetch completo")
            case .notAuthenticated, .networkFailure, .networkUnavailable:
                DiagnosticLog.log("RemoteProgress fetch rinviato (\(ckError.code.rawValue))")
            default:
                DiagnosticLog.log("RemoteProgress fetch fallito: \(ckError.localizedDescription)")
            }
        }

        /// Matches one iCloud-library record to local comics by `relativePath` (identical
        /// on every device sharing the ubiquity container) and applies last-writer-wins.
        /// Remote-account comics are skipped on a path hit — their progress flows through their
        /// own account key — unless their file *is* the shared one: an old download left in the
        /// iCloud root (`LibraryStorage.isLegacyRootDownload`), which other devices know only as
        /// an iCloud comic. Among local rows it applies to the deterministic survivor only (oldest `dateAdded`, then `id` — the same
        /// order deduplication uses to pick who stays): updating every duplicate would stamp a
        /// fresh `dateLastOpened` on records about to be collapsed, and touching a loser the other
        /// device just deleted re-exports it via the mirror, resurrecting the duplicate.
        /// Returns the number of comics updated. Runs on the context's queue.
        /// `newerThanRemote`: the local progress is strictly newer than the server's record (made
        /// offline, or never sent because the app was closed first): those comics must be pushed.
        private enum LocalApplyOutcome: Equatable {
            case applied, olderThanLocal, noMatchingComic
            case newerThanRemote([NSManagedObjectID])
        }

        private static func applyLocalRecord(
            recordPath: String, remotePage: Int, remoteUpdatedAt: Date,
            in context: NSManagedObjectContext
        ) -> LocalApplyOutcome {
            let request = ComicEntity.fetchRequest()
            // Never a comic kept on this device: same name, different file (see `snapshots(of:)`).
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "relativePath == %@", recordPath),
                ComicEntity.notStoredOnDevicePredicate
            ])
            guard let comics = try? context.fetch(request), !comics.isEmpty else {
                DiagnosticLog.log("RemoteProgress: nessun fumetto con percorso \"\(recordPath)\"")
                return .noMatchingComic
            }
            // I duplicati condividono lo stesso file: ne resta uno solo dopo la dedup, e il
            // superstite è deterministico (`ComicEntity.precedesAsSurvivor`, lo stesso della dedup).
            // `dateAdded` e `id` sono attributi sincronizzati, quindi ogni device sceglie lo stesso.
            // Plus remote-account rows whose file is an old download sitting in the iCloud root:
            // the same file the other devices know as an iCloud comic. Deduplication never
            // collapses account rows with local ones, so updating them too can't race it.
            var targets = comics.filter {
                $0.sourceAccountID != nil
                    && LibraryStorage.isLegacyRootDownload(relativePath: recordPath, sourceAccountID: $0.sourceAccountID)
            }
            if let survivor = ComicEntity.survivor(of: comics.filter { $0.sourceAccountID == nil }) {
                targets.insert(survivor, at: 0)
            }
            guard !targets.isEmpty else {
                DiagnosticLog.log("RemoteProgress: \"\(recordPath)\" c'è ma solo come fumetto di un account con file fuori da iCloud (\(comics.count) schede), progresso iCloud ignorato")
                return .noMatchingComic
            }
            var appliedAny = false
            for comic in targets
            where RemoteProgressSyncKey.shouldApply(remoteUpdatedAt: remoteUpdatedAt, localDateLastOpened: comic.dateLastOpened) {
                if comic.pageCount > 0 {
                    comic.lastReadPage = Int32(min(max(remotePage, 0), Int(comic.pageCount) - 1))
                } else {
                    comic.lastReadPage = Int32(max(remotePage, 0))
                }
                comic.dateLastOpened = remoteUpdatedAt
                appliedAny = true
            }
            if appliedAny { return .applied }
            let stale = targets.filter { ($0.dateLastOpened ?? .distantPast) > remoteUpdatedAt }.map(\.objectID)
            return stale.isEmpty ? .olderThanLocal : .newerThanRemote(stale)
        }

        /// Matches fetched records to local comics and applies last-writer-wins.
        /// Runs on the context's queue. Returns the number of comics updated.
        /// `nil` when the save failed (the caller must not advance the change token then).
        private static func apply(records: [CKRecord], in context: NSManagedObjectContext) -> Int? {
            guard !records.isEmpty else { return 0 }
            // Accounts indexed by sync key (computed once): the stored per-device UUIDs
            // can never match across devices, so this is the only join that works.
            // Empty when there are no remote accounts — iCloud-library records below
            // don't need accounts, so that's not an early return.
            let accountRequest = RemoteAccountEntity.fetchRequest()
            let accounts = (try? context.fetch(accountRequest)) ?? []
            var accountsByKey: [String: RemoteAccountEntity] = [:]
            var rootsByAccountID: [UUID: String] = [:]
            for account in accounts {
                guard let id = account.id,
                      let syncKey = effectiveSyncKey(for: account),
                      let root = account.serverURL?.absoluteString
                else { continue }
                accountsByKey[syncKey] = account
                rootsByAccountID[id] = root
            }
            var comicsByAccount: [UUID: [ComicEntity]] = [:]
            var applied = 0
            var toResend: [NSManagedObjectID] = []
            for record in records {
                guard let recordKey = record["accountSyncKey"] as? String,
                      let recordPath = record["serverPath"] as? String
                else { continue }
                let remotePage = (record["lastReadPage"] as? NSNumber)?.intValue ?? 0
                let remoteUpdatedAt = record["updatedAt"] as? Date ?? .distantPast
                if recordKey == RemoteProgressSync.localLibrarySyncKey {
                    // Records not newer than local are the normal case (our own pushes come back
                    // too); an unmatched one logs its path inside `applyLocalRecord`.
                    switch applyLocalRecord(
                        recordPath: recordPath, remotePage: remotePage,
                        remoteUpdatedAt: remoteUpdatedAt, in: context
                    ) {
                    case .applied: applied += 1
                    case .newerThanRemote(let ids): toResend.append(contentsOf: ids)
                    case .olderThanLocal, .noMatchingComic: break
                    }
                    continue
                }
                guard let account = accountsByKey[recordKey],
                      let accountID = account.id,
                      let root = rootsByAccountID[accountID]
                else { continue }
                if comicsByAccount[accountID] == nil {
                    let comicRequest = ComicEntity.fetchRequest()
                    comicRequest.predicate = NSPredicate(format: "sourceAccountID == %@", accountID as CVarArg)
                    comicsByAccount[accountID] = (try? context.fetch(comicRequest)) ?? []
                }
                for comic in comicsByAccount[accountID] ?? [] {
                    guard let source = comic.sourceRelativePath,
                          RemoteProgressSyncKey.serverPath(rootAbsoluteString: root, sourceAbsoluteString: source) == recordPath,
                          RemoteProgressSyncKey.shouldApply(remoteUpdatedAt: remoteUpdatedAt, localDateLastOpened: comic.dateLastOpened)
                    else { continue }
                    // Clamp only when the local page count is known (0 = never opened here):
                    // an unclamped value is corrected at open time by `openProvider`.
                    if comic.pageCount > 0 {
                        comic.lastReadPage = Int32(min(max(remotePage, 0), Int(comic.pageCount) - 1))
                    } else {
                        comic.lastReadPage = Int32(max(remotePage, 0))
                    }
                    comic.dateLastOpened = remoteUpdatedAt
                    applied += 1
                }
            }
            if applied > 0 {
                do {
                    try context.save()
                } catch {
                    DiagnosticLog.log("RemoteProgress apply: salvataggio fallito: \(error.localizedDescription)")
                    // No rollback: this is usually the shared view context, and a rollback
                    // would also discard the user's own unsaved edits (e.g. the reader's
                    // throttled page save). The token stays put, so the records come back.
                    return nil
                }
            }
            resend(toResend)
            return applied
        }

        /// Pushes again the comics whose local progress the server lacks: pages read with no network
        /// whose push was lost (the app was closed before the retry). The push itself re-checks the
        /// timestamps against the server, so a record that is not stale is left alone.
        private static func resend(_ ids: [NSManagedObjectID]) {
            guard !ids.isEmpty else { return }
            Task { @MainActor in
                let viewContext = PersistenceController.shared.container.viewContext
                let comics = ids.compactMap { try? viewContext.existingObject(with: $0) as? ComicEntity }
                guard !comics.isEmpty else { return }
                DiagnosticLog.log("RemoteProgress: \(comics.count) progressi locali più recenti del server, li rimando")
                RemoteProgressSync.requestPush(comics)
            }
        }
    }
}

/// When a push that couldn't be saved is tried again. Pure, so it's unit-tested.
///
/// A missing network comes back by itself: retry, waiting longer each time. A full or signed-out
/// iCloud doesn't, until the user does something: retrying on a timer only drains the battery, so
/// pushes stay suspended until `resume`.
struct RemoteProgressRetryPolicy {
    static let firstDelay: TimeInterval = 45
    static let maxDelay: TimeInterval = 900

    private(set) var isSuspended = false
    private var retries = 0

    static func needsUser(_ code: CKError.Code) -> Bool {
        code == .quotaExceeded || code == .notAuthenticated
    }

    /// True the first time only.
    mutating func suspend() -> Bool {
        defer { isSuspended = true }
        return !isSuspended
    }

    mutating func nextRetryDelay() -> TimeInterval {
        let delay = min(Self.firstDelay * pow(2, Double(retries)), Self.maxDelay)
        if delay < Self.maxDelay { retries += 1 }
        return delay
    }

    mutating func succeeded() {
        retries = 0
    }

    mutating func resume() {
        isSuspended = false
        retries = 0
    }
}

import Foundation
import CoreData
import Combine

final class LibraryViewModel: ObservableObject {
    @Published var isImporting = false
    /// What the library is doing right now, shown in the loading overlay.
    /// `nil` when there's no work in progress: automatic scans that don't find anything to
    /// register must not make any indicator appear.
    @Published var importStatus: String?
    @Published var importError: String?
    /// A whole-library move between iCloud Drive and this device (see `LibraryViewModel+Location`).
    let locationMove = LibraryLocationMoveState()

    /// All writes to the library go through here, one at a time. Previously each function
    /// dispatched on its own onto `DispatchQueue.global`, and with four scan triggers
    /// (see `ContentView`) two passes could overlap: both would read the already-known paths
    /// before the other saved, and would register the same files twice.
    let workQueue = DispatchQueue(label: "com.scunio.Chunky.library-scan", qos: .userInitiated)

    /// A single, long-lived background context, not a new one per call: two consecutive
    /// passes each need to see what the other has just saved.
    private var scanContext: NSManagedObjectContext?

    /// Scans already queued but not yet started: a second trigger of the same kind doesn't
    /// add an identical pass, it waits for the one that's about to run. The key is removed
    /// at the start of execution, so a trigger arriving *during* the pass still queues
    /// another one at the end (and that's exactly what's needed: the on-disk state has changed).
    /// Last cover-backfill summary written to Diagnostica (touched only on the serial scan queue).
    private var lastCoverBackfillSummary: String?
    /// Set once the one-time conversion of legacy local comics has run (see `performRebuildLibrary`).
    static let legacyDeviceConversionKey = "libraryLegacyDeviceConversionDone"
    /// Per-device protected comics: deduplication, deletion and rebuild keep the set in line with
    /// the library. Swappable so tests don't share `UserDefaults.standard`.
    var protection: ProtectedComics = .shared
    /// Last count of shared comics kept but unreachable (no iCloud Drive here), logged only when it changes.
    private var lastKeptUnreachableCount = 0
    private let pendingLock = NSLock()
    private var pendingScans: Set<ScanKind> = []
    /// A user-initiated rebuild is waiting (see `rebuildLibrary(userInitiated:)`); guarded by `pendingLock`.
    private var pendingUserInitiatedRebuild = false
    /// Operations currently showing the loading indicator, from oldest to most recent,
    /// each with its own current text (see `beginStatus`).
    private var statusStack: [(token: Int, text: String)] = []
    private var nextStatusToken = 0

    private enum ScanKind: Hashable {
        case rebuild
        case adopt
        case deduplicate
        case placeholderMetadata
    }

    /// Paths whose archive refused to open while completing placeholders. A corrupted file
    /// stays indistinguishable from one that just finished downloading (zero pages,
    /// no cover) and would get reopened on every pass: here we remember them for the
    /// duration of the session. Deliberately not persisted — an app restart is the right
    /// occasion to retry, and the file may have been re-synced in the meantime.
    private var pathsWithUnreadableArchive: Set<String> = []

    /// How many comics a batch pass processes between two saves: often enough that closing the
    /// app halfway keeps the work done, rarely enough not to flood the main thread with refetches
    /// (see `registerComic`).
    static let batchSaveInterval = 25

    private func saveIfBatchIsFull(at index: Int, in context: NSManagedObjectContext) {
        guard index > 0, index % Self.batchSaveInterval == 0 else { return }
        context.performAndWait { try? context.save() }
    }

    // MARK: - Explicit import

    /// `completion` (optional, on the main queue) receives the library-relative paths of the
    /// files actually copied in, once the whole batch — dedup included — is done: the Mac uses
    /// it to open a comic double-clicked in the Finder right after importing it.
    func importFiles(
        _ urls: [URL],
        into context: NSManagedObjectContext,
        cleaningTemporaryDirectories temporaryDirectories: [URL] = [],
        completion: (([String]) -> Void)? = nil
    ) {
        let backgroundContext = sharedScanContext(for: context)
        let statusToken = beginStatus(urls.count == 1
            ? AppLocalization.localizedString("Importazione…", comment: "Import progress")
            : localizedProgress("Importazione di %@ fumetti…", urls.count))

        workQueue.async { [weak self] in
            defer {
                for directory in temporaryDirectories {
                    try? FileManager.default.removeItem(at: directory)
                }
            }
            guard let self = self else { return }
            defer { self.endStatus(token: statusToken) }
            var importedPaths: [String] = []
            for (index, url) in urls.enumerated() {
                self.saveIfBatchIsFull(at: index, in: backgroundContext)
                if urls.count > 1 {
                    self.updateStatus(self.localizedProgress("Importazione di %@ di %@…", index + 1, urls.count), token: statusToken)
                }
                if let path = self.importSingleFile(url, into: backgroundContext, saveImmediately: urls.count == 1) {
                    importedPaths.append(path)
                }
            }
            if urls.count > 1 {
                backgroundContext.performAndWait { try? backgroundContext.save() }
            }
            self.deduplicateComics(in: backgroundContext)
            self.backfillSeriesNames(in: backgroundContext)
            if let completion {
                DispatchQueue.main.async { completion(importedPaths) }
            }
        }
    }

    /// The context must be created on the caller's thread (always the main one: the public
    /// entry points are invoked by SwiftUI), not inside `workQueue`, so that access to
    /// `scanContext` stays confined to a single thread.
    func sharedScanContext(for context: NSManagedObjectContext) -> NSManagedObjectContext {
        if let existing = scanContext, existing.persistentStoreCoordinator === context.persistentStoreCoordinator {
            return existing
        }
        guard let coordinator = context.persistentStoreCoordinator else { return context }

        let bg = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        bg.persistentStoreCoordinator = coordinator
        bg.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        // Lives as long as the app: without these two, it would keep serving the values it
        // loaded the objects with the first time, ignoring both changes made from the UI
        // and records that arrived from CloudKit.
        bg.automaticallyMergesChangesFromParent = true
        bg.stalenessInterval = 0
        scanContext = bg
        return bg
    }

    /// Copies `url` into the library folder, then registers it. Used for external files
    /// (system picker, download from a remote account, "open with").
    @discardableResult
    private func importSingleFile(_ url: URL, into context: NSManagedObjectContext, saveImmediately: Bool = true) -> String? {
        let ext = url.pathExtension
        guard let format = ComicFormat(fileExtension: ext) else {
            reportError(AppLocalization.format(
                "Formato non supportato: .%@",
                comment: "Unsupported imported comic file format",
                arguments: [ext as NSString]
            ))
            return nil
        }

        // A plain .zip/.rar/.7z might be anything: no library entry unless it has pages.
        if ComicFormat.isGenericArchive(ext) {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            let pages = (try? ComicPageProviderFactory.makeProvider(for: url, format: format))?.pageCount ?? 0
            guard pages > 0 else {
                reportError(AppLocalization.format(
                    "%@ non contiene pagine di un fumetto.",
                    comment: "Imported archive without page images",
                    arguments: [url.lastPathComponent as NSString]
                ))
                return nil
            }
        }

        do {
            let imported = try LibraryStorage.importFile(from: url)
            registerComic(
                relativePath: imported.relativePath, format: format, storedOnDevice: imported.storedOnDevice,
                into: context, saveImmediately: saveImmediately
            )
            return imported.relativePath
        } catch {
            DiagnosticLog.log("Import file failed: \(error.localizedDescription)")
            reportError(AppLocalization.userFacingError(error))
            return nil
        }
    }

    /// What can be extracted by opening a comic's archive. No Core Data object inside:
    /// the analysis is the slow part and lives outside the context, insertion is separate.
    struct ComicAnalysis {
        let pageCount: Int
        let coverData: Data?
        let metadata: ComicInfoMetadata?
    }

    /// Opens the archive and extracts its pages, cover and ComicInfo metadata. `nil` if the
    /// file can't be opened (corrupted or protected archive): the caller decides whether to
    /// register it anyway.
    ///
    /// Expensive: fully decompresses page 0. Must never be called on a file that's still
    /// an iCloud placeholder — see `registerComic`.
    static func analyzeComic(at url: URL, format: ComicFormat) -> ComicAnalysis? {
        // Drained per comic: the callers loop over hundreds of files inside a single block, and
        // without this every decoded page (~90 MB for a scanned PDF) stayed in memory until the
        // whole batch ended, freezing the iPad.
        autoreleasepool {
            if format == .epub, let book = (try? TextEPUBBook.open(fileURL: url)) ?? nil {
                return analysis(of: book)
            }
            guard let provider = try? ComicPageProviderFactory.makeProvider(for: url, format: format) else {
                return nil
            }

            var coverData: Data?
            if provider.pageCount > 0 {
                let rawCoverData = (try? provider.rawData(atPage: 0)).flatMap { $0 }
                if let rawCoverData = rawCoverData {
                    coverData = ThumbnailGenerator.makeThumbnailData(fromSourceData: rawCoverData)
                } else if let coverImage = try? provider.coverImage(atPage: 0, maxDimension: ThumbnailGenerator.maxDimension) {
                    coverData = ThumbnailGenerator.makeThumbnailData(from: coverImage)
                }
            }

            let metadata = provider.comicInfoXML.flatMap { ComicInfoMetadata.parse(from: $0) }
            return ComicAnalysis(pageCount: provider.pageCount, coverData: coverData, metadata: metadata)
        }
    }

    /// Title to display: the one from ComicInfo if present, otherwise series + number,
    /// otherwise the file name. Shared between registration and the deferred completion of
    /// iCloud placeholders, so a comic's title doesn't change depending on when it was read.
    static func displayTitle(from metadata: ComicInfoMetadata?, fallbackTitle: String) -> String {
        if let title = metadata?.title { return title }
        if let series = metadata?.series {
            return metadata?.number.map { "\(series) #\($0)" } ?? series
        }
        return fallbackTitle
    }

    /// Analyzes and inserts into Core Data a file that's ALREADY present in the library folder
    /// (no copy). Used by `rebuildLibrary`, where the file exists but the record is missing.
    ///
    /// Does nothing if that `relativePath` is already in the library: a file is a single comic,
    /// and the check comes before opening the archive because that's also what prevents
    /// regenerating the thumbnails of half the library on every pass.
    /// `saveImmediately` is `false` when the caller is registering a whole batch (which saves every
    /// `batchSaveInterval` comics): saving after
    /// every single comic serializes the main thread behind one Core Data change-notification
    /// (and, on a `@FetchRequest`-backed list, one re-fetch) per item — with a hundred comics
    /// that pegs the main thread for seconds, freezing the progress overlay's spinner and label
    /// until the batch finishes instead of counting up.
    /// `storedOnDevice`: the file is in this device's folder (`LibraryStorage.deviceRootURL`), and
    /// the record goes to the never-mirrored store; otherwise it's in the shared library root.
    func registerComic(
        relativePath: String,
        format: ComicFormat,
        storedOnDevice: Bool = false,
        into context: NSManagedObjectContext,
        saveImmediately: Bool = true
    ) {
        guard !isRegistered(relativePath: relativePath, storedOnDevice: storedOnDevice, in: context) else { return }

        let destinationURL = LibraryStorage.fileURL(forRelativePath: relativePath, storedOnDevice: storedOnDevice)
        let defaultDirection = ReadingDirection.userDefault()

        // An iCloud comic not yet downloaded is registered "empty", without opening the archive:
        // reading it would force its materialization, i.e. the full download of the file — and
        // with a freshly synced library that means downloading dozens of comics in a row,
        // without the user asking for it and without the downloads showing up anywhere.
        // The cover and page count are filled in by `backfillPlaceholderMetadata` once the file arrives.
        let isPlaceholder = LibraryStorage.isPendingDownload(destinationURL)
        let analysis = isPlaceholder ? nil : Self.analyzeComic(at: destinationURL, format: format)

        let pageCount = analysis?.pageCount ?? 0
        let coverData = analysis?.coverData
        let metadata = analysis?.metadata

        let fallbackTitle = ComicFormat.baseTitle(relativePath)
        let title = Self.displayTitle(from: metadata, fallbackTitle: fallbackTitle)
        let seriesName = metadata?.series ?? Self.deriveSeriesName(fromFallbackTitle: fallbackTitle)

        context.performAndWait {
            // Re-check after reading the archive: opening it and generating the thumbnail can
            // take seconds, long enough that in the meantime the same path may have arrived
            // from CloudKit and been merged into this context.
            guard !isRegisteredWithinContext(relativePath: relativePath, storedOnDevice: storedOnDevice, in: context) else { return }
            let comic = ComicEntity.create(
                title: title,
                seriesName: seriesName,
                relativePath: relativePath,
                format: format,
                readingDirection: defaultDirection,
                storedOnDevice: storedOnDevice,
                in: context
            )
            comic.pageCount = Int32(pageCount)
            CoverThumbnailCache.invalidate(for: comic)
            comic.coverImageDataInline = coverData
            if saveImmediately {
                try? context.save()
            }
            // Only a single registration is logged (a comic the user just added): bulk passes —
            // a fresh device registering the whole library — have their own summary line
            // ("ritrovati N"), and iCloud placeholders aren't an import at all.
            if saveImmediately && !isPlaceholder {
                DiagnosticLog.log("Importato \"\(title)\" (\(format.rawValue), \(pageCount) pagine)")
            }
        }
    }

    /// Whether a record already points at `relativePath` in the given folder: the shared library
    /// (iCloud or remote-account rows, which share its namespace) or this device's folder. The two
    /// are separate namespaces — "Batman 1.cbz" on the device and in iCloud are two different files.
    func isRegistered(relativePath: String, storedOnDevice: Bool = false, in context: NSManagedObjectContext) -> Bool {
        var found = false
        context.performAndWait {
            found = isRegisteredWithinContext(relativePath: relativePath, storedOnDevice: storedOnDevice, in: context)
        }
        return found
    }

    /// To be called from inside a context `perform` block already.
    private func isRegisteredWithinContext(relativePath: String, storedOnDevice: Bool, in context: NSManagedObjectContext) -> Bool {
        let request = ComicEntity.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "relativePath == %@", relativePath),
            ComicEntity.kindPredicate(storedOnDevice: storedOnDevice)
        ])
        request.fetchLimit = 1
        return ((try? context.count(for: request)) ?? 0) > 0
    }

    /// Many scanned CBZ/CBR files don't have a ComicInfo.xml with a series: without a fallback,
    /// they'd all end up dumped into "Other comics" instead of being grouped by title. If the
    /// title ends with a number (e.g. "Topolino 3595"), we strip it and use the rest as the
    /// series name ("Topolino"). First, though, the trailing decorations of scanned releases
    /// are removed (see `LibraryGrouping.titleWithoutTrailingDecorations`), otherwise a
    /// "Topolino 3652 (Panini 2025-11-19) [c2c CPPD]" wouldn't end with a number and would be
    /// left without a series.
    static func deriveSeriesName(fromFallbackTitle title: String) -> String? {
        // Underscores stand in for spaces in many scanned file names ("Roy_Rogers_And_Trigger_096"):
        // without this the number isn't preceded by whitespace and nothing is found.
        let title = LibraryGrouping.titleWithoutTrailingDecorations(title.replacingOccurrences(of: "_", with: " "))
        // In order:
        // - an issue number, then a dash and the issue's own title ("Saga 1 - Chapter One (2012)":
        //   the decorations are gone already). The dash is what tells it from a name with a
        //   number inside ("Fantastici 4 contro Doom"); the leftmost match wins, so a "Part 2"
        //   at the end of the issue title doesn't count.
        // - a trailing number, with the word that introduces it ("Title Part 2", "Tome 3", "Title v02"):
        //   without the word the series would be "Title Part".
        // - a trailing issue number, or a zero-padded one followed by the issue's own title
        //   ("Four Color Comic 0001 Little Joe"). Only zero-padded: "Fantastici 4 contro Doom"
        //   has a plain number in the middle of its name.
        let patterns = [
            #"\s+#?\d+[A-Za-z]?\s*[-–—:]\s+\S.*$"#,
            #"(?i)[\s,.\-]+(?:part|pt\.?|vol\.?|volume|v|tome|tomo|parte|deel|livre)\s*#?\d+\s*$"#,
            #"\s+#?\d+\s*$"#,
            #"\s+#?0\d+\s+\S.*$"#,
            // "Title c01 Xxx", "Title ch. 12 Xxx", "Title chapter 3 Xxx": the chapter marker and what follows.
            #"(?i)\s+(?:c|ch|chap|chapter|cap|capitolo|chapitre|kapitel)\.?\s*#?\d+[a-z]?(?:\s.*)?$"#,
            // "Title 01. Xxx" / "Title 01) Xxx": the number closed by a full stop or bracket.
            #"\s+#?\d+[a-zA-Z]?[.)]\s+\S.*$"#,
            // "Title season 2 v1 Xxx": a volume marker followed by the issue's own title.
            #"(?i)\s+v\d+\s+\S.*$"#
        ]
        for pattern in patterns {
            guard let range = title.range(of: pattern, options: .regularExpression) else { continue }
            let series = String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !series.isEmpty { return series }
        }
        return nil
    }

    /// The series 1.0.17 and earlier derived from a title: what a comic grouped automatically
    /// then carries as `seriesName`, so it can be told apart from a name the user picked.
    static func legacyDerivedSeriesName(fromFallbackTitle title: String) -> String? {
        let title = LibraryGrouping.titleWithoutTrailingDecorations(title.replacingOccurrences(of: "_", with: " "))
        for pattern in [#"\s+#?\d+\s*$"#, #"\s+#?0\d+\s+\S.*$"#] {
            guard let range = title.range(of: pattern, options: .regularExpression) else { continue }
            let series = String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !series.isEmpty { return series }
        }
        return nil
    }

    private func reportError(_ message: String) {
        DiagnosticLog.log("Errore import: \(message)")
        DispatchQueue.main.async {
            self.importError = message
        }
    }

    /// A stack, not a counter: an explicit import can start while an automatic scan is still
    /// running on the same `workQueue`, and whichever finishes first must not turn off the
    /// indicator while the other is still working. Keeping each operation's text too (not just
    /// how many there are) serves long passes: they can update their own count even while
    /// another one is temporarily holding the label, and when that one finishes the indicator
    /// goes back to the right phrase instead of staying frozen on one from an operation that's
    /// already done.
    func localizedProgress(_ key: String, _ values: Int...) -> String {
        AppLocalization.format(key, comment: "Library operation progress", arguments: values.map { NSNumber(value: $0) })
    }

    @discardableResult
    func beginStatus(_ text: String) -> Int {
        pendingLock.lock()
        nextStatusToken += 1
        let token = nextStatusToken
        statusStack.append((token: token, text: text))
        pendingLock.unlock()
        publishStatus(text)
        return token
    }

    /// Changes operation `token`'s text without touching the stack. Publishes only if that
    /// operation is at the top, i.e. if its label is the one currently visible.
    func updateStatus(_ text: String, token: Int) {
        pendingLock.lock()
        guard let index = statusStack.firstIndex(where: { $0.token == token }) else {
            pendingLock.unlock()
            return
        }
        statusStack[index].text = text
        let isVisible = index == statusStack.count - 1
        pendingLock.unlock()
        guard isVisible else { return }
        publishStatus(text)
    }

    func endStatus(token: Int) {
        pendingLock.lock()
        statusStack.removeAll { $0.token == token }
        let resumed = statusStack.last?.text
        pendingLock.unlock()
        publishStatus(resumed)
    }

    private func publishStatus(_ status: String?) {
        let apply = {
            self.importStatus = status
            self.isImporting = status != nil
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    /// The file is only removed if no other record points to the same `relativePath`:
    /// as long as duplicate records exist (see `deduplicateComics`), deleting one would delete
    /// the shared file and leave its twin pointing at nothing — the comic would disappear.
    func delete(_ comic: ComicEntity, from context: NSManagedObjectContext) {
        let relativePath = comic.relativePath ?? ""
        // Resolved before the delete: a remote-account comic's file lives in the remote
        // cache (or, if downloaded by an older version, in the root), a device comic's in the
        // device folder, not always the root.
        let fileURL = comic.fileURL
        let storedOnDevice = comic.isStoredOnDevice
        let identifier = comic.objectID.uriRepresentation().absoluteString
        let comicID = comic.id
        context.delete(comic)
        try? context.save()
        ComicTextIndex.deleteIndex(forComicIdentifier: identifier)
        // Only once no row carries the id any more: an undeduplicated twin with the same id
        // (a move interrupted halfway) is still the same protected comic.
        if let comicID, !isIDInUse(comicID, in: context) {
            protection.forget(id: comicID)
        }

        guard shouldRemoveFile(forRelativePath: relativePath, storedOnDevice: storedOnDevice, in: context) else { return }
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// There's only one file on disk and duplicate records share it: it can only be deleted
    /// once no record in the library references it anymore (in the same folder: a device comic
    /// and an iCloud one with the same name are two files).
    func shouldRemoveFile(forRelativePath relativePath: String, storedOnDevice: Bool = false, in context: NSManagedObjectContext) -> Bool {
        guard !relativePath.isEmpty else { return false }
        return !isRegistered(relativePath: relativePath, storedOnDevice: storedOnDevice, in: context)
    }

    /// Deduplication-only pass, without scanning the disk: needed because duplicates can
    /// arrive from CloudKit even when the sync folder is disabled and so `rebuildLibrary`
    /// never runs.
    func deduplicateLibrary(context: NSManagedObjectContext) {
        let backgroundContext = sharedScanContext(for: context)
        enqueue(.deduplicate) { [weak self] in
            // Col sync esplicito prima di fondere (vede il progresso in volo): senza,
            // il merge fotografava il vecchio e lo riesportava sopra il fresco. Il merge è
            // last-writer-wins, quindi fondere subito è sicuro: un progresso più fresco che
            // arriva dopo vince comunque al giro successivo.
            self?.deduplicateComics(in: backgroundContext, awaitRemoteProgress: true)
            self?.backfillSeriesNames(in: backgroundContext)
            // Another device may have collapsed a protected comic's duplicates into a row with a
            // different id: the protection moves onto it here (see `ProtectedComics.reconcile`).
            self?.reconcileProtectedComics(in: backgroundContext)
        }
    }

    // MARK: - Automatic scans

    /// Queues `work` on the serial queue, skipping requests already waiting of the same kind.
    private func enqueue(_ kind: ScanKind, _ work: @escaping () -> Void) {
        pendingLock.lock()
        let alreadyQueued = pendingScans.contains(kind)
        pendingScans.insert(kind)
        pendingLock.unlock()
        guard !alreadyQueued else { return }

        workQueue.async { [weak self] in
            self?.pendingLock.lock()
            self?.pendingScans.remove(kind)
            self?.pendingLock.unlock()
            work()
        }
    }

    /// Like `enqueue`, but also raises the loading banner atomically with the queueing.
    /// A trigger coalesced while one is already waiting must not create a banner of its
    /// own: its `endStatus` would never run and the label would stay on screen forever —
    /// that's how "Ricostruzione libreria…" got stuck after resync bursts (foreground +
    /// periodic rescan + tracker updates) piled onto a busy queue.
    private func enqueueShowingStatus(_ kind: ScanKind, _ text: String, _ work: @escaping () -> Void) {
        pendingLock.lock()
        guard !pendingScans.contains(kind) else {
            pendingLock.unlock()
            return
        }
        pendingScans.insert(kind)
        nextStatusToken += 1
        let token = nextStatusToken
        statusStack.append((token: token, text: text))
        pendingLock.unlock()
        publishStatus(text)

        workQueue.async { [weak self] in
            self?.pendingLock.lock()
            self?.pendingScans.remove(kind)
            self?.pendingLock.unlock()
            work()
            self?.endStatus(token: token)
        }
    }

    /// Registers in the library the comics dropped into the app's Documents folder from the
    /// Finder (`UIFileSharingEnabled`, device connected via USB → "Files" tab) or from Files.
    ///
    /// Deliberately kept separate from `rebuildLibrary`, not a special case of it: that one
    /// deletes records whose file no longer exists, and on an iCloud library files not yet
    /// downloaded may very well not exist on disk. This pass, instead, is purely additive, so
    /// it can run on every foreground event without gating on iCloud and without risking
    /// emptying the library.
    func adoptFilesDroppedInDocuments(context: NSManagedObjectContext) {
        let backgroundContext = sharedScanContext(for: context)
        enqueue(.adopt) { [weak self] in
            self?.performAdoptFilesDroppedInDocuments(in: backgroundContext)
        }
    }

    func performAdoptFilesDroppedInDocuments(in context: NSManagedObjectContext) {
        // Files of remote-account comics (downloaded by older versions into local Documents
        // while iCloud was off) must stay out of the iCloud root: moved there they'd upload
        // and show up on other devices as new local comics.
        // Comics already kept on this device own their file in Documents: with the library back
        // in iCloud mode, "adopting" it into the container would leave their record pointing at
        // nothing. They move only through `LibraryLocationMover`, on the user's request.
        var excludedPaths: Set<String> = []
        context.performAndWait {
            let request = ComicEntity.fetchRequest()
            request.predicate = NSCompoundPredicate(orPredicateWithSubpredicates: [
                NSPredicate(format: "sourceAccountID != nil"),
                ComicEntity.storedOnDevicePredicate
            ])
            excludedPaths = Set(((try? context.fetch(request)) ?? []).compactMap(\.relativePath))
        }
        let adoption = LibraryStorage.adoptFilesDroppedInLocalDocuments(excluding: excludedPaths)
        let candidates = adoption.paths
        let storedOnDevice = adoption.storedOnDevice
        guard !candidates.isEmpty else { return }

        var knownPaths: Set<String> = []
        context.performAndWait {
            let request = ComicEntity.fetchRequest()
            request.predicate = ComicEntity.kindPredicate(storedOnDevice: storedOnDevice)
            guard let comics = try? context.fetch(request) else { return }
            knownPaths = Set(comics.compactMap { $0.relativePath })
        }

        let newPaths = candidates.filter { !knownPaths.contains($0) }
        guard !newPaths.isEmpty else { return }

        let statusToken = beginStatus(newPaths.count == 1
            ? AppLocalization.localizedString("Aggiungo 1 fumetto…", comment: "Import progress")
            : localizedProgress("Aggiungo %@ fumetti…", newPaths.count))
        defer { endStatus(token: statusToken) }
        let startedAt = Date()
        for (index, relativePath) in newPaths.enumerated() {
            saveIfBatchIsFull(at: index, in: context)
            if newPaths.count > 1 {
                updateStatus(localizedProgress("Aggiungo %@ di %@…", index + 1, newPaths.count), token: statusToken)
            }
            guard let format = ComicFormat(fileExtension: (relativePath as NSString).pathExtension) else { continue }
            registerComic(
                relativePath: relativePath, format: format, storedOnDevice: storedOnDevice,
                into: context, saveImmediately: newPaths.count == 1
            )
        }
        if newPaths.count > 1 {
            context.performAndWait { try? context.save() }
        }
        DiagnosticLog.log("File Sharing: aggiunti \(newPaths.count) fumetti dalla cartella Documents in \(Self.formatted(duration: Date().timeIntervalSince(startedAt)))")
        deduplicateComics(in: context)
        backfillSeriesNames(in: context)
    }

    /// Recovery tool: removes from the library comics whose file no longer exists
    /// (e.g. deleted manually from Finder/Files), and registers files found in the library
    /// folder that aren't present yet — useful after restoring from a backup or a sync issue.
    /// `cloudKnownPaths` (relative paths che `NSMetadataQuery` vede nel container iCloud)
    /// impedisce di cancellare ciò che esiste in cloud ma non (ancora/più) in locale:
    /// durante download, eviction o riconciliazione `fileExists` mente in transitorio.
    /// `nil` (default) = stato iCloud ancora sconosciuto (query in gathering dopo un
    /// aggiornamento o un avvio a freddo): le cancellazioni si saltano, solo aggiunte.
    /// Usare `tracker.trustedPathsForRebuild`, mai `allRelativePaths` direttamente: un set
    /// vuoto significa "noto vuoto", `nil` "sconosciuto, non cancellare".
    /// `userInitiated` (Diagnostica's "Ricostruisci libreria"): missing comics are removed
    /// without waiting out `MissingFileGrace.missingWindow` — recent imports stay protected.
    func rebuildLibrary(context: NSManagedObjectContext, cloudKnownPaths: Set<String>? = nil, userInitiated: Bool = false) {
        // Set before queueing and consumed by the pass that runs: an automatic trigger already
        // waiting in the queue would otherwise swallow the user's request (same kind, coalesced).
        if userInitiated {
            pendingLock.lock()
            pendingUserInitiatedRebuild = true
            pendingLock.unlock()
        }
        // Banner subito, lavoro in coda: se la coda è occupata (es. pre-cache),
        // l'utente vede che il tap è stato preso invece di un bottone muto.
        // Atomico con l'accodamento (vedi `enqueueShowingStatus`): un banner creato
        // per un trigger poi accorpato non verrebbe mai spento.
        let backgroundContext = sharedScanContext(for: context)
        enqueueShowingStatus(.rebuild, AppLocalization.localizedString("Ricostruzione libreria…", comment: "Library rebuild progress")) { [weak self] in
            guard let self else { return }
            self.pendingLock.lock()
            let bypass = self.pendingUserInitiatedRebuild
            self.pendingUserInitiatedRebuild = false
            self.pendingLock.unlock()
            self.performRebuildLibrary(in: backgroundContext, cloudKnownPaths: cloudKnownPaths, bypassMissingGrace: bypass)
        }
    }

    func performRebuildLibrary(
        in context: NSManagedObjectContext,
        cloudKnownPaths: Set<String>? = nil,
        bypassMissingGrace: Bool = false,
        now: Date = Date(),
        graceDefaults: UserDefaults = .standard,
        roots: LibraryRoots = .current
    ) {
        var removedCount = 0
        var deferredMissingCount = 0
        var grace = MissingFileGrace.load(from: graceDefaults)
        var stillMissingKeys: Set<String> = []
        var keptCloudOnlyCount = 0
        var keptUnreachableCount = 0
        var revertedRemoteCount = 0
        /// Paths in the shared library's namespace (iCloud/shared comics and remote-account rows,
        /// which reserve their names there) and in this device's folder: two separate namespaces.
        var knownSharedPaths: Set<String> = []
        var knownDevicePaths: Set<String> = []
        /// Remote-account rows: older versions downloaded into the library root, which without
        /// iCloud was Documents — the device folder (and on tvOS remote downloads still live there).
        var remotePaths: Set<String> = []
        // Solo un set noto autorizza le cancellazioni; con `nil` è censimento soltanto.
        // Né quando la cartella libreria in uso e la disponibilità di iCloud non concordano
        // (account iCloud appena cambiato, root ancora da ricalcolare): i file che vediamo
        // sarebbero quelli della cartella sbagliata, e cancellare svuoterebbe la libreria.
        let rootIsConsistent = roots.sharedIsConsistent
        let deletionsAllowed = cloudKnownPaths != nil && rootIsConsistent
        context.performAndWait {
            // Prima gli orfani (segnaposto di account eliminati, che il ciclo sotto
            // salterebbe come tutti i placeholder): senza questo Ricostruisci
            // sembrerebbe non fare niente dopo un'eliminazione account.
            removedCount += ComicEntity.deletePlaceholdersWithMissingAccount(in: context)
            // Downloads of deleted accounts whose file sits in the iCloud root become iCloud
            // comics (see `adoptOrphanedRootDownloads`) — before the loop, so the adopted rows'
            // paths count as known and phase two doesn't register the same file again. Only with
            // a consistent root: otherwise "file in the root" would be judged on the wrong folder.
            if rootIsConsistent {
                ComicEntity.adoptOrphanedRootDownloads(in: context)
            }
            // No iCloud Drive here: shared comics whose file is in this device's folder are this
            // device's own, saved before `storedOnDevice` existed — out of CloudKit with them,
            // before the loop judges them (see `convertLegacySharedComicsToDevice`). Once only:
            // afterwards a matching name is another device's comic, never this one's.
            if !roots.sharedIsCloud, rootIsConsistent, !graceDefaults.bool(forKey: Self.legacyDeviceConversionKey) {
                ComicEntity.convertLegacySharedComicsToDevice(in: context, deviceRoot: roots.device, protection: protection)
                try? context.save()
                graceDefaults.set(true, forKey: Self.legacyDeviceConversionKey)
            }
            let request = ComicEntity.fetchRequest()
            guard let comics = try? context.fetch(request) else { return }
            for comic in comics {
                // A remote-account placeholder has no local file yet by design (it downloads on
                // first open, see `RemoteAccountScanner`/`ComicDownloadService`) — the missing-file
                // check below would otherwise delete every placeholder on the very next rescan.
                if comic.isRemotePlaceholder {
                    // `ComicDownloadService.downloadRemotePlaceholder` writes the file to disk
                    // before it flips this flag off and saves — a rescan landing in that window
                    // would otherwise see a placeholder whose file already exists, skip it here,
                    // and then have phase two below "discover" that same file as unregistered and
                    // import it a second time. Registering its path regardless of the flag closes
                    // that window without having to make the flag flip and the file write atomic.
                    // (Gli orfani — account eliminato — sono già stati rimossi sopra in blocco.)
                    let path = comic.relativePath ?? ""
                    if !path.isEmpty { knownSharedPaths.insert(path) }
                    continue
                }
                let path = comic.relativePath ?? ""
                // Remote-account comic already downloaded: its file is in the remote cache
                // (or the root, if downloaded by an older version) and has nothing to do with
                // iCloud's state. A missing file isn't a reason to drop the record (and its
                // progress): it goes back to being a placeholder and downloads again on open.
                if comic.sourceAccountID != nil {
                    if !path.isEmpty {
                        knownSharedPaths.insert(path)
                        remotePaths.insert(path)
                    }
                    // Same guards as the deletion below: an older download can live in the
                    // iCloud root, where `fileExists` lies while iCloud reconciles.
                    if !path.isEmpty, deletionsAllowed, !(cloudKnownPaths?.contains(path) ?? false),
                       !LibraryStorage.isPresent(comic.fileURL) {
                        comic.isRemotePlaceholder = true
                        revertedRemoteCount += 1
                    }
                    continue
                }
                // Comic kept on this device: an ordinary file in a local folder, no cloud state to
                // wait for — missing is missing (still after the grace period, like the others).
                if comic.isStoredOnDevice {
                    if !path.isEmpty, FileManager.default.fileExists(atPath: roots.device.appendingPathComponent(path).path) {
                        knownDevicePaths.insert(path)
                        continue
                    }
                    let graceKey = comic.id?.uuidString ?? path
                    if grace.shouldDelete(
                        key: graceKey, dateAdded: comic.dateAdded, now: now, bypassMissingWindow: bypassMissingGrace,
                        protectsRecentImport: false
                    ) {
                        let identifier = comic.objectID.uriRepresentation().absoluteString
                        context.delete(comic)
                        removedCount += 1
                        ComicTextIndex.deleteIndex(forComicIdentifier: identifier)
                    } else {
                        deferredMissingCount += 1
                        stillMissingKeys.insert(graceKey)
                        if !path.isEmpty { knownDevicePaths.insert(path) }
                    }
                    continue
                }
                // Shared comic on a device without iCloud Drive (tvOS, iCloud Drive off): its file
                // is in another device's iCloud container and can never be here. Never deleted —
                // the deletion would reach every device through CloudKit and take the comic (and
                // its progress) away from the devices that do have the file. Hidden from the
                // library instead (see `LibraryVisibility`).
                guard roots.sharedIsCloud else {
                    keptUnreachableCount += 1
                    if !path.isEmpty { knownSharedPaths.insert(path) }
                    continue
                }
                // Stato cloud sconosciuto: censimento soltanto, mai cancellare — cancellare
                // qui svuoterebbe la libreria a ogni avvio a freddo finché iCloud riconcilia.
                guard deletionsAllowed else {
                    knownSharedPaths.insert(path)
                    continue
                }
                let url = roots.shared.appendingPathComponent(path)
                let existsLocally = !path.isEmpty && FileManager.default.fileExists(atPath: url.path)
                // Mai cancellare ciò che esiste su iCloud ma non (ancora/più) in locale:
                // durante download, eviction o riconciliazione `fileExists` mente in
                // transitorio, e cancellare qui innesca il loop togli/rimetti (la fase 2
                // ri-registra da zero appena il file ricompare, col progresso azzerato).
                // Solo ciò che manca sia in locale che in cloud è davvero sparito.
                if !existsLocally && (path.isEmpty || !(cloudKnownPaths?.contains(path) ?? false)) {
                    // Not straight away: see `MissingFileGrace` (CloudKit can deliver the record
                    // of a comic imported elsewhere long before iCloud Drive delivers its file).
                    let graceKey = comic.id?.uuidString ?? path
                    if grace.shouldDelete(key: graceKey, dateAdded: comic.dateAdded, now: now, bypassMissingWindow: bypassMissingGrace) {
                        let identifier = comic.objectID.uriRepresentation().absoluteString
                        context.delete(comic)
                        removedCount += 1
                        ComicTextIndex.deleteIndex(forComicIdentifier: identifier)
                    } else {
                        deferredMissingCount += 1
                        stillMissingKeys.insert(graceKey)
                        knownSharedPaths.insert(path)
                    }
                } else {
                    if !existsLocally { keptCloudOnlyCount += 1 }
                    knownSharedPaths.insert(path)
                }
            }
            try? context.save()
        }
        // Only a pass that actually judged deletions may touch the grace record: with an unknown
        // cloud state nothing was evaluated, and pruning would reset every pending countdown.
        // (Device comics are always judged, but pruning without the shared ones' keys would reset
        // theirs: same rule for both.)
        if deletionsAllowed || !roots.sharedIsCloud {
            grace.prune(keeping: stillMissingKeys)
            grace.save(to: graceDefaults)
        }

        // Phase two: files with no record. The iCloud container is scanned only when it is the
        // shared root; this device's folder only when new comics are kept here — in iCloud mode
        // Documents is an inbox, emptied into the container by `adoptFilesDroppedInDocuments`.
        var unknownFiles: [(url: URL, storedOnDevice: Bool)] = []
        func comicFiles(in folder: URL) -> [URL] {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            return files.filter { ComicFormat(fileExtension: $0.pathExtension) != nil }
        }
        if roots.sharedIsCloud {
            unknownFiles += comicFiles(in: roots.shared)
                .filter { !knownSharedPaths.contains($0.lastPathComponent) }
                .map { ($0, false) }
        }
        if roots.importsToDevice {
            // Same folder as the shared root without iCloud Drive: a shared row whose file is here
            // (not converted yet, e.g. an inconsistent root) already stands for it.
            // Never a remote download's file either: it has its row already.
            let known = (roots.sharesFolder ? knownDevicePaths.union(knownSharedPaths) : knownDevicePaths).union(remotePaths)
            unknownFiles += comicFiles(in: roots.device)
                .filter { !known.contains($0.lastPathComponent) }
                .map { ($0, true) }
        }

        // The indicator only lights up now, not at the start of the pass: the scan runs on
        // every foreground event and every 3 minutes, and almost always finds nothing to do —
        // showing "Importing…" in those cases left the user staring at an unexplained banner.
        let statusToken = unknownFiles.isEmpty
            ? nil
            : beginStatus(unknownFiles.count == 1
                ? AppLocalization.localizedString("Aggiungo 1 fumetto…", comment: "Import progress")
                : localizedProgress("Aggiungo %@ fumetti…", unknownFiles.count))
        defer { if let statusToken = statusToken { endStatus(token: statusToken) } }

        let startedAt = Date()
        for (index, file) in unknownFiles.enumerated() {
            saveIfBatchIsFull(at: index, in: context)
            if let statusToken = statusToken, unknownFiles.count > 1 {
                updateStatus(localizedProgress("Aggiungo %@ di %@…", index + 1, unknownFiles.count), token: statusToken)
            }
            guard let format = ComicFormat(fileExtension: file.url.pathExtension) else { continue }
            registerComic(
                relativePath: file.url.lastPathComponent, format: format, storedOnDevice: file.storedOnDevice,
                into: context, saveImmediately: unknownFiles.count == 1
            )
        }
        if unknownFiles.count > 1 {
            context.performAndWait { try? context.save() }
        }

        // "Stato iCloud sconosciuto" (query still gathering) is the normal state at every launch:
        // not logged. A root inconsistent with iCloud availability is not normal.
        if !rootIsConsistent {
            DiagnosticLog.log("Rebuild library: cartella libreria e disponibilità iCloud non concordano, nessuna cancellazione (solo aggiunte)")
        }
        if revertedRemoteCount > 0 {
            DiagnosticLog.log("Rebuild library: \(revertedRemoteCount) fumetti remoti senza file tornati segnaposto (si riscaricano all'apertura)")
        }
        if removedCount > 0 || !unknownFiles.isEmpty {
            let elapsed = Self.formatted(duration: Date().timeIntervalSince(startedAt))
            DiagnosticLog.log("Rebuild library: rimossi \(removedCount), ritrovati \(unknownFiles.count) in \(elapsed)")
        }
        if deferredMissingCount > 0 {
            DiagnosticLog.log("Rebuild library: \(deferredMissingCount) fumetti senza file né su iCloud, rimozione rimandata (aggiunti da poco o mancanti da meno di 30 minuti)")
        }
        if keptCloudOnlyCount > 0 {
            DiagnosticLog.log("Rebuild library: tenuti \(keptCloudOnlyCount) presenti su iCloud ma non in locale (non cancellati)")
        }
        if keptUnreachableCount > 0, keptUnreachableCount != lastKeptUnreachableCount {
            DiagnosticLog.log("Rebuild library: \(keptUnreachableCount) fumetti iCloud di altri dispositivi tenuti e nascosti (iCloud Drive non disponibile qui)")
        }
        lastKeptUnreachableCount = keptUnreachableCount

        deduplicateComics(in: context)
        backfillSeriesNames(in: context)
        reconcileProtectedComics(in: context, now: now)
    }

    /// Keeps the protected comics in line with the library: hints refreshed, protection carried
    /// over to the row another device kept, orphans dropped after `ProtectedComics.pruneGrace`.
    /// A dictionary fetch of four attributes, so a pass over the whole library never faults in
    /// objects (or their covers). Skipped on a failed fetch: no rows must not read as "all gone".
    func reconcileProtectedComics(in context: NSManagedObjectContext, now: Date = Date()) {
        guard protection.protectedCount > 0 else { return }
        context.performAndWait {
            let objectIDExpression = NSExpressionDescription()
            objectIDExpression.name = "objectID"
            objectIDExpression.expression = NSExpression.expressionForEvaluatedObject()
            objectIDExpression.expressionResultType = .objectIDAttributeType
            let request = NSFetchRequest<NSDictionary>(entityName: "ComicEntity")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = [objectIDExpression, "id", "relativePath", "storedOnDevice", "sourceAccountID"]
            guard let results = try? context.fetch(request) else { return }
            let rows: [ProtectedComics.Row] = results.compactMap { result in
                guard let objectID = result["objectID"] as? NSManagedObjectID else { return nil }
                return ProtectedComics.Row(
                    objectID: objectID,
                    id: result["id"] as? UUID,
                    relativePath: result["relativePath"] as? String,
                    storedOnDevice: (result["storedOnDevice"] as? NSNumber)?.boolValue == true,
                    isRemote: result["sourceAccountID"] != nil
                )
            }
            let needingIDs = protection.reconcile(rows: rows, now: now)
            let adopted = needingIDs.compactMap { try? context.existingObject(with: $0) as? ComicEntity }
            guard !adopted.isEmpty else { return }
            protection.setProtected(adopted, true)
            try? context.save()
        }
    }

    private func isIDInUse(_ id: UUID, in context: NSManagedObjectContext) -> Bool {
        let request = ComicEntity.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", id as CVarArg)
        return ((try? context.count(for: request)) ?? 0) > 0
    }

    // MARK: - Completing iCloud placeholders

    /// Fills in the cover, page count, and metadata of comics registered as iCloud placeholders
    /// (see `registerComic`), now that their bytes have arrived locally.
    func backfillPlaceholderMetadata(context: NSManagedObjectContext) {
        let backgroundContext = sharedScanContext(for: context)
        enqueue(.placeholderMetadata) { [weak self] in
            self?.performBackfillPlaceholderMetadata(in: backgroundContext)
        }
    }

    func performBackfillPlaceholderMetadata(in context: NSManagedObjectContext) {
        var candidates: [(objectID: NSManagedObjectID, relativePath: String, url: URL, format: ComicFormat)] = []
        var missingCoverCount = 0
        var legacyCoverCount = 0
        var missingFileCount = 0
        var pendingDownloadCount = 0
        var invalidCoverCount = 0
        context.performAndWait {
            let request = ComicEntity.fetchRequest()
            // Only the cover, not also "pageCount == 0": opening a just-downloaded comic
            // already has the reader write the page count (see `ReaderView.openProvider`), and
            // with that second condition the record would stop being a candidate while staying
            // without a cover until a reinstall. A comic in the library with no cover is by
            // definition one that needs completing, whatever path brought it there.
            //
            // No need for a dedicated attribute in the model: that would be local device state
            // that CloudKit would sync to other devices, where the file might already be
            // downloaded.
            guard let comics = try? context.fetch(request) else { return }
            for comic in comics {
                // A non-nil value can still be an unreadable/truncated image. Those records
                // used to be skipped forever by the nil-only predicate, leaving a blank cell.
                let inlineData = ObjCExceptionCatcher.safeBinaryValue(for: comic, key: "coverImageDataInline")
                if let inlineData, CoverThumbnailCache.canDecode(inlineData as Data) {
                    // Covers of earlier versions were ~400 KB PNGs, and they sync through
                    // CloudKit: re-encoded once as small JPEGs (no-op from then on).
                    if let compact = ThumbnailGenerator.compactedCoverData(inlineData as Data) {
                        comic.coverImageDataInline = compact
                        CoverThumbnailCache.invalidate(for: comic)
                    }
                    continue
                }
                if inlineData != nil {
                    ObjCExceptionCatcher.clearBinaryValue(for: comic, key: "coverImageDataInline")
                    CoverThumbnailCache.invalidate(for: comic)
                    invalidCoverCount += 1
                }
                missingCoverCount += 1
                // A staged migration may have been unable to move an external CloudKit
                // value. Preserve readable legacy covers in the per-device cache before
                // trying to rebuild from the archive.
                if let legacyData = ObjCExceptionCatcher.safeBinaryValue(for: comic, key: "coverImageData"),
                   CoverThumbnailCache.canDecode(legacyData as Data) {
                    comic.coverImageDataInline = ThumbnailGenerator.compactedCoverData(legacyData as Data) ?? legacyData as Data
                    CoverThumbnailCache.invalidate(for: comic)
                    legacyCoverCount += 1
                    continue
                }
                guard let relativePath = comic.relativePath, !relativePath.isEmpty else { continue }
                guard !pathsWithUnreadableArchive.contains(relativePath) else { continue }
                let url = comic.fileURL
                guard FileManager.default.fileExists(atPath: url.path) else {
                    missingFileCount += 1
                    continue
                }
                guard !LibraryStorage.isPendingDownload(url) else {
                    pendingDownloadCount += 1
                    continue
                }
                candidates.append((comic.objectID, relativePath, url, comic.format))
            }
            if context.hasChanges { try? context.save() }
        }
        if missingCoverCount > 0 {
            let summary = "Cover backfill: \(missingCoverCount) mancanti/non valide (\(invalidCoverCount) cache non valide), \(legacyCoverCount) recuperate dal campo CloudKit, \(candidates.count) archivi locali, \(pendingDownloadCount) da scaricare, \(missingFileCount) file non trovati"
            // Only when something happens or the picture changes: the same "8 da scaricare"
            // repeated on every rescan and every CloudKit import said nothing new.
            let didWork = legacyCoverCount > 0 || !candidates.isEmpty
            if didWork || summary != lastCoverBackfillSummary {
                DiagnosticLog.log(summary)
            }
            lastCoverBackfillSummary = summary
        }
        guard !candidates.isEmpty else { return }

        let statusToken = beginStatus(candidates.count == 1
            ? AppLocalization.localizedString("Preparo 1 fumetto…", comment: "Import progress")
            : localizedProgress("Preparo %@ fumetti…", candidates.count))
        defer { endStatus(token: statusToken) }

        let startedAt = Date()
        var completed = 0
        for (index, candidate) in candidates.enumerated() {
            if candidates.count > 1 {
                updateStatus(localizedProgress("Preparo %@ di %@…", index + 1, candidates.count), token: statusToken)
            }
            let url = candidate.url
            // An archive that opens but doesn't yield a cover would leave the record a
            // candidate again on the next pass too: for this list it counts as unreadable,
            // otherwise every scan would reopen it for nothing.
            let analysis = Self.analyzeComic(at: url, format: candidate.format)
            guard let analysis = analysis, analysis.coverData != nil else {
                pathsWithUnreadableArchive.insert(candidate.relativePath)
                DiagnosticLog.log("Nessuna copertina ricavabile da \"\(candidate.relativePath)\"")
                continue
            }
            apply(analysis, toComicWith: candidate.objectID, relativePath: candidate.relativePath, in: context)
            completed += 1
            saveIfBatchIsFull(at: completed, in: context)
        }
        context.performAndWait { if context.hasChanges { try? context.save() } }

        if completed > 0 {
            let elapsed = Self.formatted(duration: Date().timeIntervalSince(startedAt))
            DiagnosticLog.log("Completati \(completed) fumetti scaricati da iCloud in \(elapsed)")
        }
    }

    /// A text book's "pages" are its positions, see `TextPositionMap`.
    private static func analysis(of book: TextEPUBBook) -> ComicAnalysis {
        let cover = book.coverPath
            .flatMap(book.archive.data(at:))
            .flatMap(ThumbnailGenerator.makeThumbnailData(fromSourceData:))
        return ComicAnalysis(pageCount: book.positions.count, coverData: cover, metadata: nil)
    }

    /// The title is only rewritten if the ComicInfo proposes one different from the file name:
    /// otherwise a comic the user has already seen in the grid would change its name on its own.
    private func apply(
        _ analysis: ComicAnalysis,
        toComicWith objectID: NSManagedObjectID,
        relativePath: String,
        in context: NSManagedObjectContext
    ) {
        context.performAndWait {
            guard let comic = try? context.existingObject(with: objectID) as? ComicEntity else { return }
            comic.pageCount = Int32(analysis.pageCount)
            CoverThumbnailCache.invalidate(for: comic)
            comic.coverImageDataInline = analysis.coverData

            let fallbackTitle = ComicFormat.baseTitle(relativePath)
            let title = Self.displayTitle(from: analysis.metadata, fallbackTitle: fallbackTitle)
            if title != fallbackTitle {
                comic.title = title
            }
            if let series = analysis.metadata?.series {
                comic.seriesName = series
            }
        }
    }

    /// Human-readable duration for the Diagnostics log: distinguishing "12s" from "4m 30s"
    /// immediately tells whether a slow pass is archive analysis or waiting on the network.
    static func formatted(duration: TimeInterval) -> String {
        let seconds = Int(duration.rounded())
        guard seconds >= 60 else { return "\(seconds)s" }
        return "\(seconds / 60)m \(seconds % 60)s"
    }
}

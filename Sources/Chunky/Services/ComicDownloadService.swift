import Foundation
import CoreData

/// Downloads from iCloud a comic that on the device is still only a placeholder, registering
/// it in `DownloadManager` so it shows up on the Downloads screen with real progress and
/// the ability to cancel it.
///
/// Exists as a single entry point because the download can start from two different paths —
/// opening it in the reader and the explicit command in the library's context menu — and
/// they need to latch onto the same transfer instead of starting two: `DownloadManager`'s
/// deduplication is keyed, and the key (the file's path) has to be chosen the same way by both.
enum ComicDownloadService {
    /// Must be called from the main queue (`DownloadManager` is observed by the UI).
    /// Returns the registered item, which the caller can use to cancel; `nil` if the file
    /// was already local and there was nothing to download.
    ///
    /// `onProgress` (0...1) and `completion` arrive on the main queue. `completion` receives
    /// `nil` if the comic is now readable, otherwise the error — including cancellation.
    @discardableResult
    static func downloadIfNeeded(
        title: String,
        at url: URL,
        onProgress: ((Double) -> Void)? = nil,
        completion: ((Error?) -> Void)? = nil
    ) -> DownloadItem? {
        // No `onProgress` here: a file that's already local never had a download, and
        // publishing a 100% progress value would make the reader's download overlay
        // flash for an instant on a comic that opens right away.
        guard LibraryStorage.isPendingDownload(url) else {
            completion?(nil)
            return nil
        }

        // The key is the file's path: reopening the same comic while it's downloading latches
        // onto the already-running download instead of starting a second one.
        let item = DownloadManager.shared.register(title: title, key: url.path)
        onProgress?(item.fractionCompleted)

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try LibraryStorage.downloadIfNeeded(url, isCancelled: { item.isCancelled }) { progress in
                    // This `onProgress` arrives from the main queue during the download but from
                    // the background one in the "already downloaded" case: the UI can't be
                    // touched without explicitly bouncing to main.
                    DispatchQueue.main.async {
                        item.updateProgress(progress)
                        onProgress?(progress)
                    }
                }
                finish(item, key: url.path, error: nil, completion: completion)
            } catch {
                finish(item, key: url.path, error: error, completion: completion)
            }
        }
        return item
    }

    /// Convenience for callers that have the library record on hand. Branches to
    /// `downloadRemotePlaceholder` for a comic that came from `RemoteAccountScanner` — it has no
    /// local file at all yet, unlike an iCloud placeholder (a real, if not-yet-downloaded, file).
    @discardableResult
    static func downloadIfNeeded(
        comic: ComicEntity,
        onProgress: ((Double) -> Void)? = nil,
        completion: ((Error?) -> Void)? = nil
    ) -> DownloadItem? {
        if comic.isRemotePlaceholder {
            return downloadRemotePlaceholder(comic: comic, onProgress: onProgress, completion: completion)
        }
        let url = comic.fileURL
        return downloadIfNeeded(
            title: comic.title ?? "Fumetto",
            at: url,
            onProgress: onProgress,
            completion: completion
        )
    }

    /// Downloads a comic registered by `RemoteAccountScanner` from its source account, writes it
    /// to the placeholder's already-reserved `relativePath`, analyzes it the same way a normal
    /// import does (cover, page count, `ComicInfo.xml`), and flips it into a regular comic.
    @discardableResult
    private static func downloadRemotePlaceholder(
        comic: ComicEntity,
        onProgress: ((Double) -> Void)? = nil,
        completion: ((Error?) -> Void)? = nil
    ) -> DownloadItem? {
        guard let context = comic.managedObjectContext,
              let sourceAccountID = comic.sourceAccountID,
              let sourcePath = comic.sourceRelativePath,
              let sourceURL = URL(string: sourcePath),
              let relativePath = comic.relativePath,
              let format = ComicFormat(fileExtension: (relativePath as NSString).pathExtension) else {
            completion?(RemoteBrowsingError.invalidResponse)
            return nil
        }

        let accountRequest = RemoteAccountEntity.fetchRequest()
        accountRequest.predicate = NSPredicate(format: "id == %@", sourceAccountID as CVarArg)
        accountRequest.fetchLimit = 1
        guard let account = (try? context.fetch(accountRequest))?.first else {
            completion?(RemoteBrowsingError.invalidResponse)
            return nil
        }

        // A book that can't be opened here is never downloaded, pre-cache included.
        if TextBookSources.contains(sourcePath), let error = MainActor.assumeIsolated({ textBookAccess().error }) {
            completion?(error)
            return nil
        }

        // A download for this file is already in flight (e.g. the scan's pre-cache while the user
        // selects it in the browser): don't start a second transfer, just wait for the first.
        if let inFlight = DownloadManager.shared.item(forKey: sourcePath) {
            if let completion {
                waiters[sourcePath, default: []].append(completion)
            }
            return inFlight
        }

        let item = DownloadManager.shared.register(title: comic.title ?? "Fumetto", key: sourcePath)
        let entry = RemoteEntry(title: (relativePath as NSString).lastPathComponent, isContainer: false, url: sourceURL)
        let browser = makeBrowser(account.kind)

        // `@MainActor`, not a plain `Task { }`: `account` belongs to `context`, which is always
        // the main-queue-confined view context (both callers — ReaderView and
        // RemoteAccountScanner — pass it that way). `browser.download(entry:account:)` reads
        // `account`'s host/credentials synchronously before its own network `await`; without
        // pinning this task to the main actor, that read could land on an arbitrary background
        // thread, which is exactly the Core Data threading violation this comment is here to
        // prevent from creeping back in.
        Task { @MainActor in
            do {
                // Solo SMB riporta l'avanzamento al badge sulla copertina: gli altri
                // backend usano il percorso generico senza progress (spinner).
                // A linked folder: nothing to download, the comic is analyzed where it is.
                if account.kind == .folder {
                    guard let inPlace = FolderSource.fileURL(forSource: sourcePath) else { throw FolderSource.FolderError.unavailable }
                    let analysis = await Task.detached(priority: .userInitiated) {
                        LibraryViewModel.analyzeComic(at: inPlace, format: format)
                    }.value
                    guard !comic.isDeleted, comic.managedObjectContext != nil else {
                        finish(item, key: sourcePath, error: nil, completion: completion)
                        return
                    }
                    apply(analysis, to: comic)
                    try? context.save()
                    finish(item, key: sourcePath, error: nil, completion: completion)
                    return
                }
                let tempURL: URL
                if let smb = browser as? SMBClient, let connection = SMBConnectionInfo(account: account) {
                    tempURL = try await smb.download(entry, connection: connection, onProgress: { item.updateProgress($0) })
                } else {
                    tempURL = try await browser.download(entry, account: account)
                }
                // Copy + archive analysis (cover thumbnail, page count, ComicInfo.xml) off the
                // main actor: on a large CBR this is seconds of I/O and decoding, and running it
                // in this `@MainActor` task froze the UI for the whole time. Only plain values
                // (URLs, format) cross over; the managed object is touched again below, on main.
                let destinationURL = LibraryStorage.remoteCacheFileURL(relativePath: relativePath, accountID: sourceAccountID)
                let analysis = try await Task.detached(priority: .userInitiated) { () throws -> LibraryViewModel.ComicAnalysis? in
                    defer { Self.removeDownloadTemporaryFile(tempURL) }
                    try? FileManager.default.removeItem(at: destinationURL)
                    try FileManager.default.copyItem(at: tempURL, to: destinationURL)
                    return LibraryViewModel.analyzeComic(at: destinationURL, format: format)
                }.value

                // The comic may have been deleted (or its context torn down) during the download.
                guard !comic.isDeleted, comic.managedObjectContext != nil else {
                    try? FileManager.default.removeItem(at: destinationURL)
                    finish(item, key: sourcePath, error: nil, completion: completion)
                    return
                }
                apply(analysis, to: comic)
                try? context.save()
                finish(item, key: sourcePath, error: nil, completion: completion)
            } catch {
                finish(item, key: sourcePath, error: error, completion: completion)
            }
        }
        return item
    }

    /// Turns an analyzed placeholder into a regular comic. The caller saves.
    static func apply(_ analysis: LibraryViewModel.ComicAnalysis?, to comic: ComicEntity) {
        let fallbackTitle = ComicFormat.baseTitle(comic.relativePath ?? comic.title ?? "")
        comic.title = LibraryViewModel.displayTitle(from: analysis?.metadata, fallbackTitle: fallbackTitle)
        comic.seriesName = analysis?.metadata?.series ?? comic.seriesName
        comic.pageCount = Int32(analysis?.pageCount ?? 0)
        CoverThumbnailCache.invalidate(for: comic)
        comic.coverImageDataInline = analysis?.coverData
        comic.isRemotePlaceholder = false
    }

    /// Removes the browser's temporary download: its whole `Chunky-Remote-*` folder when it
    /// made one in the temporary directory, otherwise just the file.
    private static func removeDownloadTemporaryFile(_ tempURL: URL) {
        let temporaryDirectory = tempURL.deletingLastPathComponent()
        if temporaryDirectory.deletingLastPathComponent().standardizedFileURL
            == FileManager.default.temporaryDirectory.standardizedFileURL,
           temporaryDirectory.lastPathComponent.hasPrefix("Chunky-Remote-") {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        } else {
            try? FileManager.default.removeItem(at: tempURL)
        }
    }

    /// The row must be removed from `DownloadManager` on every outcome, success or failure:
    /// leaving it would mean a stuck entry in Downloads and, worse, an already-cancelled item
    /// cached that would make the next attempt on the same comic fail immediately.
    private static func finish(_ item: DownloadItem, key: String, error: Error?, completion: ((Error?) -> Void)?) {
        DispatchQueue.main.async {
            DownloadManager.shared.remove(item)
            completion?(error)
            let pending = waiters.removeValue(forKey: key) ?? []
            for waiter in pending { waiter(error) }
        }
    }

    /// Test seam: how the network client for an account kind is built. Defaults to the real one.
    nonisolated(unsafe) static var makeBrowser: (RemoteAccountKind) -> RemoteBrowsing = {
        RemoteBrowsingFactory.makeBrowser(for: $0)
    }

    /// Test seam: whether a book can be read here.
    nonisolated(unsafe) static var textBookAccess: @MainActor () -> TextBookAccess = { TextBookAccess.current }

    /// Completions of callers that arrived while a remote download was already running, by
    /// source path. Only touched on the main queue.
    nonisolated(unsafe) private static var waiters: [String: [(Error?) -> Void]] = [:]
}

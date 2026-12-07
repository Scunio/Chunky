import Foundation
import CoreData

/// Walks every remote account with `autoScanEnabled` and registers a lightweight placeholder
/// `ComicEntity` for each comic found that isn't in the library yet — no download happens here.
/// The placeholder downloads on first open (see `ComicDownloadService`), the same way an iCloud
/// placeholder does today, just from a different source.
///
/// `@MainActor`: `context` is always the app's main-queue-confined view context (its one caller,
/// `ContentView`, passes `@Environment(\.managedObjectContext)`). Every `RemoteAccountEntity`/
/// `ComicEntity` property read in this file — directly or inside `RemoteBrowsing`'s
/// implementations, which read the account's host/credentials synchronously before their own
/// network `await` — must happen on that same queue. Isolating the whole enum to `MainActor`
/// guarantees that: an `await` inside a `MainActor`-isolated function always resumes back on
/// the main actor, so there's no window where a resumed continuation reads `account.*` from
/// whatever background thread Swift concurrency happened to schedule it on. The actual network
/// I/O still runs concurrently — the actor is only occupied while synchronous code is running,
/// not while suspended on `await`.
@MainActor
enum RemoteAccountScanner {
    /// Recursion is capped mainly as a safety net against a server that reports a folder as its
    /// own child (misconfigured share, symlink loop) — real comic libraries are rarely nested
    /// this deep.
    private static let maxDepth = 12

    static func scanAllEnabledAccounts(context: NSManagedObjectContext) async {
        let request = RemoteAccountEntity.fetchRequest()
        request.predicate = NSPredicate(format: "autoScanEnabled == YES")
        let accounts = (try? context.fetch(request)) ?? []

        for account in accounts {
            await scan(account: account, context: context)
        }
    }

    static func scan(account: RemoteAccountEntity, context: NSManagedObjectContext) async {
        guard let rootURL = account.serverURL, let accountID = account.id else { return }
        // Synced from another device without its password (see `needsPasswordOnThisDevice`):
        // the scan could only fail, and recording that failure would overwrite the mirrored
        // status of the device where the account does work. The Accounts list shows why.
        guard !account.needsPasswordOnThisDevice else { return }
        let browser = RemoteBrowsingFactory.makeBrowser(for: account.kind)

        let request = ComicEntity.fetchRequest()
        request.predicate = NSPredicate(format: "sourceAccountID == %@", accountID as CVarArg)
        let existingComics = (try? context.fetch(request)) ?? []
        // Every remote file this account already knows about — downloaded or still a
        // placeholder — so a rescan never re-registers (and, per the relativePath check below,
        // never collides with) one already in the library.
        let existingPaths = Set(existingComics.compactMap { $0.sourceRelativePath })

        // La scansione non fallisce mai verso l'esterno (gira ogni 3 minuti in
        // foreground): il primo errore incontrato resta visibile sull'account
        // (`lastScanError`) invece di perdersi in un `try?` silenzioso.
        let tally = WalkTally()
        let firstError = await walk(browser: browser, account: account, url: rootURL, existingPaths: existingPaths, depth: 0, tally: tally, context: context)

        // A linked folder's comics are read in place: one whose file is no longer in the folder
        // (deleted, moved, or the account now points to another folder) is a dead link. Only
        // after a complete walk — an unplugged drive or an unreadable subfolder says nothing
        // about what's gone, and those comics must come back when the drive does.
        if account.kind == .folder, firstError == nil, !tally.hitDepthLimit, !account.isDeleted {
            pruneVanishedComics(existingComics, seen: tally.seenPaths, context: context)
        }

        account.lastScanError = firstError?.chunkyFriendlyDescription
        account.lastScanDate = Date()
        try? context.save()
    }

    /// What a walk saw: every comic file's source path, and whether it stopped at `maxDepth`
    /// (then the files below weren't listed, so they can't be told apart from vanished ones).
    private final class WalkTally {
        var seenPaths = Set<String>()
        var hitDepthLimit = false
    }

    /// Removes the comics of `existing` whose source wasn't seen by a complete walk.
    @discardableResult
    static func pruneVanishedComics(_ existing: [ComicEntity], seen: Set<String>, context: NSManagedObjectContext) -> Int {
        var removed = 0
        for comic in existing where !comic.isDeleted {
            guard let source = comic.sourceRelativePath, FolderSource.isFolderSource(source), !seen.contains(source) else { continue }
            context.delete(comic)
            removed += 1
        }
        if removed > 0 {
            DiagnosticLog.log("Cartella collegata: rimossi \(removed) fumetti non più presenti nella cartella")
        }
        return removed
    }

    /// Il primo errore incontrato (root o sottocartelle), `nil` se tutto ok.
    private static func walk(
        browser: RemoteBrowsing,
        account: RemoteAccountEntity,
        url: URL,
        existingPaths: Set<String>,
        depth: Int,
        tally: WalkTally,
        context: NSManagedObjectContext
    ) async -> Error? {
        guard depth < maxDepth else {
            tally.hitDepthLimit = true
            return nil
        }
        let entries: [RemoteEntry]
        do {
            entries = try await browser.listEntries(at: url, account: account)
        } catch {
            return error
        }

        var firstError: Error?
        for entry in entries {
            if entry.isContainer {
                let nested = await walk(browser: browser, account: account, url: entry.url, existingPaths: existingPaths, depth: depth + 1, tally: tally, context: context)
                if firstError == nil { firstError = nested }
            } else {
                let sourcePath = entry.url.absoluteString
                tally.seenPaths.insert(sourcePath)
                guard !existingPaths.contains(sourcePath) else { continue }
                await registerPlaceholder(entry: entry, account: account, context: context)
            }
        }
        return firstError
    }

    /// Returns the comic already registered for this remote file, or creates (and saves) a
    /// placeholder for it. Shared by the scan and the tvOS browser so both converge on one record.
    static func findOrCreatePlaceholder(
        entry: RemoteEntry,
        account: RemoteAccountEntity,
        context: NSManagedObjectContext
    ) -> ComicEntity? {
        guard let format = ComicFormat(fileExtension: (entry.title as NSString).pathExtension) else { return nil }
        guard let accountID = account.id else { return nil }
        let sourcePath = entry.url.absoluteString

        // Another pass (or the same account scanned again concurrently) may have just registered
        // this same remote file — re-check right before the write to avoid a duplicate.
        let duplicateRequest = ComicEntity.fetchRequest()
        duplicateRequest.predicate = NSPredicate(format: "sourceAccountID == %@ AND sourceRelativePath == %@", accountID as CVarArg, sourcePath)
        duplicateRequest.fetchLimit = 1
        if let existing = (try? context.fetch(duplicateRequest))?.first { return existing }

        let fallbackTitle = ComicFormat.baseTitle(entry.title)
        let seriesName = account.smartFoldersEnabled ? LibraryViewModel.deriveSeriesName(fromFallbackTitle: fallbackTitle) : nil
        let relativePath = reserveUniqueRelativePath(suggestedName: entry.title, in: context)

        let placeholder = ComicEntity.create(
            title: fallbackTitle,
            seriesName: seriesName,
            relativePath: relativePath,
            format: format,
            // Same starting direction as a locally imported comic: a manga reader's NAS
            // library otherwise opened left-to-right no matter what Settings said.
            readingDirection: .userDefault(),
            isRemotePlaceholder: true,
            sourceAccountID: accountID,
            sourceRelativePath: sourcePath,
            in: context
        )
        try? context.save()
        return placeholder
    }

    private static func registerPlaceholder(
        entry: RemoteEntry,
        account: RemoteAccountEntity,
        context: NSManagedObjectContext
    ) async {
        guard let placeholder = findOrCreatePlaceholder(entry: entry, account: account, context: context),
              placeholder.isRemotePlaceholder else { return }

        // "Pre-cache": instead of waiting for the user to open it, download and analyze the file
        // right away so title/series (from ComicInfo.xml) and the cover show up in the library
        // immediately. There's no partial-read path for either format here, so this always pulls
        // the whole file — same cost as opening it manually, just paid upfront. `downloadIfNeeded`
        // already does exactly this (see `ComicDownloadService`) and, since the file lands at its
        // permanent `relativePath`, the comic simply stays imported afterwards rather than being
        // re-downloaded later.
        //
        // Awaited (not fire-and-forget): the scan already visits one file at a time, and letting
        // every new file spawn its own concurrent download would open one SMB/WebDAV connection
        // per file with no cap — some NAS servers throttle or refuse connections under that load.
        // Waiting here keeps precache downloads sequential, same as the scan itself.
        guard account.preCacheDetailsEnabled || account.preCacheCoversEnabled else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            ComicDownloadService.downloadIfNeeded(comic: placeholder, completion: { _ in
                continuation.resume()
            })
        }
    }

    /// `LibraryStorage.uniqueRelativePath` only checks the filesystem, which is correct for a
    /// normal import but not here: a placeholder has no file on disk yet, so two different remote
    /// comics that happen to share a filename (different folders, or different accounts) would
    /// both resolve to the identical relativePath, and the second one to download would silently
    /// overwrite the first. This also checks Core Data for the name actually being taken, and
    /// keeps incrementing until it finds one that's free on both.
    static func reserveUniqueRelativePath(suggestedName: String, in context: NSManagedObjectContext) -> String {
        let ext = (suggestedName as NSString).pathExtension
        let base = (suggestedName as NSString).deletingPathExtension
        var candidate = suggestedName
        var suffix = 1
        while isRelativePathTaken(candidate, in: context) {
            candidate = ext.isEmpty ? "\(base) \(suffix)" : "\(base) \(suffix).\(ext)"
            suffix += 1
        }
        return candidate
    }

    private static func isRelativePathTaken(_ relativePath: String, in context: NSManagedObjectContext) -> Bool {
        if FileManager.default.fileExists(atPath: LibraryStorage.fileURL(forRelativePath: relativePath).path) {
            return true
        }
        let request = ComicEntity.fetchRequest()
        request.predicate = NSPredicate(format: "relativePath == %@", relativePath)
        request.fetchLimit = 1
        return ((try? context.count(for: request)) ?? 0) > 0
    }
}

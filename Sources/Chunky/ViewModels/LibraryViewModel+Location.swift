import CoreData
import Foundation
import Combine

/// Moving existing comics between iCloud Drive and this device (Settings → Libreria).
///
/// - **To this device**: each iCloud comic is downloaded if needed, taken out of the iCloud
///   container (`setUbiquitous(false)`, which frees the user's iCloud space and removes the file
///   from their other devices) and its row recreated in the never-mirrored store as a device comic.
/// - **To iCloud Drive**: the reverse; the file reaches the other devices, whose rebuild registers
///   it, and the new mirrored row (same `id`) merges with theirs through deduplication.
///
/// One comic at a time on the library's serial queue, so no scan ever sees a half-moved comic.
/// The comic in flight is written to a small journal first: if the app dies between moving the file
/// and recreating the row, `finishInterruptedLocationMove` completes it at the next launch instead of
/// leaving a row without file (deleted later, progress lost) and a file without row.
extension LibraryViewModel {
    enum LocationMoveDirection: String {
        case toDevice
        case toICloud
    }

    /// What a move would involve, for the confirmation sheet.
    struct LocationMovePlan {
        let direction: LocationMoveDirection
        let comicCount: Int
        /// Size of all the files to move.
        let totalBytes: Int64
        /// Part of it still in iCloud only, to be downloaded first (to-device moves).
        let bytesToDownload: Int64
        /// Free space on this device's volume, nil if unknown.
        let availableBytes: Int64?

        /// Room for the downloads plus a margin, so the move can't fill the device.
        var hasEnoughSpace: Bool {
            guard let availableBytes else { return true }
            return availableBytes >= bytesToDownload + Self.spaceMargin
        }

        static let spaceMargin: Int64 = 500 * 1024 * 1024
    }

    struct LocationMoveResult: Equatable {
        let direction: LocationMoveDirection
        var moved = 0
        var failed = 0
        var cancelled = false
        var stoppedForSpace = false
    }

    /// Moves files for real: in and out of the iCloud container. Injectable for tests, which have
    /// no container and stand in a plain folder (and `moveItem`).
    typealias LocationTransfer = (_ source: URL, _ destination: URL, _ toCloud: Bool) throws -> Void
    typealias LocationDownload = (_ url: URL, _ isCancelled: @escaping () -> Bool) throws -> Void

    static let defaultLocationTransfer: LocationTransfer = { source, destination, toCloud in
        try FileManager.default.setUbiquitous(toCloud, itemAt: source, destinationURL: destination)
    }

    static let defaultLocationDownload: LocationDownload = { url, isCancelled in
        try LibraryStorage.downloadIfNeeded(url, isCancelled: isCancelled, onProgress: { _ in })
    }

    private static let journalKey = "libraryLocationMoveJournal"

    // MARK: - Public entry points (main thread)

    /// Computes what moving the whole library in `direction` would take; `completion` on main.
    /// nil when it can't be done now (no iCloud Drive, or its state still settling).
    func planLocationMove(
        _ direction: LocationMoveDirection,
        context: NSManagedObjectContext,
        completion: @escaping (LocationMovePlan?) -> Void
    ) {
        let backgroundContext = sharedScanContext(for: context)
        workQueue.async { [weak self] in
            let plan = self?.makeLocationMovePlan(direction, in: backgroundContext, roots: .current)
            DispatchQueue.main.async { completion(plan) }
        }
    }

    /// Starts moving the whole library in `direction`. Progress goes to `locationMove`.
    func moveLibrary(_ direction: LocationMoveDirection, context: NSManagedObjectContext) {
        guard locationMove.begin(direction) else { return }
        let backgroundContext = sharedScanContext(for: context)
        let statusText = direction == .toDevice
            ? AppLocalization.localizedString("Sposto i fumetti su questo dispositivo…", comment: "Library move progress")
            : AppLocalization.localizedString("Sposto i fumetti su iCloud Drive…", comment: "Library move progress")
        let statusToken = beginStatus(statusText)
        workQueue.async { [weak self] in
            guard let self else { return }
            defer { self.endStatus(token: statusToken) }
            let result = self.performLocationMove(
                direction,
                in: backgroundContext,
                roots: .current,
                isCancelled: { [weak self] in self?.locationMove.isCancelRequested ?? true },
                onProgress: { [weak self] done, total in
                    guard let self else { return }
                    self.locationMove.report(completed: done, total: total)
                    if total > 1 {
                        let key = direction == .toDevice ? "Sposto sul dispositivo %@ di %@…" : "Sposto su iCloud Drive %@ di %@…"
                        self.updateStatus(self.localizedProgress(key, min(done + 1, total), total), token: statusToken)
                    }
                }
            )
            self.locationMove.finish(result)
            self.deduplicateComics(in: backgroundContext)
        }
    }

    func cancelLocationMove() {
        locationMove.requestCancel()
    }

    /// Completes the comic that was in flight when the app was killed mid-move (see the journal).
    /// Queued before the launch rebuild, which would otherwise judge the half-moved comic.
    func finishInterruptedLocationMove(context: NSManagedObjectContext) {
        guard UserDefaults.standard.dictionary(forKey: Self.journalKey) != nil else { return }
        let backgroundContext = sharedScanContext(for: context)
        workQueue.async { [weak self] in
            self?.performFinishInterruptedLocationMove(in: backgroundContext, roots: .current)
        }
    }

    // MARK: - Work (library queue)

    /// The comics a move in `direction` would take, as (objectID, relativePath).
    private func locationMoveCandidates(
        _ direction: LocationMoveDirection,
        in context: NSManagedObjectContext
    ) -> [(objectID: NSManagedObjectID, path: String)] {
        var result: [(NSManagedObjectID, String)] = []
        context.performAndWait {
            let request = ComicEntity.fetchRequest()
            request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "sourceAccountID == nil AND isRemotePlaceholder == NO"),
                ComicEntity.kindPredicate(storedOnDevice: direction == .toICloud)
            ])
            request.sortDescriptors = [NSSortDescriptor(keyPath: \ComicEntity.title, ascending: true)]
            let comics = (try? context.fetch(request)) ?? []
            // One file, one move: duplicates of the same file ride along with their survivor.
            var seen: Set<String> = []
            for comic in comics.sorted(by: ComicEntity.precedesAsSurvivor) {
                guard let path = comic.relativePath, !path.isEmpty, seen.insert(path).inserted else { continue }
                result.append((comic.objectID, path))
            }
        }
        return result
    }

    /// A move needs the iCloud container as the shared root, and a settled one.
    private static func canMove(_ roots: LibraryRoots) -> Bool {
        roots.sharedIsCloud && roots.sharedIsConsistent
    }

    func makeLocationMovePlan(
        _ direction: LocationMoveDirection,
        in context: NSManagedObjectContext,
        roots: LibraryRoots
    ) -> LocationMovePlan? {
        guard Self.canMove(roots) else { return nil }
        let candidates = locationMoveCandidates(direction, in: context)
        let sourceRoot = direction == .toDevice ? roots.shared : roots.device
        var total: Int64 = 0
        var toDownload: Int64 = 0
        for candidate in candidates {
            let url = sourceRoot.appendingPathComponent(candidate.path)
            let size = Self.fileSize(of: url)
            total += size
            if direction == .toDevice, LibraryStorage.isPendingDownload(url) {
                toDownload += size
            }
        }
        return LocationMovePlan(
            direction: direction,
            comicCount: candidates.count,
            totalBytes: total,
            bytesToDownload: toDownload,
            availableBytes: Self.availableCapacity(at: roots.device)
        )
    }

    func performLocationMove(
        _ direction: LocationMoveDirection,
        in context: NSManagedObjectContext,
        roots: LibraryRoots,
        transfer: LocationTransfer = LibraryViewModel.defaultLocationTransfer,
        download: LocationDownload = LibraryViewModel.defaultLocationDownload,
        journal: UserDefaults = .standard,
        isCancelled: @escaping () -> Bool = { false },
        onProgress: (_ completed: Int, _ total: Int) -> Void = { _, _ in }
    ) -> LocationMoveResult {
        var result = LocationMoveResult(direction: direction)
        guard Self.canMove(roots) else {
            DiagnosticLog.log("Sposta libreria: iCloud Drive non disponibile, niente da fare")
            return result
        }
        let toDevice = direction == .toDevice
        let sourceRoot = toDevice ? roots.shared : roots.device
        let destinationRoot = toDevice ? roots.device : roots.shared
        let candidates = locationMoveCandidates(direction, in: context)
        let startedAt = Date()
        onProgress(0, candidates.count)

        for (index, candidate) in candidates.enumerated() {
            if isCancelled() {
                result.cancelled = true
                break
            }
            let source = sourceRoot.appendingPathComponent(candidate.path)
            guard LibraryStorage.isPresent(source) else {
                // No file to move: the rebuild deals with rows without file, not the move.
                onProgress(index + 1, candidates.count)
                continue
            }
            do {
                if toDevice {
                    try download(source, isCancelled)
                }
                let destination = LibraryStorage.availableDestination(forFileNamed: candidate.path, in: destinationRoot)
                journal.set([
                    "comic": candidate.objectID.uriRepresentation().absoluteString,
                    "path": destination.lastPathComponent,
                    "toDevice": toDevice
                ], forKey: Self.journalKey)
                do {
                    try transfer(source, destination, !toDevice)
                } catch {
                    journal.removeObject(forKey: Self.journalKey)
                    throw error
                }
                context.performAndWait {
                    Self.finishMove(
                        of: candidate.objectID, oldPath: candidate.path, newPath: destination.lastPathComponent,
                        toDevice: toDevice, protection: protection, in: context
                    )
                }
                journal.removeObject(forKey: Self.journalKey)
                result.moved += 1
            } catch ComicReadError.downloadCancelled {
                result.cancelled = true
                break
            } catch {
                result.failed += 1
                DiagnosticLog.log("Sposta libreria: \"\(candidate.path)\" non spostato: \(error.localizedDescription)")
                if Self.isOutOfSpace(error) {
                    result.stoppedForSpace = true
                    break
                }
            }
            onProgress(index + 1, candidates.count)
        }

        let elapsed = Self.formatted(duration: Date().timeIntervalSince(startedAt))
        let target = toDevice ? "su questo dispositivo" : "su iCloud Drive"
        var line = "Sposta libreria \(target): \(result.moved) spostati, \(result.failed) non riusciti in \(elapsed)"
        if result.cancelled { line += ", annullato" }
        if result.stoppedForSpace { line += ", interrotto per spazio esaurito" }
        DiagnosticLog.log(line)
        return result
    }

    /// The file is already at `newPath` in its new folder: the rows follow. The survivor of the
    /// rows sharing the old file is recreated as the other kind; its duplicates are absorbed into it.
    /// To be called inside the context's queue.
    private static func finishMove(
        of objectID: NSManagedObjectID,
        oldPath: String,
        newPath: String,
        toDevice: Bool,
        protection: ProtectedComics,
        in context: NSManagedObjectContext
    ) {
        guard let original = try? context.existingObject(with: objectID) as? ComicEntity, !original.isDeleted else { return }
        let twinsRequest = ComicEntity.fetchRequest()
        twinsRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "relativePath == %@ AND sourceAccountID == nil", oldPath),
            ComicEntity.kindPredicate(storedOnDevice: !toDevice)
        ])
        let twins = ((try? context.fetch(twinsRequest)) ?? []).filter { $0.objectID != objectID }
        let moved = ComicEntity.recreate(original, storedOnDevice: toDevice, relativePath: newPath, in: context)
        for twin in twins {
            moved.absorbLoser(twin, protection: protection)
            let identifier = twin.objectID.uriRepresentation().absoluteString
            context.delete(twin)
            ComicTextIndex.deleteIndex(forComicIdentifier: identifier)
        }
        try? context.save()
    }

    func performFinishInterruptedLocationMove(
        in context: NSManagedObjectContext,
        roots: LibraryRoots,
        journal: UserDefaults = .standard
    ) {
        guard let entry = journal.dictionary(forKey: Self.journalKey) else { return }
        defer { journal.removeObject(forKey: Self.journalKey) }
        guard let uriString = entry["comic"] as? String,
              let uri = URL(string: uriString),
              let newPath = entry["path"] as? String,
              let toDevice = entry["toDevice"] as? Bool
        else { return }
        let destinationRoot = toDevice ? roots.device : roots.shared
        guard LibraryStorage.isPresent(destinationRoot.appendingPathComponent(newPath)) else {
            // The file never left: nothing half-done.
            return
        }
        context.performAndWait {
            guard let objectID = context.persistentStoreCoordinator?.managedObjectID(forURIRepresentation: uri),
                  let original = try? context.existingObject(with: objectID) as? ComicEntity,
                  !original.isDeleted,
                  original.isStoredOnDevice != toDevice,
                  let oldPath = original.relativePath
            else { return }
            Self.finishMove(of: objectID, oldPath: oldPath, newPath: newPath, toDevice: toDevice, protection: protection, in: context)
            DiagnosticLog.log("Sposta libreria: completato \"\(newPath)\" rimasto a metà dall'ultima esecuzione")
        }
    }

    // MARK: - Helpers

    private static func fileSize(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileSizeKey, .fileSizeKey]
        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }
        return Int64(values.totalFileSize ?? values.fileSize ?? 0)
    }

    private static func availableCapacity(at url: URL) -> Int64? {
        #if os(macOS) || os(iOS)
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let capacity = values.volumeAvailableCapacityForImportantUsage {
            return capacity
        }
        #endif
        if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let capacity = values.volumeAvailableCapacity {
            return Int64(capacity)
        }
        return nil
    }

    private static func isOutOfSpace(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError { return true }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC) { return true }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error { return isOutOfSpace(underlying) }
        return false
    }
}

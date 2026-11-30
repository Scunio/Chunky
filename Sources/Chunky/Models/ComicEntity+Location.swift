import CoreData
import Foundation

extension ComicEntity {
    /// A copy of `original` as a comic of the other kind — kept on this device (`storedOnDevice`,
    /// "Local" store) or in the shared iCloud library (mirrored store) — at `relativePath` in that
    /// kind's folder. A saved object can't change persistent store, so moving a comic between the
    /// two means a new row with the same data and deleting the old one.
    ///
    /// Everything the user sees or built up is carried over: title, series, progress (with its
    /// clock, `dateLastOpened`, so progress sync's last-writer-wins doesn't treat it as new),
    /// favorite, direction, cover, `dateAdded` and `id` (the deterministic survivor order of
    /// deduplication depends on those two). The text-recognition index follows the row too.
    ///
    /// Deleting a mirrored original deletes it on every device: callers only do this when the file
    /// left (or never reached) the iCloud container. The caller saves.
    @discardableResult
    static func recreate(
        _ original: ComicEntity,
        storedOnDevice: Bool,
        relativePath: String,
        in context: NSManagedObjectContext
    ) -> ComicEntity {
        let comic = create(
            title: original.title ?? "",
            seriesName: original.seriesName,
            relativePath: relativePath,
            format: original.format,
            readingDirection: original.readingDirection,
            storedOnDevice: storedOnDevice,
            in: context
        )
        // Same `id`: the per-device protection (`ProtectedComics`) is keyed by it and follows
        // the comic across the move without being told.
        comic.id = original.id ?? comic.id
        comic.dateAdded = original.dateAdded ?? comic.dateAdded
        comic.pageCount = original.pageCount
        comic.lastReadPage = original.lastReadPage
        comic.dateLastOpened = original.dateLastOpened
        comic.isFavorite = original.isFavorite
        comic.coverImageDataInline = original.safeCoverImageData

        let oldIdentifier = original.objectID.isTemporaryID ? nil : original.objectID.uriRepresentation().absoluteString
        try? context.obtainPermanentIDs(for: [comic])
        if let oldIdentifier {
            ComicTextIndex.moveIndex(
                fromComicIdentifier: oldIdentifier,
                toComicIdentifier: comic.objectID.uriRepresentation().absoluteString
            )
        }
        context.delete(original)
        return comic
    }

    /// Comics of the shared library whose file is actually in this device's folder, on a device
    /// where the shared library is *not* in iCloud Drive (tvOS, iCloud Drive off): imported here
    /// before `storedOnDevice` existed, they were saved in the mirrored store, so their records
    /// reached other devices that can never get the file. Those devices' rebuild deleted them after
    /// the grace period, the deletion came back here, and the next rebuild registered the file
    /// again from scratch — progress reset, forever. Recreated as device comics, they stop syncing.
    ///
    /// Run **once** (see `performRebuildLibrary`): from then on comics imported here are device
    /// comics from the start, so any mirrored row whose name matches a file here belongs to
    /// another device and must be left alone — deleting it would delete it everywhere.
    /// For the same reason, even in this single pass, names already owned by a device comic or by a
    /// remote-account row (tvOS keeps remote downloads in this very folder) are skipped, never
    /// merged: they are different files that happen to share a name.
    ///
    /// The caller must make sure the shared root really isn't iCloud (a consistent root), and
    /// saves. Returns how many were converted.
    @discardableResult
    static func convertLegacySharedComicsToDevice(
        in context: NSManagedObjectContext,
        deviceRoot: URL,
        protection: ProtectedComics = .shared,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> Int {
        let request = ComicEntity.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "sourceAccountID == nil AND isRemotePlaceholder == NO"),
            notStoredOnDevicePredicate
        ])
        guard let shared = try? context.fetch(request), !shared.isEmpty else { return 0 }

        let ownedRequest = ComicEntity.fetchRequest()
        ownedRequest.predicate = NSCompoundPredicate(orPredicateWithSubpredicates: [
            storedOnDevicePredicate,
            NSPredicate(format: "sourceAccountID != nil")
        ])
        var ownedPaths = Set(((try? context.fetch(ownedRequest)) ?? []).compactMap(\.relativePath))

        var converted = 0
        // Survivor first: of duplicate rows for the same file, the one dedup would keep becomes
        // the device comic; the others are absorbed into it (same file, this device's own).
        var convertedByPath: [String: ComicEntity] = [:]
        for original in shared.sorted(by: precedesAsSurvivor) {
            guard let path = original.relativePath, !path.isEmpty else { continue }
            if let device = convertedByPath[path] {
                device.absorbLoser(original, protection: protection)
                let identifier = original.objectID.uriRepresentation().absoluteString
                context.delete(original)
                ComicTextIndex.deleteIndex(forComicIdentifier: identifier)
                continue
            }
            guard !ownedPaths.contains(path), fileExists(deviceRoot.appendingPathComponent(path)) else { continue }
            convertedByPath[path] = recreate(original, storedOnDevice: true, relativePath: path, in: context)
            ownedPaths.insert(path)
            converted += 1
        }
        if converted > 0 {
            DiagnosticLog.log("Libreria senza iCloud Drive: \(converted) fumetti di questo dispositivo spostati fuori dalla sincronizzazione CloudKit")
        }
        return converted
    }
}

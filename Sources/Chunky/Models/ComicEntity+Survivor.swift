import CoreData

extension ComicEntity {
    /// The row that took the place of a deleted one a reader had open: moved between iCloud Drive
    /// and the device (same `id`), or removed by deduplication (same path).
    static func replacement(of deleted: ComicEntity, id: UUID?, libraryPath: String?, storedOnDevice: Bool,
                            in context: NSManagedObjectContext) -> ComicEntity? {
        if let id {
            let request = ComicEntity.fetchRequest()
            request.predicate = NSPredicate(format: "id == %@ AND sourceAccountID == nil", id as CVarArg)
            let moved = ((try? context.fetch(request)) ?? []).first { $0.objectID != deleted.objectID && !$0.isDeleted }
            if let moved { return moved }
        }
        guard let libraryPath else { return nil }
        let request = ComicEntity.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "relativePath == %@ AND sourceAccountID == nil", libraryPath),
            ComicEntity.kindPredicate(storedOnDevice: storedOnDevice)
        ])
        return survivor(of: ((try? context.fetch(request)) ?? []).filter { $0.objectID != deleted.objectID })
    }
}

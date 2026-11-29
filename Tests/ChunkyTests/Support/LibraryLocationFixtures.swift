import CoreData
import Foundation
import Testing

/// Shared by the two "Libreria su iCloud Drive o sul dispositivo" suites.
enum LibraryLocationFixtures {
    /// Two empty temporary folders, one standing in for the iCloud container.
    static func makeRoots(sharedIsCloud: Bool, importsToDevice: Bool) -> LibraryRoots {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("LibraryLocation-\(UUID().uuidString)")
        let shared = base.appendingPathComponent("Cloud", isDirectory: true)
        let device = base.appendingPathComponent("Device", isDirectory: true)
        try? FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: device, withIntermediateDirectories: true)
        return LibraryRoots(
            shared: shared, sharedIsCloud: sharedIsCloud, sharedIsConsistent: true,
            device: device, importsToDevice: importsToDevice
        )
    }

    /// Roots of a device without iCloud Drive: the shared root falls back to the device folder.
    static func noICloudRoots() -> LibraryRoots {
        let roots = Self.makeRoots(sharedIsCloud: false, importsToDevice: true)
        return LibraryRoots(
            shared: roots.device, sharedIsCloud: false, sharedIsConsistent: true,
            device: roots.device, importsToDevice: true
        )
    }

    static func freshDefaults() -> UserDefaults {
        let suite = "LibraryLocationTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return .standard }
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @discardableResult
    static func makeComic(
        _ title: String,
        storedOnDevice: Bool = false,
        addedDaysAgo: Double = 3,
        in context: NSManagedObjectContext
    ) throws -> ComicEntity {
        let comic = ComicEntity.create(
            title: title,
            relativePath: "\(title).cbz",
            format: .cbz,
            storedOnDevice: storedOnDevice,
            in: context
        )
        comic.dateAdded = Date().addingTimeInterval(-addedDaysAgo * 24 * 60 * 60)
        try context.save()
        return comic
    }

    static func writeFile(named name: String, in folder: URL, bytes: Int = 16) throws {
        try Data(repeating: 7, count: bytes).write(to: folder.appendingPathComponent(name))
    }

    static func comics(in context: NSManagedObjectContext) throws -> [ComicEntity] {
        try context.fetch(ComicEntity.fetchRequest()).sorted { ($0.title ?? "") < ($1.title ?? "") }
    }

    static func isInLocalStore(_ comic: ComicEntity) -> Bool {
        comic.objectID.persistentStore?.configurationName == PersistenceController.localOnlyConfigurationName
    }

    /// Plain `moveItem` in place of `setUbiquitous`: the fake container is an ordinary folder.
    static let plainMove: LibraryViewModel.LocationTransfer = { source, destination, _ in
        try FileManager.default.moveItem(at: source, to: destination)
    }
    static let noDownload: LibraryViewModel.LocationDownload = { _, _ in }
}

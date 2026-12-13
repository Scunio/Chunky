import CoreData
import Testing
@testable import Chunky

/// "Chapter 5" comes right after "Chapter 4", not "Chapter 40": the reader's "next comic" is the
/// one that follows in these lists.
@MainActor
@Suite("Libreria: ordine dei capitoli")
struct LibraryNaturalOrderTests {
    private let shuffled = ["Saga Chapter 40", "Saga Chapter 5", "Saga Chapter 10", "Saga Chapter 4", "Saga Chapter 1"]
    private let expected = ["Saga Chapter 1", "Saga Chapter 4", "Saga Chapter 5", "Saga Chapter 10", "Saga Chapter 40"]

    /// SQLite, like the app's store, which only takes a fixed set of sort selectors: this checks
    /// that the natural-order one works at fetch time.
    private func withSQLiteContext(_ body: (NSManagedObjectContext) throws -> Void) throws {
        let model = try #require(TestStore.makeContext().persistentStoreCoordinator?.managedObjectModel)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("chunky-order-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: directory.appendingPathComponent("order.sqlite")
        )
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator
        try body(context)
        context.reset()
        try coordinator.remove(store)
    }

    @Test("La libreria elenca i capitoli in ordine numerico")
    func libraryFetchIsInNaturalOrder() throws {
        try withSQLiteContext { context in
            // From an account, so they stay listed where there's no iCloud Drive (see
            // `LibraryVisibility`): the files don't exist here.
            let account = UUID()
            for title in shuffled {
                ComicEntity.create(
                    title: title, relativePath: "\(title).cbz", format: .cbz, sourceAccountID: account, in: context
                )
            }
            try context.save()

            let request = PersistenceController.libraryFetchRequest()
            let comics = try #require(context.fetch(request) as? [ComicEntity])
            #expect(comics.compactMap(\.title) == expected)

            let results = SafeComicResults()
            results.start(in: context)
            #expect(results.comics.compactMap(\.title) == expected)
            results.stop()
        }
    }

    @Test("Nelle serie i capitoli sono in ordine numerico")
    func seriesSectionsAreInNaturalOrder() throws {
        let context = try TestStore.makeMainQueueContext()
        let comics = shuffled.map {
            ComicEntity.create(title: $0, relativePath: "\($0).cbz", format: .cbz, in: context)
        }
        let titles = LibraryGrouping.sections(for: comics).flatMap(\.comics).compactMap(\.title)
        #expect(titles == expected)
    }

    @Test("Capitoli con lo stesso nome in serie diverse: dopo il 4 viene il 5 della stessa serie")
    func groupedReadingOrderStaysInTheSeries() throws {
        let context = try TestStore.makeMainQueueContext()
        // In flat title order, as the library hands them over: A4, B4, A5, B5.
        let comics = [("Alfa", 4), ("Beta", 4), ("Alfa", 5), ("Beta", 5)].map { series, number in
            let comic = ComicEntity.create(
                title: "Chapter \(number)", relativePath: "\(series)-\(number).cbz", format: .cbz, in: context
            )
            comic.seriesName = series
            return comic
        }
        let order = LibraryGrouping.readingOrder(of: comics, groupedBySeries: true)
            .map { "\($0.seriesName ?? "") \($0.title ?? "")" }
        #expect(order == ["Alfa Chapter 4", "Alfa Chapter 5", "Beta Chapter 4", "Beta Chapter 5"])
        #expect(LibraryGrouping.readingOrder(of: comics, groupedBySeries: false) == comics)
    }
}

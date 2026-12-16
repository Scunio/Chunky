import Combine
import CoreData
import Testing
@testable import Chunky

/// Reading changes `lastReadPage` and `dateLastOpened` on every page turn: refetching and
/// republishing the whole library each time keeps the main thread (and the store) busy for
/// nothing, since neither the rows nor their title order can have changed.
@MainActor
@Suite("Libreria: nessuna rilettura per il solo progresso")
struct LibraryRefetchTests {
    @Test("Girare pagine non fa rileggere la libreria a ogni pagina")
    func progressOnlyChangesDoNotRepublishTheLibrary() async throws {
        let context = try TestStore.makeMainQueueContext()
        let account = UUID()
        let comics = (1...20).map {
            ComicEntity.create(
                title: "Comic \($0)", relativePath: "c\($0).cbz", format: .cbz, sourceAccountID: account, in: context
            )
        }
        try context.save()

        let results = SafeComicResults()
        results.start(in: context)
        var publications = 0
        let subscription = results.objectWillChange.sink { publications += 1 }
        defer { subscription.cancel(); results.stop() }

        let reading = try #require(comics.first)
        for page in 1...10 {
            reading.lastReadPage = Int32(page)
            reading.dateLastOpened = Date()
            try context.save()
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        try await Task.sleep(nanoseconds: 300_000_000)

        #expect(publications <= 1, "la libreria è stata riletta \(publications) volte per 10 pagine girate")
    }
}

@MainActor
@Suite("Libreria: la lettura non scrive su disco")
struct LibraryFetchBatchingTests {
    @Test("Le richieste che ordinano la libreria caricano le righe a blocchi")
    func libraryRequestsAreBatched() {
        // Without a batch size SQLite spills whole rows (covers included) to a temporary file on
        // every fetch: ~15 MB per fetch with 300 comics.
        #expect(PersistenceController.libraryFetchRequest().fetchBatchSize > 0)
    }
}

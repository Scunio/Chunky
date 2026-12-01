import CoreData
import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// Spotlight mostra i titoli fuori dall'app: mai i fumetti protetti, niente del tutto con il
/// blocco dell'app attivo, e reindicizzare solo quando cambia qualcosa di visibile.
struct SpotlightIndexerTests {
    @Test func protectedComicsAreLeftOut() throws {
        let context = try TestStore.makeContext()
        let open = ComicEntity.create(title: "Dylan Dog 1", seriesName: "Dylan Dog", relativePath: "a.cbz", format: .cbz, in: context)
        let secret = ComicEntity.create(title: "Diario", relativePath: "b.cbz", format: .cbz, in: context)
        let entries = SpotlightIndexer.entries(for: [open, secret], appLockEnabled: false) { $0 === secret }
        #expect(entries.map(\.title) == ["Dylan Dog 1"])
        #expect(entries.first?.series == "Dylan Dog")
    }

    @Test func nothingIsIndexedWithTheAppLockOn() throws {
        let context = try TestStore.makeContext()
        let comic = ComicEntity.create(title: "Topolino", relativePath: "a.cbz", format: .cbz, in: context)
        #expect(SpotlightIndexer.entries(for: [comic], appLockEnabled: true) { _ in false }.isEmpty)
    }

    @Test func signatureIgnoresOrderButNotTitles() {
        let a = SpotlightIndexer.Entry(id: "1", title: "A", series: nil, pageCount: 10)
        let b = SpotlightIndexer.Entry(id: "2", title: "B", series: "S", pageCount: 20)
        #expect(SpotlightIndexer.signature(of: [a, b]) == SpotlightIndexer.signature(of: [b, a]))
        let renamed = SpotlightIndexer.Entry(id: "1", title: "A2", series: nil, pageCount: 10)
        #expect(SpotlightIndexer.signature(of: [a, b]) != SpotlightIndexer.signature(of: [renamed, b]))
    }
}

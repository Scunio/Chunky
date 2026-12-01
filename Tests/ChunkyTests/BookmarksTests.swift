import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// Segnalibri: aggiunta/rimozione, ordine, unione tra dispositivi, salvataggio.
struct BookmarksTests {
    @Test func toggleAddsThenRemoves() {
        var set = BookmarkSet()
        let addedFive = set.toggle(5, in: "a")
        let addedTwo = set.toggle(2, in: "a")
        #expect(addedFive && addedTwo)
        #expect(set.pages(for: "a") == [2, 5])
        let removed = set.toggle(5, in: "a")
        #expect(!removed)
        #expect(set.pages(for: "a") == [2])
        set.toggle(2, in: "a")
        #expect(set.propertyList["a"] == nil)
    }

    @Test func mergeKeepsBookmarksFromBothDevices() {
        let mine = BookmarkSet(pages: ["a": [1, 3], "b": [7]])
        let theirs = BookmarkSet(pages: ["a": [3, 9], "c": [0]])
        let merged = mine.merged(with: theirs)
        #expect(merged.pages(for: "a") == [1, 3, 9])
        #expect(merged.pages(for: "b") == [7])
        #expect(merged.pages(for: "c") == [0])
    }

    @Test func malformedStoredValueIsIgnored() {
        #expect(BookmarkSet(propertyList: "garbage").propertyList.isEmpty)
        #expect(BookmarkSet(propertyList: ["a": [4, 4, 1]]).pages(for: "a") == [1, 4])
    }

    @MainActor @Test func storeSavesAndReloads() throws {
        let suite = "chunky-bookmarks-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let comic = UUID()
        let store = Bookmarks(defaults: defaults, cloud: nil)
        store.toggle(12, in: comic)
        #expect(store.contains(12, in: comic))
        let reloaded = Bookmarks(defaults: defaults, cloud: nil)
        #expect(reloaded.pages(for: comic) == [12])
        #expect(reloaded.pages(for: nil).isEmpty)
    }
}

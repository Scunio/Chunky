import Foundation
import Testing
@testable import Chunky

@MainActor
struct ComicReaderOverridesTests {
    private func makeDefaults() -> UserDefaults {
        let name = "ComicReaderOverridesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func emptyOverrideFallsBackAndIsNotStored() {
        var set = ComicReaderOverrideSet()
        set.update("a") { $0.vertical = true }
        set.update("a") { $0.vertical = nil }
        #expect(set.items.isEmpty)
        #expect(set.override(for: "a").isEmpty)
    }

    @Test func propertyListRoundTrip() {
        var set = ComicReaderOverrideSet()
        set.update("a") { $0.layout = "double"; $0.coverAlone = false }
        set.update("b") { $0.vertical = true }
        let restored = ComicReaderOverrideSet(propertyList: set.propertyList)
        #expect(restored == set)
        #expect(restored.override(for: "a").layout == "double")
        #expect(restored.override(for: "a").vertical == nil)
        #expect(restored.override(for: "b").vertical == true)
    }

    @Test func storePersistsPerComicAndResets() {
        let defaults = makeDefaults()
        let id = UUID()
        let other = UUID()
        let store = ComicReaderOverrides(defaults: defaults, cloud: nil)
        store.update(id) { $0.vertical = true }
        #expect(store.override(for: id).vertical == true)
        #expect(store.override(for: other).isEmpty)

        let reloaded = ComicReaderOverrides(defaults: defaults, cloud: nil)
        #expect(reloaded.override(for: id).vertical == true)

        reloaded.reset(id)
        #expect(reloaded.override(for: id).isEmpty)
        #expect(ComicReaderOverrides(defaults: defaults, cloud: nil).override(for: id).isEmpty)
    }

    @Test func nilComicIDIsIgnored() {
        let store = ComicReaderOverrides(defaults: makeDefaults(), cloud: nil)
        store.update(nil) { $0.vertical = true }
        #expect(store.set.items.isEmpty)
    }
}

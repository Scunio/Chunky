import Combine
import Foundation

/// Bookmarked pages, per comic: `comic id → sorted page indexes`.
///
/// Kept in iCloud's key-value store (the same one already used for small settings), not in
/// Core Data: they sync between the user's devices without a CloudKit schema change, and the
/// whole set is tiny (a few numbers per comic, far below the store's 1 MB).
struct BookmarkSet: Equatable {
    private(set) var pages: [String: [Int]] = [:]

    init(pages: [String: [Int]] = [:]) {
        self.pages = pages.filter { !$0.value.isEmpty }.mapValues { Array(Set($0)).sorted() }
    }

    func pages(for comicID: String) -> [Int] { pages[comicID] ?? [] }

    func contains(_ page: Int, in comicID: String) -> Bool { pages(for: comicID).contains(page) }

    /// Adds the bookmark if missing, removes it otherwise. Returns true if it's now there.
    @discardableResult
    mutating func toggle(_ page: Int, in comicID: String) -> Bool {
        var list = pages(for: comicID)
        let added: Bool
        if let index = list.firstIndex(of: page) {
            list.remove(at: index)
            added = false
        } else {
            list.append(page)
            list.sort()
            added = true
        }
        pages[comicID] = list.isEmpty ? nil : list
        return added
    }

    /// Two devices edited at the same time: keep every bookmark either of them has. A bookmark
    /// removed on one device while the other was offline can come back — the lesser evil
    /// compared to losing one that was just added.
    func merged(with other: BookmarkSet) -> BookmarkSet {
        var result = pages
        for (comicID, list) in other.pages {
            result[comicID] = Array(Set(result[comicID] ?? []).union(list)).sorted()
        }
        return BookmarkSet(pages: result)
    }

    /// Stored form: `[String: [Int]]` as a property list.
    var propertyList: [String: [Int]] { pages }

    init(propertyList: Any?) {
        self.init(pages: propertyList as? [String: [Int]] ?? [:])
    }
}

/// The reader's bookmarks, saved locally and mirrored to iCloud's key-value store.
@MainActor
final class Bookmarks: ObservableObject {
    static let shared = Bookmarks()

    static let storeKey = "bookmarks.v1"

    @Published private(set) var set: BookmarkSet

    private let defaults: UserDefaults
    private let cloud: NSUbiquitousKeyValueStore?
    private var observer: NSObjectProtocol?

    init(defaults: UserDefaults = .standard, cloud: NSUbiquitousKeyValueStore? = Bookmarks.defaultCloudStore) {
        self.defaults = defaults
        self.cloud = cloud
        let local = BookmarkSet(propertyList: defaults.object(forKey: Self.storeKey))
        let remote = BookmarkSet(propertyList: cloud?.object(forKey: Self.storeKey))
        set = local.merged(with: remote)
        if let cloud {
            observer = NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: cloud,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.cloudChanged() }
            }
            cloud.synchronize()
        }
    }

    /// No iCloud store under UI tests: they must neither read nor leave bookmarks behind.
    nonisolated static var defaultCloudStore: NSUbiquitousKeyValueStore? {
        CommandLine.arguments.contains("--uitesting") ? nil : .default
    }

    func pages(for comicID: UUID?) -> [Int] {
        guard let comicID else { return [] }
        return set.pages(for: comicID.uuidString)
    }

    func contains(_ page: Int, in comicID: UUID?) -> Bool {
        guard let comicID else { return false }
        return set.contains(page, in: comicID.uuidString)
    }

    @discardableResult
    func toggle(_ page: Int, in comicID: UUID?) -> Bool {
        guard let comicID else { return false }
        var updated = set
        let added = updated.toggle(page, in: comicID.uuidString)
        set = updated
        save()
        return added
    }

    private func cloudChanged() {
        guard let cloud else { return }
        // The other device's copy replaces ours: a removal there must stick here too.
        set = BookmarkSet(propertyList: cloud.object(forKey: Self.storeKey))
        defaults.set(set.propertyList, forKey: Self.storeKey)
    }

    private func save() {
        defaults.set(set.propertyList, forKey: Self.storeKey)
        cloud?.set(set.propertyList, forKey: Self.storeKey)
    }
}

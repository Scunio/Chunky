import Combine
import Foundation

/// Reader choices made for one comic: page layout, vertical scrolling, cover alone. Settings ›
/// Lettura holds the defaults; changing them from the reader changes only the open comic
/// (a webtoon in vertical, a manga in double page, everything else as usual).
struct ComicReaderOverride: Equatable, Codable {
    var layout: String?
    var vertical: Bool?
    var coverAlone: Bool?

    var isEmpty: Bool { layout == nil && vertical == nil && coverAlone == nil }
}

/// `comic id → override`. Like `BookmarkSet`, kept in iCloud's key-value store rather than in
/// Core Data, so it syncs without a CloudKit schema change and stays tiny.
struct ComicReaderOverrideSet: Equatable {
    private(set) var items: [String: ComicReaderOverride] = [:]

    init(items: [String: ComicReaderOverride] = [:]) {
        self.items = items.filter { !$0.value.isEmpty }
    }

    func override(for comicID: String) -> ComicReaderOverride { items[comicID] ?? ComicReaderOverride() }

    mutating func update(_ comicID: String, _ change: (inout ComicReaderOverride) -> Void) {
        var value = override(for: comicID)
        change(&value)
        items[comicID] = value.isEmpty ? nil : value
    }

    /// Stored form: `[String: [String: Any]]` as a property list.
    var propertyList: [String: [String: Any]] {
        items.mapValues { value in
            var dict: [String: Any] = [:]
            if let layout = value.layout { dict["layout"] = layout }
            if let vertical = value.vertical { dict["vertical"] = vertical }
            if let coverAlone = value.coverAlone { dict["coverAlone"] = coverAlone }
            return dict
        }
    }

    init(propertyList: Any?) {
        let raw = propertyList as? [String: [String: Any]] ?? [:]
        self.init(items: raw.mapValues { dict in
            ComicReaderOverride(
                layout: dict["layout"] as? String,
                vertical: dict["vertical"] as? Bool,
                coverAlone: dict["coverAlone"] as? Bool
            )
        })
    }
}

/// The per-comic reader choices, saved locally and mirrored to iCloud's key-value store.
@MainActor
final class ComicReaderOverrides: ObservableObject {
    static let shared = ComicReaderOverrides()

    static let storeKey = "readerOverrides.v1"

    @Published private(set) var set: ComicReaderOverrideSet

    private let defaults: UserDefaults
    private let cloud: NSUbiquitousKeyValueStore?
    private var observer: NSObjectProtocol?

    init(defaults: UserDefaults = .standard, cloud: NSUbiquitousKeyValueStore? = Bookmarks.defaultCloudStore) {
        self.defaults = defaults
        self.cloud = cloud
        let local = ComicReaderOverrideSet(propertyList: defaults.object(forKey: Self.storeKey))
        let remote = ComicReaderOverrideSet(propertyList: cloud?.object(forKey: Self.storeKey))
        // The newest change can't be told apart here: iCloud's copy wins when it has any.
        set = remote.items.isEmpty ? local : remote
        if let cloud {
            observer = NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: cloud,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.cloudChanged() }
            }
        }
    }

    func override(for comicID: UUID?) -> ComicReaderOverride {
        guard let comicID else { return ComicReaderOverride() }
        return set.override(for: comicID.uuidString)
    }

    func update(_ comicID: UUID?, _ change: (inout ComicReaderOverride) -> Void) {
        guard let comicID else { return }
        var updated = set
        updated.update(comicID.uuidString, change)
        guard updated != set else { return }
        set = updated
        save()
    }

    /// Back to the defaults in Settings.
    func reset(_ comicID: UUID?) {
        update(comicID) { $0 = ComicReaderOverride() }
    }

    private func cloudChanged() {
        guard let cloud else { return }
        set = ComicReaderOverrideSet(propertyList: cloud.object(forKey: Self.storeKey))
        defaults.set(set.propertyList, forKey: Self.storeKey)
    }

    private func save() {
        defaults.set(set.propertyList, forKey: Self.storeKey)
        cloud?.set(set.propertyList, forKey: Self.storeKey)
    }
}

/// Reader layout settings shared by the reader and Settings.
enum ReaderLayoutKeys {
    /// Side margins where the screen has a camera (iPhone Duo's outer screen, landscape).
    static let keepsPagesClearOfCamera = "keepsPagesClearOfCamera"
}

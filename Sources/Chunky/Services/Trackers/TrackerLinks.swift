import Combine
import Foundation

/// The entry of an online list a series was matched to, by the user's own choice.
struct TrackerLink: Equatable {
    let mediaID: Int
    let title: String
    var unit: TrackerUnit

    var propertyList: [String: Any] { ["id": mediaID, "title": title, "unit": unit.rawValue] }

    init(mediaID: Int, title: String, unit: TrackerUnit) {
        self.mediaID = mediaID
        self.title = title
        self.unit = unit
    }

    init?(propertyList: Any?) {
        guard let values = propertyList as? [String: Any],
              let mediaID = values["id"] as? Int,
              let unit = (values["unit"] as? String).flatMap(TrackerUnit.init)
        else { return nil }
        self.init(mediaID: mediaID, title: values["title"] as? String ?? "", unit: unit)
    }
}

/// Series → list entry, saved locally and mirrored to iCloud's key-value store, like `Bookmarks`.
@MainActor
final class TrackerLinks: ObservableObject {
    static let shared = TrackerLinks()

    static let storeKey = "trackerLinks.v1"

    /// `series key -> tracker -> link`, in its stored form.
    @Published private var stored: [String: [String: Any]]

    private let defaults: UserDefaults
    private let cloud: NSUbiquitousKeyValueStore?
    private var observer: NSObjectProtocol?

    init(defaults: UserDefaults = .standard, cloud: NSUbiquitousKeyValueStore? = Bookmarks.defaultCloudStore) {
        self.defaults = defaults
        self.cloud = cloud
        let local = defaults.dictionary(forKey: Self.storeKey) as? [String: [String: Any]] ?? [:]
        let remote = cloud?.dictionary(forKey: Self.storeKey) as? [String: [String: Any]] ?? [:]
        stored = local.merging(remote) { _, cloudValue in cloudValue }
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

    /// What links are keyed by: the series, or the title of a comic without one.
    nonisolated static func key(series: String?, title: String) -> String {
        let name = series.flatMap { $0.isEmpty ? nil : $0 } ?? title
        return LibraryGrouping.seriesKey(name)
    }

    func link(for key: String, tracker: TrackerID) -> TrackerLink? {
        TrackerLink(propertyList: stored[key]?[tracker.rawValue])
    }

    func set(_ link: TrackerLink?, for key: String, tracker: TrackerID) {
        var entry = stored[key] ?? [:]
        entry[tracker.rawValue] = link?.propertyList
        stored[key] = entry.isEmpty ? nil : entry
        defaults.set(stored, forKey: Self.storeKey)
        cloud?.set(stored, forKey: Self.storeKey)
    }

    private func cloudChanged() {
        guard let cloud else { return }
        // The other device's copy replaces ours: an unlink there must stick here too.
        stored = cloud.dictionary(forKey: Self.storeKey) as? [String: [String: Any]] ?? [:]
        defaults.set(stored, forKey: Self.storeKey)
    }
}

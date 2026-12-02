import Combine
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Reading statistics: pages read, time spent reading and comics finished, per calendar day.
/// Everything shown on the statistics screen is derived from those daily totals. This device's
/// own totals live in a JSON file in Application Support; a compact copy goes to iCloud's
/// key-value store (one key per device, see `ReadingStats`) so the other devices can add it up.
struct ReadingStatsData: Codable, Equatable {
    struct Day: Codable, Equatable {
        var pages = 0
        var seconds = 0
        var finished = 0
    }

    /// Keyed by local calendar day, "yyyy-MM-dd".
    var days: [String: Day] = [:]

    static func key(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    mutating func addPages(_ count: Int, on date: Date, calendar: Calendar = .current) {
        guard count > 0 else { return }
        days[Self.key(for: date, calendar: calendar), default: Day()].pages += count
    }

    mutating func addSeconds(_ seconds: Int, on date: Date, calendar: Calendar = .current) {
        guard seconds > 0 else { return }
        days[Self.key(for: date, calendar: calendar), default: Day()].seconds += seconds
    }

    mutating func addFinishedComic(on date: Date, calendar: Calendar = .current) {
        days[Self.key(for: date, calendar: calendar), default: Day()].finished += 1
    }

    func day(_ date: Date, calendar: Calendar = .current) -> Day {
        days[Self.key(for: date, calendar: calendar)] ?? Day()
    }

    /// Consecutive days with at least one page read, ending today — or yesterday, so the
    /// streak isn't shown as broken in the morning before today's reading.
    func streak(today: Date, calendar: Calendar = .current) -> Int {
        var date = calendar.startOfDay(for: today)
        if day(date, calendar: calendar).pages == 0 {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: date) else { return 0 }
            date = yesterday
        }
        var count = 0
        while day(date, calendar: calendar).pages > 0 {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: date) else { break }
            date = previous
        }
        return count
    }

    /// The longest run of reading days ever recorded.
    func longestStreak(calendar: Calendar = .current) -> Int {
        let readDays = days.filter { $0.value.pages > 0 }.keys.sorted()
        var best = 0
        var run = 0
        var previous: Date?
        let parser = DateFormatter()
        parser.calendar = calendar
        parser.timeZone = calendar.timeZone
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        for key in readDays {
            guard let date = parser.date(from: key) else { continue }
            if let previous, calendar.dateComponents([.day], from: previous, to: date).day == 1 {
                run += 1
            } else {
                run = 1
            }
            best = max(best, run)
            previous = date
        }
        return best
    }

    /// The last `count` days, oldest first, today included.
    func lastDays(_ count: Int, endingOn today: Date, calendar: Calendar = .current) -> [(date: Date, day: Day)] {
        let start = calendar.startOfDay(for: today)
        return (0..<count).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: start) else { return nil }
            return (date, day(date, calendar: calendar))
        }
    }

    /// Pages read on each of the last 7 days, oldest first, today included.
    func weekPages(endingOn today: Date, calendar: Calendar = .current) -> [Int] {
        lastDays(7, endingOn: today, calendar: calendar).map(\.day.pages)
    }

    /// The same week as heights between 0 and 1 for a small bar chart: the busiest day is 1.
    /// A day with no reading is 0, and a week with none is all zeros.
    func weekBarFractions(endingOn today: Date, calendar: Calendar = .current) -> [Double] {
        let pages = weekPages(endingOn: today, calendar: calendar)
        guard let most = pages.max(), most > 0 else { return pages.map { _ in 0 } }
        return pages.map { Double($0) / Double(most) }
    }

    var totalPages: Int { days.values.reduce(0) { $0 + $1.pages } }
    var totalSeconds: Int { days.values.reduce(0) { $0 + $1.seconds } }
    var totalFinished: Int { days.values.reduce(0) { $0 + $1.finished } }
}

extension ReadingStatsData {
    /// Both devices' days added up: pages, seconds and finished comics are counts, so the
    /// combined total is the sum (a per-day maximum would lose reading done on both).
    func summed(with other: ReadingStatsData) -> ReadingStatsData {
        var result = self
        for (key, day) in other.days {
            var merged = result.days[key] ?? Day()
            merged.pages += day.pages
            merged.seconds += day.seconds
            merged.finished += day.finished
            result.days[key] = merged
        }
        return result
    }
}

/// What one device publishes in iCloud's key-value store, under `stats.v1.<device id>`: a short
/// name for the breakdown and the daily totals as `"20261202": [pages, seconds, finished]`
/// (about 25 bytes a day: ten years stay under 100 KB, well inside the 1 MB the whole store has).
struct ReadingStatsDevicePayload: Codable, Equatable {
    var name: String
    var days: [String: [Int]]

    /// Kept under this many encoded bytes by dropping the oldest days from the published copy
    /// (never from the local file): the store's 1 MB is shared with everything else the app keeps there.
    static let maxBytes = 200_000

    init(name: String, data: ReadingStatsData) {
        self.name = name
        var days: [String: [Int]] = [:]
        for (key, day) in data.days where day.pages > 0 || day.seconds > 0 || day.finished > 0 {
            days[key.replacingOccurrences(of: "-", with: "")] = [day.pages, day.seconds, day.finished]
        }
        self.days = days
    }

    var statsData: ReadingStatsData {
        var data = ReadingStatsData()
        for (key, values) in days where key.count == 8 && values.count == 3 {
            let dashed = "\(key.prefix(4))-\(key.dropFirst(4).prefix(2))-\(key.suffix(2))"
            data.days[dashed] = ReadingStatsData.Day(pages: values[0], seconds: values[1], finished: values[2])
        }
        return data
    }

    func encoded() -> Data? {
        var copy = self
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var data = try? encoder.encode(copy)
        while let current = data, current.count > Self.maxBytes, let oldest = copy.days.keys.min() {
            copy.days[oldest] = nil
            data = try? encoder.encode(copy)
        }
        return data
    }
}

/// Owns the stats and the reading session being timed.
///
/// Each device writes only its own totals (`local`, the JSON file) and publishes them under its
/// own key in iCloud's key-value store, so two devices never overwrite each other. `data` is what
/// the screens show: this device plus every other device, added up. A device that's no longer
/// used stays in the total. "Reset" clears this device only.
@MainActor
final class ReadingStats: ObservableObject {
    static let shared = ReadingStats(fileURL: ReadingStats.defaultFileURL)

    /// One of the user's other devices, as published in iCloud.
    struct OtherDevice: Identifiable, Equatable {
        let id: String
        let name: String
        let data: ReadingStatsData
    }

    /// Everything the screens show: this device and the others, added up.
    @Published private(set) var data: ReadingStatsData
    /// Only this device's reading.
    @Published private(set) var local: ReadingStatsData
    @Published private(set) var otherDevices: [OtherDevice] = []

    /// A pause longer than this between two page turns isn't counted as reading (the phone
    /// was put down with the comic open).
    static let maxCountedGap: TimeInterval = 5 * 60

    static let cloudKeyPrefix = "stats.v1."
    static let deviceIDKey = "readingStats.deviceID"

    let deviceID: String
    private let deviceName: String
    private let fileURL: URL?
    private let cloud: NSUbiquitousKeyValueStore?
    private var observer: NSObjectProtocol?
    private var lastActivity: Date?

    init(
        fileURL: URL?,
        cloud: NSUbiquitousKeyValueStore? = ReadingStats.defaultCloudStore,
        defaults: UserDefaults = .standard,
        deviceName: String = ReadingStats.defaultDeviceName
    ) {
        self.fileURL = fileURL
        self.cloud = cloud
        self.deviceName = deviceName
        if let existing = defaults.string(forKey: Self.deviceIDKey) {
            deviceID = existing
        } else {
            deviceID = UUID().uuidString
            defaults.set(deviceID, forKey: Self.deviceIDKey)
        }
        let stored: ReadingStatsData
        if let fileURL, let bytes = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(ReadingStatsData.self, from: bytes) {
            stored = decoded
        } else {
            stored = ReadingStatsData()
        }
        local = stored
        data = stored
        if let cloud {
            observer = NotificationCenter.default.addObserver(
                forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                object: cloud,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.loadOtherDevices() }
            }
            cloud.synchronize()
            loadOtherDevices()
            publish()
        }
    }

    /// Application Support/ReadingStats.json; nothing under UI tests (they must not leave stats behind).
    nonisolated static var defaultFileURL: URL? {
        guard !CommandLine.arguments.contains("--uitesting"),
              let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("ReadingStats.json")
    }

    /// No iCloud store under UI tests: they must neither read nor leave stats behind.
    nonisolated static var defaultCloudStore: NSUbiquitousKeyValueStore? {
        CommandLine.arguments.contains("--uitesting") ? nil : .default
    }

    /// Short and free of personal data: the device family, not the name the user gave it.
    nonisolated static var defaultDeviceName: String {
        #if os(macOS)
        return "Mac"
        #elseif os(tvOS)
        return "Apple TV"
        #else
        return UIDevice.current.model
        #endif
    }

    /// The reader opened a comic or came back to the foreground.
    func sessionStarted(at date: Date = Date()) {
        lastActivity = date
    }

    /// A new page reached while reading forward: one page read, plus the time since the
    /// previous activity (capped, see `maxCountedGap`).
    func pageRead(at date: Date = Date()) {
        countTime(until: date)
        local.addPages(1, on: date)
        save()
    }

    /// The reader closed or went to the background: the time since the last page counts too.
    func sessionEnded(at date: Date = Date()) {
        countTime(until: date)
        lastActivity = nil
        save()
        publish()
    }

    func comicFinished(at date: Date = Date()) {
        local.addFinishedComic(on: date)
        save()
        publish()
    }

    /// Clears this device's reading only; the other devices keep theirs.
    func reset() {
        local = ReadingStatsData()
        save()
        publish()
    }

    private func countTime(until date: Date) {
        defer { lastActivity = date }
        guard let lastActivity else { return }
        let gap = date.timeIntervalSince(lastActivity)
        guard gap > 0, gap <= Self.maxCountedGap else { return }
        local.addSeconds(Int(gap.rounded()), on: date)
    }

    private func recompute() {
        data = otherDevices.reduce(local) { $0.summed(with: $1.data) }
    }

    private func save() {
        recompute()
        guard let fileURL, let encoded = try? JSONEncoder().encode(local) else { return }
        try? encoded.write(to: fileURL, options: .atomic)
    }

    /// This device's totals under its own key. Not on every page turn: when the session ends or
    /// the app goes to the background, which is when other devices need to see them.
    private func publish() {
        guard let cloud,
              let encoded = ReadingStatsDevicePayload(name: deviceName, data: local).encoded() else { return }
        cloud.set(encoded, forKey: Self.cloudKeyPrefix + deviceID)
    }

    private func loadOtherDevices() {
        guard let cloud else { return }
        let decoder = JSONDecoder()
        otherDevices = cloud.dictionaryRepresentation
            .compactMap { key, value -> OtherDevice? in
                guard key.hasPrefix(Self.cloudKeyPrefix) else { return nil }
                let id = String(key.dropFirst(Self.cloudKeyPrefix.count))
                guard id != deviceID, let bytes = value as? Data,
                      let payload = try? decoder.decode(ReadingStatsDevicePayload.self, from: bytes) else { return nil }
                return OtherDevice(id: id, name: payload.name, data: payload.statsData)
            }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        recompute()
    }
}

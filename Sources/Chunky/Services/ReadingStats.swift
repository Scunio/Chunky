import Combine
import Foundation

/// Reading statistics, kept on this device only (a JSON file in Application Support, never in
/// CloudKit and never sent anywhere): pages read, time spent reading and comics finished, per
/// calendar day. Everything shown on the statistics screen is derived from those daily totals.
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

/// Owns the stats file and the reading session being timed.
@MainActor
final class ReadingStats: ObservableObject {
    static let shared = ReadingStats(fileURL: ReadingStats.defaultFileURL)

    @Published private(set) var data: ReadingStatsData

    /// A pause longer than this between two page turns isn't counted as reading (the phone
    /// was put down with the comic open).
    static let maxCountedGap: TimeInterval = 5 * 60

    private let fileURL: URL?
    private var lastActivity: Date?

    init(fileURL: URL?) {
        self.fileURL = fileURL
        if let fileURL, let stored = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(ReadingStatsData.self, from: stored) {
            data = decoded
        } else {
            data = ReadingStatsData()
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

    /// The reader opened a comic or came back to the foreground.
    func sessionStarted(at date: Date = Date()) {
        lastActivity = date
    }

    /// A new page reached while reading forward: one page read, plus the time since the
    /// previous activity (capped, see `maxCountedGap`).
    func pageRead(at date: Date = Date()) {
        countTime(until: date)
        data.addPages(1, on: date)
        save()
    }

    /// The reader closed or went to the background: the time since the last page counts too.
    func sessionEnded(at date: Date = Date()) {
        countTime(until: date)
        lastActivity = nil
        save()
    }

    func comicFinished(at date: Date = Date()) {
        data.addFinishedComic(on: date)
        save()
    }

    func reset() {
        data = ReadingStatsData()
        save()
    }

    private func countTime(until date: Date) {
        defer { lastActivity = date }
        guard let lastActivity else { return }
        let gap = date.timeIntervalSince(lastActivity)
        guard gap > 0, gap <= Self.maxCountedGap else { return }
        data.addSeconds(Int(gap.rounded()), on: date)
    }

    private func save() {
        guard let fileURL, let encoded = try? JSONEncoder().encode(data) else { return }
        try? encoded.write(to: fileURL, options: .atomic)
    }
}

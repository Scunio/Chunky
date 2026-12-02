import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// Statistiche di lettura: giorni consecutivi, totali, ultimi 7 giorni, tempo con le pause lunghe escluse.
struct ReadingStatsTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Rome") ?? .current
        return calendar
    }

    private func date(_ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour)) ?? .distantPast
    }

    @Test func streakCountsConsecutiveDaysEndingToday() {
        var stats = ReadingStatsData()
        for day in [3, 4, 5] { stats.addPages(10, on: date(day), calendar: calendar) }
        stats.addPages(5, on: date(1), calendar: calendar)
        #expect(stats.streak(today: date(5), calendar: calendar) == 3)
    }

    @Test func streakIsKeptUntilTheEndOfTheNextDay() {
        var stats = ReadingStatsData()
        stats.addPages(10, on: date(4), calendar: calendar)
        stats.addPages(10, on: date(5), calendar: calendar)
        #expect(stats.streak(today: date(6, 8), calendar: calendar) == 2)
        #expect(stats.streak(today: date(7), calendar: calendar) == 0)
    }

    @Test func longestStreakAcrossTheWholeHistory() {
        var stats = ReadingStatsData()
        for day in [1, 2, 3, 4, 8, 9] { stats.addPages(1, on: date(day), calendar: calendar) }
        #expect(stats.longestStreak(calendar: calendar) == 4)
    }

    @Test func lastSevenDaysOldestFirstWithEmptyDays() {
        var stats = ReadingStatsData()
        stats.addPages(7, on: date(10), calendar: calendar)
        stats.addPages(3, on: date(4), calendar: calendar)
        let week = stats.lastDays(7, endingOn: date(10), calendar: calendar)
        #expect(week.count == 7)
        #expect(week.map(\.day.pages) == [3, 0, 0, 0, 0, 0, 7])
    }

    @Test func weekBarsAreScaledToTheBusiestDay() {
        var stats = ReadingStatsData()
        stats.addPages(10, on: date(10), calendar: calendar)
        stats.addPages(5, on: date(8), calendar: calendar)
        let bars = stats.weekBarFractions(endingOn: date(10), calendar: calendar)
        #expect(bars.count == 7)
        #expect(bars.last == 1)
        #expect(bars[4] == 0.5)
        #expect(bars[0] == 0)
        #expect(ReadingStatsData().weekBarFractions(endingOn: date(10), calendar: calendar) == Array(repeating: 0, count: 7))
    }

    @Test func totals() {
        var stats = ReadingStatsData()
        stats.addPages(10, on: date(1), calendar: calendar)
        stats.addPages(5, on: date(2), calendar: calendar)
        stats.addSeconds(600, on: date(2), calendar: calendar)
        stats.addFinishedComic(on: date(2), calendar: calendar)
        #expect(stats.totalPages == 15)
        #expect(stats.totalSeconds == 600)
        #expect(stats.totalFinished == 1)
    }

    @MainActor @Test func longPausesAreNotCountedAsReading() {
        let stats = ReadingStats(fileURL: nil, cloud: nil, defaults: Self.isolatedDefaults())
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        stats.sessionStarted(at: start)
        stats.pageRead(at: start.addingTimeInterval(30))
        stats.pageRead(at: start.addingTimeInterval(30 + 3600))
        stats.sessionEnded(at: start.addingTimeInterval(30 + 3600 + 20))
        #expect(stats.data.totalPages == 2)
        #expect(stats.data.totalSeconds == 50)
    }

    // MARK: - Devices

    private static func isolatedDefaults() -> UserDefaults {
        let name = "ReadingStatsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func devicesAreAddedUpNotMerged() {
        var phone = ReadingStatsData()
        phone.addPages(10, on: date(1), calendar: calendar)
        phone.addSeconds(100, on: date(1), calendar: calendar)
        var tablet = ReadingStatsData()
        tablet.addPages(20, on: date(1), calendar: calendar)
        tablet.addPages(5, on: date(2), calendar: calendar)
        tablet.addFinishedComic(on: date(2), calendar: calendar)

        let total = phone.summed(with: tablet)
        #expect(total.day(date(1), calendar: calendar).pages == 30)
        #expect(total.day(date(1), calendar: calendar).seconds == 100)
        #expect(total.day(date(2), calendar: calendar).pages == 5)
        #expect(total.totalFinished == 1)
        // Days read on different devices still make a streak.
        #expect(total.streak(today: date(2), calendar: calendar) == 2)
    }

    @Test func payloadRoundTripsThroughTheCompactForm() throws {
        var stats = ReadingStatsData()
        stats.addPages(12, on: date(3), calendar: calendar)
        stats.addSeconds(340, on: date(3), calendar: calendar)
        stats.addFinishedComic(on: date(4), calendar: calendar)
        let payload = ReadingStatsDevicePayload(name: "iPhone", data: stats)
        let bytes = try #require(payload.encoded())
        let decoded = try JSONDecoder().decode(ReadingStatsDevicePayload.self, from: bytes)
        #expect(decoded.name == "iPhone")
        #expect(decoded.statsData == stats)
        #expect(decoded.days["20261203"] == [12, 340, 0])
    }

    @Test func publishedCopyStaysUnderTheSizeLimitKeepingTheNewestDays() throws {
        var stats = ReadingStatsData()
        // Daily reading for ~33 years: about 22 bytes a day, past the limit.
        for offset in 0..<12_000 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: date(1)) else { continue }
            stats.addPages(10, on: day, calendar: calendar)
            stats.addSeconds(600, on: day, calendar: calendar)
        }
        let bytes = try #require(ReadingStatsDevicePayload(name: "iPad", data: stats).encoded())
        #expect(bytes.count <= ReadingStatsDevicePayload.maxBytes)
        let kept = try JSONDecoder().decode(ReadingStatsDevicePayload.self, from: bytes).statsData
        #expect(kept.day(date(1), calendar: calendar).pages == 10)
        #expect(kept.days.count < stats.days.count)
    }

    @MainActor @Test func resetClearsThisDeviceOnly() {
        let stats = ReadingStats(fileURL: nil, cloud: nil, defaults: Self.isolatedDefaults())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        stats.pageRead(at: now)
        #expect(stats.data.totalPages == 1)
        stats.reset()
        #expect(stats.local.days.isEmpty)
        #expect(stats.data.days.isEmpty)
    }

    @MainActor @Test func deviceIDIsStable() {
        let defaults = Self.isolatedDefaults()
        let first = ReadingStats(fileURL: nil, cloud: nil, defaults: defaults)
        let second = ReadingStats(fileURL: nil, cloud: nil, defaults: defaults)
        #expect(first.deviceID == second.deviceID)
    }
}

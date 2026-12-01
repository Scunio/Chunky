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
        let stats = ReadingStats(fileURL: nil)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        stats.sessionStarted(at: start)
        stats.pageRead(at: start.addingTimeInterval(30))
        stats.pageRead(at: start.addingTimeInterval(30 + 3600))
        stats.sessionEnded(at: start.addingTimeInterval(30 + 3600 + 20))
        #expect(stats.data.totalPages == 2)
        #expect(stats.data.totalSeconds == 50)
    }
}

import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// Widget e Top Shelf: link di apertura, avanzamento, lettura del file condiviso.
struct ReadingSnapshotTests {
    @Test func openURLRoundTrips() throws {
        let id = UUID()
        let url = try #require(ReadingSnapshot.openURL(forComicID: id.uuidString))
        #expect(url.absoluteString.hasPrefix("chunky://open?id="))
        #expect(ReadingSnapshot.comicID(fromOpenURL: url) == id)
    }

    @Test func otherURLsAreNotOpenRequests() throws {
        #expect(ReadingSnapshot.comicID(fromOpenURL: URL(fileURLWithPath: "/tmp/a.cbz")) == nil)
        #expect(ReadingSnapshot.comicID(fromOpenURL: try #require(URL(string: "chunky://open?id=nope"))) == nil)
        #expect(ReadingSnapshot.comicID(fromOpenURL: try #require(URL(string: "other://open?id=\(UUID().uuidString)"))) == nil)
    }

    @Test func progressGoesFromZeroToOne() {
        func item(_ page: Int, of count: Int) -> ReadingSnapshot.Item {
            ReadingSnapshot.Item(id: "a", title: "", series: nil, page: page, pageCount: count, lastOpened: Date(), coverFile: nil)
        }
        #expect(item(0, of: 10).progress == 0)
        #expect(item(9, of: 10).progress == 1)
        #expect(item(3, of: 1).progress == 0)
    }

    @Test func loadsWhatWasWritten() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chunky-snapshot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let snapshot = ReadingSnapshot(items: [
            ReadingSnapshot.Item(id: "x", title: "Tex", series: "Tex", page: 2, pageCount: 9,
                                 lastOpened: Date(timeIntervalSince1970: 1_800_000_000), coverFile: "x.jpg")
        ])
        try JSONEncoder().encode(snapshot).write(to: folder.appendingPathComponent(ReadingSnapshot.fileName))
        let loaded = ReadingSnapshot.load(from: folder)
        #expect(loaded == snapshot)
        #expect(loaded.coverURL(for: snapshot.items[0], in: folder)?.lastPathComponent == "x.jpg")
        #expect(ReadingSnapshot.load(from: folder.appendingPathComponent("missing")).items.isEmpty)
    }

    @Test func coverThumbnailIsSmall() throws {
        let url = try #require(Fixtures.url("sample.cbz"))
        let page = try #require(try CBZPageProvider(fileURL: url).rawData(atPage: 0))
        let thumb = try #require(ReadingSnapshotWriter.thumbnail(of: page))
        #expect(!thumb.isEmpty)
    }
}

/// The widgets' streak and week, computed from the days in the snapshot.
struct ReadingSnapshotStatsTests {
    private let calendar = Calendar(identifier: .gregorian)

    private func day(_ offset: Int, from today: Date, pages: Int) -> ReadingSnapshot.Day {
        let date = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: today)) ?? today
        return ReadingSnapshot.Day(date: date, pages: pages, seconds: pages * 30)
    }

    @Test func streakCountsBackFromTodayOrYesterday() {
        let today = Date(timeIntervalSince1970: 1_800_000_000)
        let reading = ReadingSnapshot(days: [day(-3, from: today, pages: 4), day(-2, from: today, pages: 1),
                                             day(-1, from: today, pages: 9)])
        // Nothing yet today: the streak isn't broken until tomorrow.
        #expect(reading.streak(today: today, calendar: calendar) == 3)
        var withToday = reading
        withToday.days.append(day(0, from: today, pages: 2))
        #expect(withToday.streak(today: today, calendar: calendar) == 4)
        let broken = ReadingSnapshot(days: [day(-2, from: today, pages: 4)])
        #expect(broken.streak(today: today, calendar: calendar) == 0)
    }

    @Test func weekHasSevenDaysEndingToday() {
        let today = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = ReadingSnapshot(days: [day(-10, from: today, pages: 50), day(-6, from: today, pages: 3),
                                              day(0, from: today, pages: 7)])
        let week = snapshot.week(endingOn: today, calendar: calendar)
        #expect(week.count == 7)
        #expect(week.map(\.pages) == [3, 0, 0, 0, 0, 0, 7])
        #expect(week.last?.date == calendar.startOfDay(for: today))
    }

    @Test func oldSnapshotsStillDecode() throws {
        let json = #"{"items":[]}"#
        let decoded = try JSONDecoder().decode(ReadingSnapshot.self, from: Data(json.utf8))
        #expect(decoded.upNext.isEmpty && decoded.recent.isEmpty && decoded.days.isEmpty)
        #expect(decoded.longestStreak == 0)
    }

    @Test func newFieldsRoundTrip() throws {
        let today = Date(timeIntervalSince1970: 1_800_000_000)
        let item = ReadingSnapshot.Item(id: "x", title: "Tex", series: "Tex", page: 0, pageCount: 9,
                                        lastOpened: today, coverFile: nil)
        let snapshot = ReadingSnapshot(items: [], upNext: [item], recent: [item],
                                       days: [day(0, from: today, pages: 2)], longestStreak: 4)
        let decoded = try JSONDecoder().decode(ReadingSnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(decoded == snapshot)
        #expect(decoded.allItems.count == 2)
    }

    @Test func snapshotWrittenBeforeProIsNotLocked() throws {
        let old = try #require(#"{"items":[],"longestStreak":3}"#.data(using: .utf8))
        let snapshot = try JSONDecoder().decode(ReadingSnapshot.self, from: old)
        #expect(snapshot.isPro)
        #expect(ReadingSnapshot.Widget.allCases.allSatisfy { !snapshot.isLocked($0) })
    }

    @Test func withoutProOnlyContinueReadingStaysOpen() throws {
        let free = try JSONDecoder().decode(ReadingSnapshot.self, from: JSONEncoder().encode(ReadingSnapshot(isPro: false)))
        #expect(!free.isPro)
        #expect(ReadingSnapshot.Widget.allCases.filter { !free.isLocked($0) } == [.continueReading])
    }

    @MainActor
    @Test(arguments: [false, true])
    func appLockEmptiesTheSnapshotButKeepsPro(isPro: Bool) {
        let snapshot = ReadingSnapshotWriter.snapshot(for: [], stats: ReadingStatsData(), appLockEnabled: true,
                                                      isPro: isPro) { _ in false }
        #expect(snapshot == ReadingSnapshot(isPro: isPro))
    }
}

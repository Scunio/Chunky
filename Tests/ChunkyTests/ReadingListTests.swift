import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// "In lettura": ordine per ultima lettura, prossimo numero, lasciati a metà.
struct ReadingListTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func days(_ count: Double) -> Date { now.addingTimeInterval(-count * 86_400) }

    private func item(_ id: Int, _ title: String, series: String? = nil, page: Int, of count: Int = 20, opened: Date? = nil) -> ReadingList.Item {
        ReadingList.Item(id: id, title: title, series: series, lastReadPage: page, pageCount: count, lastOpened: opened)
    }

    @Test func inProgressMostRecentFirst() {
        let list = ReadingList.build([
            item(1, "A", page: 3, opened: days(5)),
            item(2, "B", page: 7, opened: days(1)),
            item(3, "C", page: 0),
            item(4, "D", page: 19, opened: days(2))
        ], now: now)
        #expect(list.active == [2, 1])
    }

    @Test func untouchedForMonthsGoesToLeftHalfway() {
        let list = ReadingList.build([
            item(1, "A", page: 3, opened: days(90)),
            item(2, "B", page: 3, opened: days(10))
        ], now: now)
        #expect(list.active == [2])
        #expect(list.stale == [1])
    }

    @Test func nextIssueAfterTheLastOneFinished() {
        let list = ReadingList.build([
            item(1, "Tex 1", series: "Tex", page: 19, opened: days(3)),
            item(2, "Tex 2", series: "Tex", page: 19, opened: days(1)),
            item(3, "Tex 10", series: "Tex", page: 0),
            item(4, "Tex 3", series: "Tex", page: 0)
        ], now: now)
        // Natural order: 1, 2, 3, 10 — the next after "Tex 2" is "Tex 3", not "Tex 10".
        #expect(list.upNext == [4])
    }

    @Test func noSuggestionWhileTheSeriesIsInProgressOrAlreadyStarted() {
        let reading = ReadingList.build([
            item(1, "Dylan Dog 1", series: "Dylan Dog", page: 19, opened: days(2)),
            item(2, "Dylan Dog 2", series: "Dylan Dog", page: 5, opened: days(1)),
            item(3, "Dylan Dog 3", series: "Dylan Dog", page: 0)
        ], now: now)
        #expect(reading.upNext.isEmpty)
        let lastIssue = ReadingList.build([
            item(1, "Zagor 1", series: "Zagor", page: 19, opened: days(2))
        ], now: now)
        #expect(lastIssue.upNext.isEmpty)
    }

    @Test func oldFinishedSeriesAreNotSuggested() {
        let list = ReadingList.build([
            item(1, "Nathan 1", series: "Nathan", page: 19, opened: days(200)),
            item(2, "Nathan 2", series: "Nathan", page: 0)
        ], now: now)
        #expect(list.upNext.isEmpty)
    }
}

/// "Ricomincia dall'inizio": page 1, still in progress, favorites and bookmarks untouched.
@MainActor
struct RestartFromBeginningTests {
    @Test func backToFirstPageKeepingTheRest() throws {
        let context = try TestStore.makeContext()
        let comic = ComicEntity.create(title: "Tex", relativePath: "tex.cbz", format: .cbz, in: context)
        comic.pageCount = 20
        comic.lastReadPage = 12
        comic.isFavorite = true
        let opened = Date(timeIntervalSince1970: 1_700_000_000)
        comic.dateLastOpened = opened
        let suite = "restart-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defer { defaults.removePersistentDomain(forName: suite) }
        let bookmarks = Bookmarks(defaults: defaults, cloud: nil)
        bookmarks.toggle(5, in: comic.id)

        restartComicFromBeginning(comic, now: opened.addingTimeInterval(60))

        #expect(comic.lastReadPage == 0)
        #expect((comic.dateLastOpened ?? .distantPast) > opened)
        #expect(comic.isFavorite)
        #expect(bookmarks.pages(for: comic.id) == [5])
    }
}

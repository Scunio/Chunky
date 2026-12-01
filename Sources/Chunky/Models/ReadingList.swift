import Foundation

/// "In lettura" as a reading list rather than a filtered library:
/// - **Prossimo**: the next issue of a series whose latest issue you finished, when it's in
///   the library and not started yet (and nothing else of that series is in progress);
/// - **In corso**: the comics started and not finished, most recently read first;
/// - **Lasciati a metà**: the ones untouched for longer than `staleAfter`, kept apart so they
///   don't clutter the list.
///
/// Works on plain values (`Item`) so the rules are testable without Core Data.
enum ReadingList {
    struct Item: Equatable {
        let id: Int
        let title: String
        let series: String?
        let lastReadPage: Int
        let pageCount: Int
        let lastOpened: Date?

        var isFinished: Bool { pageCount > 0 && lastReadPage >= pageCount - 1 }
        var isReading: Bool { lastReadPage > 0 && !isFinished }
        var isUnread: Bool { lastReadPage <= 0 && !isFinished }
    }

    struct Result: Equatable {
        var upNext: [Int] = []
        var active: [Int] = []
        var stale: [Int] = []
    }

    /// Two months without opening it: "left halfway".
    static let staleAfter: TimeInterval = 60 * 24 * 3600

    static func build(_ items: [Item], now: Date = Date()) -> Result {
        var result = Result()
        let reading = items
            .filter(\.isReading)
            .sorted { ($0.lastOpened ?? .distantPast) > ($1.lastOpened ?? .distantPast) }
        for item in reading {
            if let opened = item.lastOpened, now.timeIntervalSince(opened) > staleAfter {
                result.stale.append(item.id)
            } else {
                result.active.append(item.id)
            }
        }

        let bySeries = Dictionary(grouping: items.filter { !($0.series ?? "").isEmpty }) { $0.series ?? "" }
        var candidates: [(id: Int, finishedAt: Date)] = []
        for (_, issues) in bySeries {
            guard !issues.contains(where: \.isReading) else { continue }
            let ordered = issues.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            // The last issue finished, in issue order: what comes right after it is next.
            guard let lastFinished = ordered.lastIndex(where: \.isFinished),
                  lastFinished + 1 < ordered.count else { continue }
            let next = ordered[lastFinished + 1]
            guard next.isUnread else { continue }
            let finishedAt = ordered[lastFinished].lastOpened ?? .distantPast
            // A series abandoned long ago doesn't need suggesting.
            guard now.timeIntervalSince(finishedAt) <= staleAfter else { continue }
            candidates.append((next.id, finishedAt))
        }
        result.upNext = candidates.sorted { $0.finishedAt > $1.finishedAt }.map(\.id)
        return result
    }
}

extension ReadingList {
    /// The same lists as `build`, as comics: what the reading-list screen and the library's
    /// header cards show.
    static func comics(from comics: [ComicEntity], now: Date = Date())
        -> (upNext: [ComicEntity], active: [ComicEntity], stale: [ComicEntity]) {
        let result = build(comics.enumerated().map { index, comic in
            Item(id: index, title: comic.title ?? "", series: comic.seriesName,
                 lastReadPage: Int(comic.lastReadPage), pageCount: Int(comic.pageCount),
                 lastOpened: comic.dateLastOpened)
        }, now: now)
        return (result.upNext.map { comics[$0] }, result.active.map { comics[$0] }, result.stale.map { comics[$0] })
    }
}

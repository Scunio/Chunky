import Foundation

/// What the widgets (iPhone/iPad) and the Top Shelf (Apple TV) show: the comics being read,
/// most recent first. The app writes it into the shared App Group container, the extensions
/// only read it — they never open the library database.
///
/// Compiled into the app and into each extension (Sources/Shared).
struct ReadingSnapshot: Codable, Equatable {
    struct Item: Codable, Equatable, Identifiable {
        let id: String
        let title: String
        let series: String?
        /// 0-based, like the reader.
        let page: Int
        let pageCount: Int
        let lastOpened: Date
        /// File name of the cover inside the shared folder, if there is one.
        let coverFile: String?

        var progress: Double {
            pageCount > 1 ? min(max(Double(page) / Double(pageCount - 1), 0), 1) : 0
        }

        /// Opens the comic in the app (`chunky://open?id=…`).
        var openURL: URL? { ReadingSnapshot.openURL(forComicID: id) }
    }

    /// Pages read and time spent on one day, for the streak and the week's activity.
    struct Day: Codable, Equatable {
        /// Start of the day, in the user's calendar.
        let date: Date
        let pages: Int
        let seconds: Int
    }

    /// Comics in progress, most recently opened first.
    var items: [Item] = []
    /// The next issue of a series just finished ("Il prossimo della serie").
    var upNext: [Item] = []
    /// The comics added last, newest first (the shelf widget).
    var recent: [Item] = []
    /// The last `statsDays` days, oldest first. Empty with the app lock on.
    var days: [Day] = []
    /// Longest run of reading days ever.
    var longestStreak = 0
    /// Whether the widgets that need Chunky Pro may show their content.
    var isPro = true

    init(items: [Item] = [], upNext: [Item] = [], recent: [Item] = [], days: [Day] = [], longestStreak: Int = 0,
         isPro: Bool = true) {
        self.items = items
        self.upNext = upNext
        self.recent = recent
        self.days = days
        self.longestStreak = longestStreak
        self.isPro = isPro
    }

    /// Older snapshots only have `items`: the rest falls back to empty.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decodeIfPresent([Item].self, forKey: .items) ?? []
        upNext = try container.decodeIfPresent([Item].self, forKey: .upNext) ?? []
        recent = try container.decodeIfPresent([Item].self, forKey: .recent) ?? []
        days = try container.decodeIfPresent([Day].self, forKey: .days) ?? []
        longestStreak = try container.decodeIfPresent(Int.self, forKey: .longestStreak) ?? 0
        // Missing until the updated app has written once: nobody is locked in between.
        isPro = try container.decodeIfPresent(Bool.self, forKey: .isPro) ?? true
    }

    /// Consecutive reading days ending `today` — or yesterday, so the streak doesn't look
    /// broken in the morning before today's reading (as in the app's stats).
    func streak(today: Date, calendar: Calendar = .current) -> Int {
        let pagesByDay = Dictionary(days.map { (calendar.startOfDay(for: $0.date), $0.pages) }, uniquingKeysWith: +)
        var date = calendar.startOfDay(for: today)
        if (pagesByDay[date] ?? 0) == 0 {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: date) else { return 0 }
            date = yesterday
        }
        var count = 0
        while (pagesByDay[date] ?? 0) > 0 {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: date) else { break }
            date = previous
        }
        return count
    }

    /// The 7 days ending `today`, oldest first, days without reading included.
    func week(endingOn today: Date, calendar: Calendar = .current) -> [Day] {
        let byDay = Dictionary(days.map { (calendar.startOfDay(for: $0.date), $0) }, uniquingKeysWith: { first, _ in first })
        let start = calendar.startOfDay(for: today)
        return (0..<7).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: start) else { return nil }
            return byDay[date] ?? Day(date: date, pages: 0, seconds: 0)
        }
    }

    enum Widget: CaseIterable {
        case continueReading, streak, weeklyActivity, shelf
    }

    /// "Continua a leggere" is free; the others show the "Chunky Pro" state without it.
    func isLocked(_ widget: Widget) -> Bool {
        !isPro && widget != .continueReading
    }

    /// Every comic the snapshot mentions (each one may have a cover file).
    var allItems: [Item] { items + upNext + recent }

    static let appGroup = "group.com.scunio.Chunky"
    static let urlScheme = "chunky"
    static let fileName = "ReadingSnapshot.json"
    /// How many comics the snapshot keeps (the Top Shelf row, the largest widget).
    static let maxItems = 8
    static let maxUpNext = 3
    static let maxRecent = 8
    /// Enough history for a month-long streak.
    static let statsDays = 60

    static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("Reading", isDirectory: true)
    }

    static func load(from folder: URL? = ReadingSnapshot.folder) -> ReadingSnapshot {
        guard let folder,
              let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)),
              let snapshot = try? JSONDecoder().decode(ReadingSnapshot.self, from: data)
        else { return ReadingSnapshot() }
        return snapshot
    }

    func coverURL(for item: Item, in folder: URL? = ReadingSnapshot.folder) -> URL? {
        guard let folder, let file = item.coverFile else { return nil }
        return folder.appendingPathComponent(file)
    }

    static func openURL(forComicID id: String) -> URL? {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "id", value: id)]
        return components.url
    }

    /// The comic id in a `chunky://open?id=…` URL, nil for any other URL.
    static func comicID(fromOpenURL url: URL) -> UUID? {
        guard url.scheme?.lowercased() == urlScheme, url.host?.lowercased() == "open",
              let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "id" })?.value
        else { return nil }
        return UUID(uuidString: value)
    }
}

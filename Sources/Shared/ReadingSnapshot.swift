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

    var items: [Item] = []

    static let appGroup = "group.com.scunio.Chunky"
    static let urlScheme = "chunky"
    static let fileName = "ReadingSnapshot.json"
    /// How many comics the snapshot keeps (the Top Shelf row, the largest widget).
    static let maxItems = 8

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

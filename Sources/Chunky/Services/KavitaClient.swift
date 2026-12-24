import CoreData
import Foundation
import ZIPFoundation

/// Kavita (https://www.kavitareader.com), the self-hosted reading server, through its REST API
/// (OpenAPI 0.9.2): series come as series, and the page reached in Chunky is sent back to the
/// server.
///
/// Browsing: the account's root lists the libraries, a library its series, a series a flat list
/// of its chapters' files, in the server's order.
/// Signing in: the user's API key (auth key), kept as the account's password and sent as
/// `x-api-key`. Older servers refuse that header: the key is then exchanged for a token
/// (`Plugin/authenticate`), kept in memory.
struct KavitaClient: RemoteBrowsing {
    /// The server and the key, read from the account before any network wait.
    struct Connection {
        let base: URL
        let apiKey: String
    }

    /// The answer of `Plugin/authenticate`.
    struct User: Decodable {
        let username: String
        let token: String
    }

    struct Library: Decodable {
        let id: Int
        let name: String?
        /// Kavita's `LibraryType`.
        var type: Int?

        /// "Book" and "Light Novel": their EPUBs are books to read, not comics.
        var holdsBooks: Bool { type == 2 || type == 4 }
    }

    struct Series: Decodable {
        let id: Int
        let name: String?
        let originalName: String?
        let libraryId: Int

        var displayTitle: String {
            [name, originalName]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? "Serie \(id)"
        }
    }

    struct Volume: Decodable {
        let id: Int
        let minNumber: Double?
        let chapters: [Chapter]?
    }

    struct Chapter: Decodable {
        struct File: Decodable {
            let filePath: String?
            let format: Int?
        }

        /// Kavita's `MangaFormat.Image`: loose pictures, zipped by the server even when alone.
        static let imageFormat = 0
        /// The number Kavita gives to "no chapter" (a whole volume) and "no volume".
        static let noNumber: Double = -100_000
        /// The volume holding the specials.
        static let specialsVolume: Double = 100_000

        let id: Int
        let minNumber: Double?
        let files: [File]?

        /// The name the downloaded file gets, or nil when there's nothing Chunky can read. A
        /// single archive keeps the server's name; several files, or pictures, arrive zipped.
        func fileName(seriesName: String, volumeNumber: Double?) -> String? {
            guard let files, let first = files.first else { return nil }
            guard files.count == 1, first.format != Self.imageFormat else {
                return zipName(seriesName: seriesName, volumeNumber: volumeNumber)
            }
            // Windows servers send backslashes.
            let name = (first.filePath ?? "").split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
            guard !name.isEmpty else { return nil }
            return ComicFormat(fileExtension: (name as NSString).pathExtension) == nil ? nil : name
        }

        private func zipName(seriesName: String, volumeNumber: Double?) -> String {
            let number: String
            if let minNumber, minNumber != Self.noNumber {
                number = "c" + Self.text(minNumber)
            } else if let volumeNumber, volumeNumber != Self.noNumber, volumeNumber != Self.specialsVolume {
                number = "v" + Self.text(volumeNumber)
            } else {
                number = "#\(id)"
            }
            let series = seriesName.replacingOccurrences(of: "/", with: "-")
            return (series.isEmpty ? number : "\(series) \(number)") + ".cbz"
        }

        private static func text(_ number: Double) -> String {
            number == number.rounded() ? String(Int(number)) : String(number)
        }
    }

    /// What saving the progress of a chapter needs to know about it (`Reader/chapter-info`).
    struct ChapterInfo: Decodable, Equatable {
        let volumeId: Int
        let seriesId: Int
        let libraryId: Int
        let pages: Int?
    }

    static let pageSize = 200

    /// No cookies: every request carries its own credentials.
    static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()

    var session: URLSession = KavitaClient.defaultSession
    /// Books are left out where they can't ever be read.
    var platform = ProPlatform.current

    // MARK: - Browsing

    func listEntries(at url: URL, account: RemoteAccountEntity) async throws -> [RemoteEntry] {
        try await entries(at: url, connection: try await Self.connection(of: account))
    }

    func entries(at url: URL, connection: Connection) async throws -> [RemoteEntry] {
        let base = connection.base
        if url.path.hasSuffix("/api/Series/volumes"), let seriesID = Self.query("seriesId", of: url) {
            return try await files(ofSeries: seriesID, named: Self.query("name", of: url) ?? "",
                                   holdsBooks: Self.query("books", of: url) != nil, connection: connection)
        }
        if url.path.hasSuffix("/api/Series/v2"), let libraryID = Self.query("libraryId", of: url).flatMap({ Int($0) }) {
            return try await series(ofLibrary: libraryID, holdsBooks: Self.query("books", of: url) != nil,
                                    connection: connection)
        }
        let libraries: [Library] = try await get(base.appendingPathComponent("api/Library/libraries"), connection: connection)
        return libraries.map { library in
            RemoteEntry(
                title: library.name ?? "Libreria \(library.id)",
                isContainer: true,
                url: Self.url(base, "api/Series/v2", [URLQueryItem(name: "libraryId", value: String(library.id))]
                    + Self.bookQuery(library.holdsBooks))
            )
        }
    }

    /// Carried down from a library to its files, whose addresses say nothing about it.
    private static func bookQuery(_ holdsBooks: Bool) -> [URLQueryItem] {
        holdsBooks ? [URLQueryItem(name: "books", value: "1")] : []
    }

    private func series(ofLibrary libraryID: Int, holdsBooks: Bool, connection: Connection) async throws -> [RemoteEntry] {
        var entries: [RemoteEntry] = []
        var page = 1
        while page <= 100 {
            var request = URLRequest(url: Self.url(connection.base, "api/Series/v2", [
                URLQueryItem(name: "PageNumber", value: String(page)),
                URLQueryItem(name: "PageSize", value: String(Self.pageSize))
            ]))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Self.seriesFilterBody()
            let found: [Series] = try await decode(send(request, connection: connection))
            entries += found.filter { $0.libraryId == libraryID }.map { item in
                RemoteEntry(
                    title: item.displayTitle,
                    isContainer: true,
                    url: Self.url(connection.base, "api/Series/volumes", [
                        URLQueryItem(name: "seriesId", value: String(item.id)),
                        URLQueryItem(name: "name", value: item.displayTitle)
                    ] + Self.bookQuery(holdsBooks))
                )
            }
            // The server's page, not the filtered one: a page of other libraries isn't the end.
            if found.count < Self.pageSize { break }
            page += 1
        }
        return entries
    }

    private func files(ofSeries seriesID: String, named name: String, holdsBooks: Bool, connection: Connection) async throws -> [RemoteEntry] {
        let url = Self.url(connection.base, "api/Series/volumes", [URLQueryItem(name: "seriesId", value: seriesID)])
        let volumes: [Volume] = try await get(url, connection: connection)
        return volumes.flatMap { volume in
            (volume.chapters ?? []).compactMap { chapter -> RemoteEntry? in
                guard let fileName = chapter.fileName(seriesName: name, volumeNumber: volume.minNumber) else { return nil }
                let isBook = holdsBooks && (fileName as NSString).pathExtension.lowercased() == "epub"
                if isBook && platform == .tvOS { return nil }
                return RemoteEntry(title: fileName, isContainer: false,
                                   url: Self.downloadURL(base: connection.base, chapterID: chapter.id), isTextBook: isBook)
            }
        }
    }

    /// "All series, by sort name": the filter the server requires, with no condition.
    static func seriesFilterBody() -> Data? {
        let body: [String: Any] = [
            "id": 0,
            "statements": [[String: Any]](),
            "combination": 1,
            "entityType": 0,
            "limitTo": 0,
            "sortOptions": ["sortField": 1, "isAscending": true] as [String: Any]
        ]
        return try? JSONSerialization.data(withJSONObject: body)
    }

    func download(_ entry: RemoteEntry, account: RemoteAccountEntity) async throws -> URL {
        let connection = try await Self.connection(of: account)
        for attempt in 0..<2 {
            var request = URLRequest(url: entry.url)
            await Self.authorize(&request, connection: connection)
            do {
                let file = try await downloadFile(
                    request: request, username: nil, password: nil,
                    suggestedName: entry.title, forbidden: .downloadNotAllowed
                )
                do {
                    if file.pathExtension.lowercased() == "cbz" { try Self.mergeNestedArchives(in: file) }
                } catch {
                    try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                    throw error
                }
                return file
            } catch RemoteBrowsingError.unauthorized where attempt == 0 {
                try await renewToken(connection)
            }
        }
        throw RemoteBrowsingError.unauthorized
    }

    // MARK: - Chapters made of several files

    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "bmp"]
    private static let archiveExtensions: Set<String> = ["cbz", "zip", "cbr", "rar", "cb7", "7z", "cbt", "tar", "pdf", "epub"]

    /// Kavita zips the files of such a chapter as they are: a zip of archives, with no pages of
    /// its own. Rewrites it as one CBZ, the parts' pages in the order of their names. Any other
    /// file is left alone. Throws when a part isn't a zip, so the comic stays to be downloaded
    /// instead of becoming an empty one.
    static func mergeNestedArchives(in url: URL) throws {
        // Not a zip at all (a mislabelled RAR): the reader deals with it.
        guard let outer = try? Archive(url: url, accessMode: .read, pathEncoding: nil) else { return }
        let files = outer.filter { $0.type == .file }
        func hasExtension(_ entry: Entry, in set: Set<String>) -> Bool {
            set.contains((entry.path as NSString).pathExtension.lowercased())
        }
        guard !files.contains(where: { hasExtension($0, in: imageExtensions) }) else { return }
        let parts = files.filter { hasExtension($0, in: archiveExtensions) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        guard !parts.isEmpty else { return }

        let manager = FileManager.default
        let work = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: work) }
        let merged = work.appendingPathComponent("merged.cbz")
        guard let output = try? Archive(url: merged, accessMode: .create, pathEncoding: nil) else {
            throw RemoteBrowsingError.unreadableChapter
        }
        // Files are written under names of ours: an entry's path never touches the disk.
        let partFile = work.appendingPathComponent("part")
        let pageFile = work.appendingPathComponent("page")
        for (index, part) in parts.enumerated() {
            try? manager.removeItem(at: partFile)
            _ = try outer.extract(part, to: partFile)
            guard let inner = try? Archive(url: partFile, accessMode: .read, pathEncoding: nil) else {
                throw RemoteBrowsingError.unreadableChapter
            }
            let pages = inner.filter { $0.type == .file && hasExtension($0, in: imageExtensions) }
                .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            guard !pages.isEmpty else { throw RemoteBrowsingError.unreadableChapter }
            for (number, page) in pages.enumerated() {
                try? manager.removeItem(at: pageFile)
                _ = try inner.extract(page, to: pageFile)
                let name = String(format: "%04d/%05d.", index, number) + (page.path as NSString).pathExtension.lowercased()
                try output.addEntry(with: name, fileURL: pageFile, compressionMethod: .none)
            }
        }
        _ = try manager.replaceItemAt(url, withItemAt: merged)
    }

    // MARK: - Session

    /// Tokens by server and key, only for servers that refused the key itself.
    @MainActor private static var tokens: [String: String] = [:]

    private static func tokenKey(_ connection: Connection) -> String {
        connection.base.absoluteString + "\u{1F}" + connection.apiKey
    }

    @MainActor
    private static func authorize(_ request: inout URLRequest, connection: Connection) {
        if let token = tokens[tokenKey(connection)] {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        } else {
            request.setValue(connection.apiKey, forHTTPHeaderField: "x-api-key")
        }
    }

    @MainActor
    private static func store(token: String?, for connection: Connection) {
        tokens[tokenKey(connection)] = token
    }

    private func renewToken(_ connection: Connection) async throws {
        let user = try await signIn(connection)
        await Self.store(token: user.token, for: connection)
    }

    /// Exchanges the key for the user's name and a token. Also how the account form checks the
    /// key and learns whose it is. The request's URL holds the key: never log it.
    func signIn(_ connection: Connection) async throws -> User {
        var request = URLRequest(url: Self.authenticationURL(connection))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 { throw RemoteBrowsingError.unauthorized }
            guard (200..<300).contains(http.statusCode) else { throw RemoteBrowsingError.invalidResponse }
        }
        guard let user = try? JSONDecoder().decode(User.self, from: data) else { throw RemoteBrowsingError.parsingFailed }
        return user
    }

    static func authenticationURL(_ connection: Connection) -> URL {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        // By hand: `URLQueryItem` leaves "+" as it is, and the server reads it as a space.
        let key = connection.apiKey.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let endpoint = connection.base.appendingPathComponent("api/Plugin/authenticate")
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.percentEncodedQuery = "apiKey=\(key)&pluginName=Chunky"
        return components?.url ?? endpoint
    }

    /// The request with the key; refused with 401, it signs in once and repeats with the token.
    private func send(_ original: URLRequest, connection: Connection) async throws -> Data {
        for attempt in 0..<2 {
            var request = original
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            await Self.authorize(&request, connection: connection)
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 401 {
                    if attempt == 0 { try await renewToken(connection) }
                    continue
                }
                if http.statusCode == 403 { throw RemoteBrowsingError.unauthorized }
                guard (200..<300).contains(http.statusCode) else { throw RemoteBrowsingError.invalidResponse }
            }
            return data
        }
        await Self.store(token: nil, for: connection)
        throw RemoteBrowsingError.unauthorized
    }

    private func get<Value: Decodable>(_ url: URL, connection: Connection) async throws -> Value {
        try decode(try await send(URLRequest(url: url), connection: connection))
    }

    private func decode<Value: Decodable>(_ data: Data) throws -> Value {
        guard let value = try? JSONDecoder().decode(Value.self, from: data) else { throw RemoteBrowsingError.parsingFailed }
        return value
    }

    // MARK: - Reading progress

    /// Chapter facts by download URL: asking makes the server extract the chapter, so once.
    @MainActor private static var chapterInfos: [String: ChapterInfo] = [:]

    /// Kavita counts the pages read: the page's index (from 0) while reading, and the number
    /// of pages of the chapter once the last one is reached. A text book's positions aren't the
    /// server's pages: the same share of the book is sent (`isTextBook`).
    static func pageNumber(page: Int, pageCount: Int, serverPages: Int, isTextBook: Bool = false) -> Int {
        if pageCount > 0 && page >= pageCount - 1 {
            return serverPages > 0 ? serverPages : pageCount
        }
        var current = max(page, 0)
        if isTextBook && pageCount > 0 && serverPages > 0 { current = current * serverPages / pageCount }
        // The server may count fewer pages than Chunky: not finished before the last one.
        return serverPages > 0 ? min(current, serverPages - 1) : current
    }

    /// Body of `POST api/Reader/progress`.
    static func progressBody(chapterID: Int, pageNumber: Int, info: ChapterInfo, date: Date = Date()) -> Data? {
        let body: [String: Any] = [
            "volumeId": info.volumeId,
            "chapterId": chapterID,
            "pageNum": pageNumber,
            "seriesId": info.seriesId,
            "libraryId": info.libraryId,
            "lastModifiedUtc": ISO8601DateFormatter().string(from: date)
        ]
        return try? JSONSerialization.data(withJSONObject: body)
    }

    /// Sends the page reached to the server. Best effort: reading never waits for it and a
    /// failure is only logged (the next page turn tries again).
    func pushProgress(chapterID: Int, page: Int, pageCount: Int, connection: Connection, isTextBook: Bool = false) async {
        do {
            let cacheKey = Self.downloadURL(base: connection.base, chapterID: chapterID).absoluteString
            let info: ChapterInfo
            if let cached = await Self.chapterInfos[cacheKey] {
                info = cached
            } else {
                let url = Self.url(connection.base, "api/Reader/chapter-info", [URLQueryItem(name: "chapterId", value: String(chapterID))])
                info = try await get(url, connection: connection)
                await Self.remember(info, for: cacheKey)
            }
            var request = URLRequest(url: connection.base.appendingPathComponent("api/Reader/progress"))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let number = Self.pageNumber(page: page, pageCount: pageCount, serverPages: info.pages ?? 0,
                                         isTextBook: isTextBook)
            request.httpBody = Self.progressBody(chapterID: chapterID, pageNumber: number, info: info)
            _ = try await send(request, connection: connection)
        } catch {
            AppLog.log("Kavita: avanzamento non salvato (\(error.localizedDescription))")
        }
    }

    @MainActor
    private static func remember(_ info: ChapterInfo, for key: String) {
        chapterInfos[key] = info
    }

    // MARK: - URLs

    @MainActor
    static func connection(of account: RemoteAccountEntity) throws -> Connection {
        guard let base = account.serverURLString.flatMap(baseURL(from:)) else { throw RemoteBrowsingError.invalidResponse }
        guard let key = account.password, !key.isEmpty else { throw RemoteBrowsingError.unauthorized }
        return Connection(base: base, apiKey: key)
    }

    /// The server's address as typed, cut where the API starts: a pasted OPDS address
    /// (`…/api/opds/<key>`) must not end up in the account, which syncs through iCloud.
    static func baseURL(from string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              components.host?.isEmpty == false else { return nil }
        let parts = components.percentEncodedPath.split(separator: "/").prefix { $0.lowercased() != "api" }
        components.percentEncodedPath = parts.isEmpty ? "" : "/" + parts.joined(separator: "/")
        components.query = nil
        components.fragment = nil
        components.user = nil
        components.password = nil
        return components.url
    }

    /// How a chapter is stored as `sourceRelativePath`.
    static func downloadURL(base: URL, chapterID: Int) -> URL {
        url(base, "api/Download/chapter", [URLQueryItem(name: "chapterId", value: String(chapterID))])
    }

    static func chapterID(fromDownloadURL string: String) -> Int? {
        guard let url = URL(string: string), url.path.hasSuffix("/api/Download/chapter") else { return nil }
        return query("chapterId", of: url).flatMap { Int($0) }
    }

    private static func url(_ base: URL, _ path: String, _ query: [URLQueryItem]) -> URL {
        let endpoint = base.appendingPathComponent(path)
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = query
        return components?.url ?? endpoint
    }

    private static func query(_ name: String, of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}

/// Sends the reader's progress to Kavita for comics that came from a Kavita account.
@MainActor
enum KavitaProgressPush {
    private static var pending: [NSManagedObjectID: Task<Void, Never>] = [:]

    /// Debounced: a burst of page turns sends one request, with the last page.
    static func requestPush(_ comic: ComicEntity, isTextBook: Bool = false) {
        guard let accountID = comic.sourceAccountID,
              let source = comic.sourceRelativePath,
              let chapterID = KavitaClient.chapterID(fromDownloadURL: source),
              let context = comic.managedObjectContext else { return }
        let request = RemoteAccountEntity.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", accountID as CVarArg)
        request.fetchLimit = 1
        guard let account = (try? context.fetch(request))?.first, account.kind == .kavita,
              let connection = try? KavitaClient.connection(of: account) else { return }
        let page = Int(comic.lastReadPage)
        let pageCount = Int(comic.pageCount)
        let key = comic.objectID
        pending[key]?.cancel()
        pending[key] = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            pending[key] = nil
            await KavitaClient().pushProgress(chapterID: chapterID, page: page, pageCount: pageCount, connection: connection,
                                             isTextBook: isTextBook)
        }
    }
}

import CoreData
import Foundation

/// Komga (https://komga.org), the self-hosted comics server, through its own REST API rather
/// than its OPDS feed: series come as series (with their real names and issue order), and the
/// page reached in Chunky is sent back to the server, so Komga's web reader and other apps
/// continue from there.
///
/// Browsing: the account's root lists the series; a series lists its books, in issue order.
/// Signing in: the account's user name (Komga's e-mail) and password, as HTTP Basic auth.
struct KomgaClient: RemoteBrowsing {
    /// One page of a Komga listing (`Page<T>` on the server).
    struct Page<Item: Decodable>: Decodable {
        let content: [Item]
        let last: Bool?
    }

    struct Series: Decodable {
        struct Metadata: Decodable { let title: String? }
        let id: String
        let name: String
        let metadata: Metadata?

        var displayTitle: String {
            let title = metadata?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return title.isEmpty ? name : title
        }
    }

    struct Book: Decodable {
        struct Media: Decodable { let mediaType: String? }
        let id: String
        let name: String
        /// The file's path on the server: its name gives the format.
        let url: String?
        let media: Media?

        /// A file name Chunky can recognize, extension included.
        var fileName: String {
            let fromURL = (url.map { ($0 as NSString).lastPathComponent }) ?? ""
            if ComicFormat(fileExtension: (fromURL as NSString).pathExtension) != nil { return fromURL }
            return name + "." + Self.fileExtension(forMediaType: media?.mediaType)
        }

        static func fileExtension(forMediaType mediaType: String?) -> String {
            switch mediaType?.lowercased() {
            case "application/x-rar-compressed", "application/x-rar-compressed; version=4", "application/vnd.rar": "cbr"
            case "application/pdf": "pdf"
            case "application/epub+zip": "epub"
            case "application/x-7z-compressed": "cb7"
            case "application/x-tar": "cbt"
            default: "cbz"
            }
        }
    }

    /// Big pages: one request for most libraries, and the listing still follows `last`.
    static let pageSize = 500

    /// No cookies: Komga answers a login with a session cookie, and with the shared session
    /// every later request rode on it — a changed or wrong password kept working, and two
    /// Komga accounts on the same server would share one login. Basic auth on every request.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()

    func listEntries(at url: URL, account: RemoteAccountEntity) async throws -> [RemoteEntry] {
        guard let base = Self.baseURL(of: account) else { throw RemoteBrowsingError.invalidResponse }
        if url.path.hasSuffix("/books") {
            let books: [Book] = try await fetchAll(url, account: account)
            return books.map { book in
                RemoteEntry(
                    title: book.fileName,
                    isContainer: false,
                    url: base.appendingPathComponent("api/v1/books/\(book.id)/file")
                )
            }
        }
        let seriesURL = base.appendingPathComponent("api/v1/series")
        let series: [Series] = try await fetchAll(Self.listing(seriesURL, sort: "metadata.titleSort,asc"), account: account)
        return series.map { item in
            RemoteEntry(
                title: item.displayTitle,
                isContainer: true,
                url: Self.listing(base.appendingPathComponent("api/v1/series/\(item.id)/books"), sort: "metadata.numberSort,asc")
            )
        }
    }

    func download(_ entry: RemoteEntry, account: RemoteAccountEntity) async throws -> URL {
        try await downloadFile(from: entry.url, account: account, suggestedName: entry.title)
    }

    // MARK: - Reading progress

    /// The Komga book id inside a `…/api/v1/books/<id>/file` URL (how books are stored as
    /// `sourceRelativePath`).
    static func bookID(fromFileURL string: String) -> String? {
        guard let url = URL(string: string) else { return nil }
        let parts = url.pathComponents
        guard parts.count >= 3, parts.last == "file", parts[parts.count - 3] == "books" else { return nil }
        return parts[parts.count - 2]
    }

    /// Body of `PATCH /api/v1/books/<id>/read-progress`: Komga counts pages from 1.
    static func progressBody(page: Int, pageCount: Int) -> Data? {
        let completed = pageCount > 0 && page >= pageCount - 1
        let body: [String: Any] = completed ? ["completed": true] : ["page": page + 1, "completed": false]
        return try? JSONSerialization.data(withJSONObject: body)
    }

    /// Sends the page reached to the server. Best effort: reading never waits for it and a
    /// failure is only logged (the next page turn tries again).
    func pushProgress(bookID: String, page: Int, pageCount: Int, account: RemoteAccountEntity) async {
        guard let base = Self.baseURL(of: account) else { return }
        var request = authenticatedRequest(for: base.appendingPathComponent("api/v1/books/\(bookID)/read-progress"), account: account)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.progressBody(page: page, pageCount: pageCount)
        do {
            let (_, response) = try await Self.session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                AppLog.log("Komga: avanzamento non salvato (HTTP \(http.statusCode))")
            }
        } catch {
            AppLog.log("Komga: avanzamento non salvato (\(error.localizedDescription))")
        }
    }

    // MARK: - Helpers

    /// The server's address as typed, without a trailing "/api/..." if someone pasted one.
    static func baseURL(of account: RemoteAccountEntity) -> URL? {
        guard let string = account.serverURLString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !string.isEmpty else { return nil }
        return baseURL(from: string)
    }

    static func baseURL(from string: String) -> URL? {
        var trimmed = string
        if let range = trimmed.range(of: "/api/") { trimmed = String(trimmed[..<range.lowerBound]) }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        return URL(string: trimmed)
    }

    static func listing(_ url: URL, sort: String) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "size", value: String(pageSize)),
            URLQueryItem(name: "sort", value: sort)
        ]
        return components?.url ?? url
    }

    private func fetchAll<Item: Decodable>(_ url: URL, account: RemoteAccountEntity) async throws -> [Item] {
        var items: [Item] = []
        var pageNumber = 0
        while pageNumber < 100 {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            var query = components?.queryItems ?? []
            query.removeAll { $0.name == "page" }
            query.append(URLQueryItem(name: "page", value: String(pageNumber)))
            components?.queryItems = query
            guard let pageURL = components?.url else { throw RemoteBrowsingError.invalidResponse }
            var request = authenticatedRequest(for: pageURL, account: account)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await Self.session.data(for: request)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 401 || http.statusCode == 403 { throw RemoteBrowsingError.unauthorized }
                guard (200..<300).contains(http.statusCode) else { throw RemoteBrowsingError.invalidResponse }
            }
            guard let page = try? JSONDecoder().decode(Page<Item>.self, from: data) else {
                throw RemoteBrowsingError.parsingFailed
            }
            items += page.content
            if page.last ?? true || page.content.isEmpty { break }
            pageNumber += 1
        }
        return items
    }
}

/// Sends the reader's progress to Komga for comics that came from a Komga account.
@MainActor
enum KomgaProgressPush {
    private static var pending: [NSManagedObjectID: Task<Void, Never>] = [:]

    /// Debounced: a burst of page turns sends one request, with the last page.
    static func requestPush(_ comic: ComicEntity) {
        guard let accountID = comic.sourceAccountID,
              let source = comic.sourceRelativePath,
              let bookID = KomgaClient.bookID(fromFileURL: source),
              let context = comic.managedObjectContext else { return }
        let request = RemoteAccountEntity.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", accountID as CVarArg)
        request.fetchLimit = 1
        guard let account = (try? context.fetch(request))?.first, account.kind == .komga else { return }
        let page = Int(comic.lastReadPage)
        let pageCount = Int(comic.pageCount)
        let key = comic.objectID
        pending[key]?.cancel()
        pending[key] = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            pending[key] = nil
            await KomgaClient().pushProgress(bookID: bookID, page: page, pageCount: pageCount, account: account)
        }
    }
}

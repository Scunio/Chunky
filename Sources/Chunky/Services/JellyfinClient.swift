import CoreData
import Foundation

/// Jellyfin (https://jellyfin.org), the self-hosted media server, whose "Libri" libraries hold
/// comics (CBZ, CBR, PDF, EPUB). Through its REST API: the account's root lists the libraries,
/// a library or folder lists its folders and books, and a book downloads as its original file.
/// A comic finished in Chunky is marked as read on the server.
///
/// Signing in: user name and password, exchanged for an access token
/// (`/Users/AuthenticateByName`), kept in memory and renewed when the server refuses it.
struct JellyfinClient: RemoteBrowsing {
    struct Login: Decodable {
        struct User: Decodable { let Id: String }
        let AccessToken: String
        let User: User
    }

    struct Item: Decodable {
        let Id: String
        let Name: String
        let IsFolder: Bool?
        let `Type`: String?
        let Path: String?
        let CollectionType: String?

        /// A file name Chunky recognizes: the one on the server when it has a comic extension.
        var fileName: String {
            let fromPath = (Path.map { ($0 as NSString).lastPathComponent }) ?? ""
            if ComicFormat(fileExtension: (fromPath as NSString).pathExtension) != nil { return fromPath }
            return Name + ".cbz"
        }
    }

    struct Listing: Decodable { let Items: [Item] }

    /// Libraries that can't hold comics: not offered.
    static let hiddenCollectionTypes: Set<String> = ["movies", "tvshows", "music", "musicvideos", "livetv", "playlists", "photos"]

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()

    // MARK: - Browsing

    func listEntries(at url: URL, account: RemoteAccountEntity) async throws -> [RemoteEntry] {
        guard let base = Self.baseURL(of: account) else { throw RemoteBrowsingError.invalidResponse }
        let login = try await Self.login(account: account)
        let isRoot = !url.path.contains("/Items")
        let listURL: URL
        if isRoot {
            listURL = base.appendingPathComponent("Users/\(login.userID)/Views")
        } else {
            listURL = url
        }
        let data = try await Self.get(listURL, account: account)
        guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else { throw RemoteBrowsingError.parsingFailed }
        let entries = listing.Items.compactMap { item -> RemoteEntry? in
            if isRoot, let type = item.CollectionType, Self.hiddenCollectionTypes.contains(type) { return nil }
            if item.IsFolder ?? false {
                return RemoteEntry(title: item.Name, isContainer: true,
                                   url: Self.itemsURL(base: base, userID: login.userID, parentID: item.Id))
            }
            guard item.Type == "Book", ComicFormat(fileExtension: (item.fileName as NSString).pathExtension) != nil else { return nil }
            return RemoteEntry(title: item.fileName, isContainer: false,
                               url: base.appendingPathComponent("Items/\(item.Id)/Download"))
        }
        // Folders first, then the books in their natural order ("2" before "10").
        return entries.sorted {
            if $0.isContainer != $1.isContainer { return $0.isContainer }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    func download(_ entry: RemoteEntry, account: RemoteAccountEntity) async throws -> URL {
        var request = try await Self.request(entry.url, account: account)
        request.timeoutInterval = 300
        let (location, response) = try await Self.session.download(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 { throw RemoteBrowsingError.unauthorized }
            guard (200..<300).contains(http.statusCode) else { throw RemoteBrowsingError.invalidResponse }
        }
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let file = target.appendingPathComponent(entry.title)
        try FileManager.default.moveItem(at: location, to: file)
        return file
    }

    // MARK: - Reading progress

    /// The Jellyfin item id inside a `…/Items/<id>/Download` URL (how books are stored as
    /// `sourceRelativePath`).
    static func itemID(fromDownloadURL string: String) -> String? {
        guard let url = URL(string: string) else { return nil }
        let parts = url.pathComponents
        guard parts.count >= 3, parts.last == "Download", parts[parts.count - 3] == "Items" else { return nil }
        return parts[parts.count - 2]
    }

    /// Marks a book read on the server. Best effort, like Komga's progress.
    func markPlayed(itemID: String, account: RemoteAccountEntity) async {
        guard let base = Self.baseURL(of: account) else { return }
        do {
            let login = try await Self.login(account: account)
            var request = try await Self.request(base.appendingPathComponent("Users/\(login.userID)/PlayedItems/\(itemID)"), account: account)
            request.httpMethod = "POST"
            let (_, response) = try await Self.session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                AppLog.log("Jellyfin: stato letto non salvato (HTTP \(http.statusCode))")
            }
        } catch {
            AppLog.log("Jellyfin: stato letto non salvato (\(error.localizedDescription))")
        }
    }

    // MARK: - Session

    struct Session: Equatable {
        let token: String
        let userID: String
    }

    /// Tokens by account and credentials: a changed password signs in again.
    @MainActor private static var sessions: [String: Session] = [:]

    private static func sessionKey(_ account: RemoteAccountEntity) -> String {
        [account.id?.uuidString ?? "", account.serverURLString ?? "", account.username ?? "", account.password ?? ""]
            .joined(separator: "\u{1F}")
    }

    @MainActor
    static func login(account: RemoteAccountEntity, forceNew: Bool = false) async throws -> Session {
        let key = sessionKey(account)
        if !forceNew, let session = sessions[key] { return session }
        guard let base = baseURL(of: account) else { throw RemoteBrowsingError.invalidResponse }
        var request = URLRequest(url: base.appendingPathComponent("Users/AuthenticateByName"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(authorizationHeader(token: nil), forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "Username": account.username ?? "",
            "Pw": account.password ?? ""
        ])
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 401 || http.statusCode == 403 { throw RemoteBrowsingError.unauthorized }
            guard (200..<300).contains(http.statusCode) else { throw RemoteBrowsingError.invalidResponse }
        }
        guard let login = try? JSONDecoder().decode(Login.self, from: data) else { throw RemoteBrowsingError.parsingFailed }
        let result = Session(token: login.AccessToken, userID: login.User.Id)
        sessions[key] = result
        return result
    }

    /// Jellyfin's client header: who is asking, and with which token.
    static func authorizationHeader(token: String?) -> String {
        var fields = [
            "Client=\"Chunky\"",
            "Device=\"\(deviceName)\"",
            "DeviceId=\"\(deviceID)\"",
            "Version=\"\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")\""
        ]
        if let token { fields.append("Token=\"\(token)\"") }
        return "MediaBrowser " + fields.joined(separator: ", ")
    }

    private static var deviceName: String {
        #if os(macOS)
        "Mac"
        #elseif os(tvOS)
        "Apple TV"
        #else
        "iPhone"
        #endif
    }

    /// One id per installation, so the server lists Chunky as one device.
    private static var deviceID: String {
        let key = "jellyfinDeviceID"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let new = UUID().uuidString
        UserDefaults.standard.set(new, forKey: key)
        return new
    }

    @MainActor
    private static func request(_ url: URL, account: RemoteAccountEntity) async throws -> URLRequest {
        let login = try await login(account: account)
        var request = URLRequest(url: url)
        request.setValue(authorizationHeader(token: login.token), forHTTPHeaderField: "Authorization")
        return request
    }

    /// GET with the token; a refused token (expired, revoked) signs in again once.
    @MainActor
    private static func get(_ url: URL, account: RemoteAccountEntity) async throws -> Data {
        for attempt in 0..<2 {
            if attempt == 1 { _ = try await login(account: account, forceNew: true) }
            var request = try await request(url, account: account)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 401 || http.statusCode == 403 { continue }
                guard (200..<300).contains(http.statusCode) else { throw RemoteBrowsingError.invalidResponse }
            }
            return data
        }
        throw RemoteBrowsingError.unauthorized
    }

    // MARK: - URLs

    static func baseURL(of account: RemoteAccountEntity) -> URL? {
        guard let string = account.serverURLString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !string.isEmpty else { return nil }
        return baseURL(from: string)
    }

    /// The server's address as typed, without a trailing "/web/…" pasted from the browser.
    static func baseURL(from string: String) -> URL? {
        var trimmed = string
        if let range = trimmed.range(of: "/web") { trimmed = String(trimmed[..<range.lowerBound]) }
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        return URL(string: trimmed)
    }

    static func itemsURL(base: URL, userID: String, parentID: String) -> URL {
        var components = URLComponents(url: base.appendingPathComponent("Users/\(userID)/Items"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "ParentId", value: parentID),
            URLQueryItem(name: "Fields", value: "Path"),
            URLQueryItem(name: "SortBy", value: "SortName")
        ]
        return components?.url ?? base
    }
}

/// Marks Jellyfin books read on the server once they're finished in Chunky.
@MainActor
enum JellyfinProgressPush {
    private static var pushed: Set<NSManagedObjectID> = []

    static func requestPush(_ comic: ComicEntity) {
        guard comic.isFinished, !pushed.contains(comic.objectID),
              let accountID = comic.sourceAccountID,
              let source = comic.sourceRelativePath,
              let itemID = JellyfinClient.itemID(fromDownloadURL: source),
              let context = comic.managedObjectContext else { return }
        let request = RemoteAccountEntity.fetchRequest()
        request.predicate = NSPredicate(format: "id == %@", accountID as CVarArg)
        request.fetchLimit = 1
        guard let account = (try? context.fetch(request))?.first, account.kind == .jellyfin else { return }
        pushed.insert(comic.objectID)
        Task { @MainActor in
            await JellyfinClient().markPlayed(itemID: itemID, account: account)
        }
    }
}

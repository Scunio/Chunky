import Foundation

/// OneDrive, through Microsoft Graph: folders are listed by ID and comics downloaded by ID.
struct OneDriveClient: RemoteBrowsing {
    var api = CloudAPI()

    private static let host = "graph.microsoft.com"
    private static let drive = "https://graph.microsoft.com/v1.0/me/drive"

    private struct Page: Decodable {
        struct Item: Decodable {
            struct Facet: Decodable {}
            let id: String
            let name: String
            let folder: Facet?
            let file: Facet?
        }

        let value: [Item]
        let nextLink: String?

        enum CodingKeys: String, CodingKey {
            case value
            case nextLink = "@odata.nextLink"
        }
    }

    func listEntries(at url: URL, account: RemoteAccountEntity) async throws -> [RemoteEntry] {
        try await entries(at: url, connection: try await CloudConnection(account: account, provider: .onedrive))
    }

    func entries(at url: URL, connection: CloudConnection) async throws -> [RemoteEntry] {
        var next: URL? = Self.childrenURL(folderID: CloudProvider.itemID(in: url))
        var entries: [RemoteEntry] = []
        while let pageURL = next {
            let data = try await api.send(URLRequest(url: pageURL), connection: connection)
            guard let page = try? JSONDecoder().decode(Page.self, from: data) else { throw RemoteBrowsingError.parsingFailed }
            entries += page.value.compactMap(Self.entry)
            next = try page.nextLink.map(Self.nextPage)
        }
        return entries
    }

    static func childrenURL(folderID: String?) -> URL? {
        let folder = folderID.map { "items/\(escaped($0))" } ?? "root"
        return URL(string: "\(drive)/\(folder)/children?$select=id,name,folder,file&$top=200")
    }

    /// The token goes along with the next page's address: only Graph's own is followed.
    private static func nextPage(_ link: String) throws -> URL {
        guard let url = URL(string: link), url.scheme == "https", url.host == host else {
            throw RemoteBrowsingError.invalidResponse
        }
        return url
    }

    private static func escaped(_ id: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~!")
        return id.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    private static func entry(_ item: Page.Item) -> RemoteEntry? {
        if item.folder != nil {
            return CloudProvider.onedrive.folderURL(id: item.id).map { RemoteEntry(title: item.name, isContainer: true, url: $0) }
        }
        guard item.file != nil,
              remoteComicExtensions.contains((item.name as NSString).pathExtension.lowercased()) else { return nil }
        return CloudProvider.onedrive.fileURL(id: item.id).map { RemoteEntry(title: item.name, isContainer: false, url: $0) }
    }

    /// Where the file's bytes are: a short-lived address that needs no token.
    func contentURL(id: String, connection: CloudConnection) async throws -> URL {
        struct Item: Decodable {
            let downloadURL: String?
            enum CodingKeys: String, CodingKey { case downloadURL = "@microsoft.graph.downloadUrl" }
        }
        guard let url = URL(string: "\(Self.drive)/items/\(Self.escaped(id))") else { throw RemoteBrowsingError.invalidResponse }
        let data = try await api.send(URLRequest(url: url), connection: connection)
        guard let item = try? JSONDecoder().decode(Item.self, from: data),
              let content = item.downloadURL.flatMap(URL.init(string:)),
              content.scheme == "https" else { throw RemoteBrowsingError.parsingFailed }
        return content
    }

    func download(_ entry: RemoteEntry, account: RemoteAccountEntity) async throws -> URL {
        let connection = try await CloudConnection(account: account, provider: .onedrive)
        guard let id = CloudProvider.itemID(in: entry.url) else { throw RemoteBrowsingError.invalidResponse }
        // Not the item's `/content`: its redirect would carry the token to another host.
        let content = try await contentURL(id: id, connection: connection)
        return try await downloadFile(request: URLRequest(url: content), username: nil, password: nil,
                                      suggestedName: entry.title, forbidden: .downloadNotAllowed)
    }

    /// Whose drive it is (`GET /me/drive`, covered by `Files.Read`).
    static func owner(accessToken: String, transport: CloudTransport) async throws -> (id: String, name: String?) {
        struct Drive: Decodable {
            struct Owner: Decodable {
                struct User: Decodable {
                    let id: String?
                    let displayName: String?
                }
                let user: User?
            }
            let id: String
            let owner: Owner?
        }
        guard let url = URL(string: drive) else { throw RemoteBrowsingError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let drive = try? JSONDecoder().decode(Drive.self, from: data) else {
            throw RemoteBrowsingError.invalidResponse
        }
        return (drive.owner?.user?.id ?? drive.id, drive.owner?.user?.displayName)
    }
}

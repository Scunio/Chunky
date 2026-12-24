import Foundation

/// Dropbox, through its HTTP API: folders are listed by ID and comics downloaded by ID.
struct DropboxClient: RemoteBrowsing {
    var api = CloudAPI()

    private struct Listing: Decodable {
        struct Item: Decodable {
            let tag: String
            let id: String?
            let name: String
            let isDownloadable: Bool?

            enum CodingKeys: String, CodingKey {
                case tag = ".tag"
                case id, name
                case isDownloadable = "is_downloadable"
            }
        }

        let entries: [Item]
        let cursor: String
        let hasMore: Bool

        enum CodingKeys: String, CodingKey {
            case entries, cursor
            case hasMore = "has_more"
        }
    }

    func listEntries(at url: URL, account: RemoteAccountEntity) async throws -> [RemoteEntry] {
        try await entries(at: url, connection: try await CloudConnection(account: account, provider: .dropbox))
    }

    func entries(at url: URL, connection: CloudConnection) async throws -> [RemoteEntry] {
        // The root is the empty string, not "/".
        var listing = try await list("list_folder", ["path": CloudProvider.itemID(in: url) ?? ""], connection)
        var items = listing.entries
        while listing.hasMore {
            listing = try await list("list_folder/continue", ["cursor": listing.cursor], connection)
            items += listing.entries
        }
        return items.compactMap(Self.entry)
    }

    private static func entry(_ item: Listing.Item) -> RemoteEntry? {
        guard let id = item.id else { return nil }
        switch item.tag {
        case "folder":
            return CloudProvider.dropbox.folderURL(id: id).map { RemoteEntry(title: item.name, isContainer: true, url: $0) }
        case "file":
            guard item.isDownloadable != false,
                  remoteComicExtensions.contains((item.name as NSString).pathExtension.lowercased()) else { return nil }
            return CloudProvider.dropbox.fileURL(id: id).map { RemoteEntry(title: item.name, isContainer: false, url: $0) }
        default:
            return nil
        }
    }

    private func list(_ method: String, _ arguments: [String: String], _ connection: CloudConnection) async throws -> Listing {
        guard let url = URL(string: "https://api.dropboxapi.com/2/files/\(method)") else { throw RemoteBrowsingError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: arguments)
        let data = try await api.send(request, connection: connection)
        guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else { throw RemoteBrowsingError.parsingFailed }
        return listing
    }

    /// A content download takes its arguments in a header, which must be plain ASCII. It's a GET:
    /// with a POST, URLSession would add a form `Content-Type` that Dropbox refuses.
    static func downloadRequest(id: String, token: String) -> URLRequest? {
        guard let url = URL(string: "https://content.dropboxapi.com/2/files/download"),
              let data = try? JSONSerialization.data(withJSONObject: ["path": id]) else { return nil }
        var argument = ""
        for unit in String(decoding: data, as: UTF8.self).utf16 {
            if unit < 0x7F {
                argument.unicodeScalars.append(UnicodeScalar(UInt8(unit)))
            } else {
                argument += String(format: "\\u%04x", unit)
            }
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(argument, forHTTPHeaderField: "Dropbox-API-Arg")
        return request
    }

    func download(_ entry: RemoteEntry, account: RemoteAccountEntity) async throws -> URL {
        let connection = try await CloudConnection(account: account, provider: .dropbox)
        guard let id = CloudProvider.itemID(in: entry.url) else { throw RemoteBrowsingError.invalidResponse }
        return try await api.withToken(connection: connection) { token in
            guard let request = Self.downloadRequest(id: id, token: token) else { throw RemoteBrowsingError.invalidResponse }
            return try await downloadFile(request: request, username: nil, password: nil,
                                          suggestedName: entry.title, forbidden: .downloadNotAllowed)
        }
    }
}

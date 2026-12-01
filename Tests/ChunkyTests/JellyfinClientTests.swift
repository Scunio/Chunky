import CoreData
import Foundation
import Testing

/// Jellyfin: addresses, ids and file names, offline.
struct JellyfinClientTests {
    @Test func baseURLDropsTheWebPath() {
        #expect(JellyfinClient.baseURL(from: "http://nas:8096/web/index.html#!/home")?.absoluteString == "http://nas:8096")
        #expect(JellyfinClient.baseURL(from: "https://jf.example.com/")?.absoluteString == "https://jf.example.com")
    }

    @Test func itemIDFromDownloadURL() {
        #expect(JellyfinClient.itemID(fromDownloadURL: "http://nas:8096/Items/abc123/Download") == "abc123")
        #expect(JellyfinClient.itemID(fromDownloadURL: "http://nas:8096/Items/abc123") == nil)
        #expect(JellyfinClient.itemID(fromDownloadURL: "http://nas:8096/api/v1/books/x/file") == nil)
    }

    @Test func fileNameKeepsTheServerExtension() {
        let cbr = JellyfinClient.Item(Id: "1", Name: "Tex 1", IsFolder: false, Type: "Book", Path: "/books/Tex/Tex 001.cbr", CollectionType: nil)
        #expect(cbr.fileName == "Tex 001.cbr")
        let unknown = JellyfinClient.Item(Id: "2", Name: "Tex 2", IsFolder: false, Type: "Book", Path: nil, CollectionType: nil)
        #expect(unknown.fileName == "Tex 2.cbz")
    }

    @Test func authorizationHeaderCarriesTheToken() {
        #expect(JellyfinClient.authorizationHeader(token: nil).hasPrefix("MediaBrowser Client=\"Chunky\""))
        #expect(JellyfinClient.authorizationHeader(token: "t0k").contains("Token=\"t0k\""))
    }
}

/// Integration against a real Jellyfin, skipped in CI (like `KomgaRealServerTests`).
///
/// Locally, with a Jellyfin in Docker that has a "books" library with a folder of CBZs:
/// ```
/// TEST_RUNNER_JELLYFIN_TEST_URL=http://localhost:28096 TEST_RUNNER_JELLYFIN_TEST_USER=… \
/// TEST_RUNNER_JELLYFIN_TEST_PASS=… xcodebuild test -project Chunky.xcodeproj \
///   -scheme Chunky_macOS -destination "platform=macOS" -only-testing:ChunkyTests_macOS/JellyfinRealServerTests
/// ```
@Suite("Jellyfin contro server reale", .serialized)
@MainActor
struct JellyfinRealServerTests {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    @Test("Librerie, cartelle, download e letto")
    func browseDownloadAndMarkRead() async throws {
        guard let url = env["JELLYFIN_TEST_URL"], !url.isEmpty else { return } // skip in CI
        let user = env["JELLYFIN_TEST_USER"] ?? ""
        let pass = env["JELLYFIN_TEST_PASS"] ?? ""
        let previous = KeychainStore.backend
        KeychainStore.backend = FakeKeychain()
        defer { KeychainStore.backend = previous }

        let context = try TestStore.makeContext()
        let account = RemoteAccountEntity.create(
            kind: .jellyfin, name: "Jellyfin", serverURLString: url,
            username: user, password: pass, in: context
        )
        let client = JellyfinClient()
        let root = try #require(account.serverURL)

        // Library → folder → books, depth-first until a comic turns up.
        var level = try await client.listEntries(at: root, account: account)
        var book: RemoteEntry?
        for _ in 0..<4 {
            if let found = level.first(where: { !$0.isContainer }) { book = found; break }
            let folders = level.filter { $0.isContainer }
            let folder = try #require(folders.first, "nessuna cartella né libro")
            level = try await client.listEntries(at: folder.url, account: account)
        }
        let entry = try #require(book, "nessun fumetto sul server")
        let file = try await client.download(entry, account: account)
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let format = try #require(ComicFormat(fileExtension: file.pathExtension))
        let provider = try ComicPageProviderFactory.makeProvider(for: file, format: format)
        #expect(provider.pageCount > 0)

        let itemID = try #require(JellyfinClient.itemID(fromDownloadURL: entry.url.absoluteString))
        await client.markPlayed(itemID: itemID, account: account)
        let session = try await JellyfinClient.login(account: account)
        var request = URLRequest(url: try #require(URL(string: "\(url)/Users/\(session.userID)/Items/\(itemID)")))
        request.setValue(JellyfinClient.authorizationHeader(token: session.token), forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let userData = json["UserData"] as? [String: Any]
        #expect(userData?["Played"] as? Bool == true, "letto non registrato: \(String(describing: userData))")
    }

    @Test("Password sbagliata rifiutata")
    func wrongPasswordIsRefused() async throws {
        guard let url = env["JELLYFIN_TEST_URL"], !url.isEmpty else { return }
        let previous = KeychainStore.backend
        KeychainStore.backend = FakeKeychain()
        defer { KeychainStore.backend = previous }
        let context = try TestStore.makeContext()
        let account = RemoteAccountEntity.create(
            kind: .jellyfin, name: "Jellyfin", serverURLString: url,
            username: env["JELLYFIN_TEST_USER"] ?? "", password: "sbagliata", in: context
        )
        let root = try #require(account.serverURL)
        await #expect(throws: RemoteBrowsingError.self) {
            _ = try await JellyfinClient().listEntries(at: root, account: account)
        }
    }
}

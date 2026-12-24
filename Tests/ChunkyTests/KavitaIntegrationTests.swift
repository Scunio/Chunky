import CoreData
import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// Integrazione contro un Kavita vero, skippata in CI (come `KomgaRealServerTests`).
///
/// Uso locale, con un Kavita che ha almeno una serie con un CBZ di 3 pagine o più e un utente
/// con il ruolo Download:
/// ```
/// TEST_RUNNER_KAVITA_TEST_URL=http://localhost:5000 TEST_RUNNER_KAVITA_TEST_KEY=… \
/// xcodebuild test -project Chunky.xcodeproj -scheme Chunky_macOS -destination "platform=macOS" \
///   -only-testing:ChunkyTests_macOS/KavitaRealServerTests
/// ```
@Suite("Kavita contro server reale", .serialized)
struct KavitaRealServerTests {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    @Test("Librerie, serie, download e avanzamento contato da 0")
    func browseDownloadAndSyncProgress() async throws {
        guard let url = env["KAVITA_TEST_URL"], !url.isEmpty else { return } // skip in CI
        let previous = KeychainStore.backend
        KeychainStore.backend = FakeKeychain()
        defer { KeychainStore.backend = previous }

        let context = try TestStore.makeContext()
        let account = RemoteAccountEntity.create(
            kind: .kavita, name: "Kavita", serverURLString: url,
            username: nil, password: env["KAVITA_TEST_KEY"] ?? "", in: context
        )
        let client = KavitaClient()
        let connection = try await KavitaClient.connection(of: account)
        let user = try await client.signIn(connection)
        #expect(!user.username.isEmpty)

        let libraries = try await client.listEntries(at: connection.base, account: account)
        var found: RemoteEntry?
        for library in libraries where found == nil {
            for series in try await client.listEntries(at: library.url, account: account) where found == nil {
                let files = try await client.listEntries(at: series.url, account: account)
                found = files.first { ComicFormat(fileExtension: ($0.title as NSString).pathExtension) == .cbz }
            }
        }
        let book = try #require(found, "nessun CBZ sul server")

        let file = try await client.download(book, account: account)
        defer { try? FileManager.default.removeItem(at: file) }
        let provider = try CBZPageProvider(fileURL: file)
        #expect(provider.pageCount >= 3, "serve un CBZ di almeno 3 pagine")

        let chapterID = try #require(KavitaClient.chapterID(fromDownloadURL: book.url.absoluteString))
        // The second page: Kavita ignores page 0 on a chapter never read.
        await client.pushProgress(chapterID: chapterID, page: 1, pageCount: provider.pageCount, connection: connection)
        #expect(try await savedPage(of: chapterID, connection: connection) == 1)

        await client.pushProgress(chapterID: chapterID, page: provider.pageCount - 1, pageCount: provider.pageCount, connection: connection)
        #expect(try await savedPage(of: chapterID, connection: connection) == provider.pageCount)
    }

    @Test("Chiave sbagliata: errore credenziali")
    func wrongKey() async throws {
        guard let url = env["KAVITA_TEST_URL"], !url.isEmpty else { return }
        let base = try #require(KavitaClient.baseURL(from: url))
        let connection = KavitaClient.Connection(base: base, apiKey: "sbagliata")
        await #expect(throws: RemoteBrowsingError.self) {
            _ = try await KavitaClient().entries(at: base, connection: connection)
        }
    }

    private func savedPage(of chapterID: Int, connection: KavitaClient.Connection) async throws -> Int? {
        let url = try #require(URL(string: "\(connection.base.absoluteString)/api/Reader/get-progress?chapterId=\(chapterID)"))
        var request = URLRequest(url: url)
        request.setValue(connection.apiKey, forHTTPHeaderField: "x-api-key")
        let (data, _) = try await URLSession.shared.data(for: request)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return json["pageNum"] as? Int
    }
}

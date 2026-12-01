import CoreData
import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// Integrazione contro un Komga vero, skippata in CI (come `SMBRealServerTests`).
///
/// Uso locale, con un Komga in Docker che ha almeno una serie con un CBZ:
/// ```
/// TEST_RUNNER_KOMGA_TEST_URL=http://localhost:25600 TEST_RUNNER_KOMGA_TEST_USER=… \
/// TEST_RUNNER_KOMGA_TEST_PASS=… xcodebuild test -project Chunky.xcodeproj \
///   -scheme Chunky_macOS -destination "platform=macOS" -only-testing:ChunkyTests_macOS/KomgaRealServerTests
/// ```
@Suite("Komga contro server reale", .serialized)
struct KomgaRealServerTests {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    @Test("Serie, libri, download e avanzamento")
    func browseDownloadAndSyncProgress() async throws {
        guard let url = env["KOMGA_TEST_URL"], !url.isEmpty else { return } // skip in CI
        let user = env["KOMGA_TEST_USER"] ?? ""
        let pass = env["KOMGA_TEST_PASS"] ?? ""
        let previous = KeychainStore.backend
        KeychainStore.backend = FakeKeychain()
        defer { KeychainStore.backend = previous }

        let context = try TestStore.makeContext()
        let account = RemoteAccountEntity.create(
            kind: .komga, name: "Komga", serverURLString: url,
            username: user, password: pass, in: context
        )
        let client = KomgaClient()
        let root = try #require(account.serverURL)

        let series = try await client.listEntries(at: root, account: account)
        let first = try #require(series.first, "nessuna serie sul server")
        #expect(first.isContainer)

        let books = try await client.listEntries(at: first.url, account: account)
        let book = try #require(books.first(where: { ComicFormat(fileExtension: ($0.title as NSString).pathExtension) == .cbz }),
                                "nessun CBZ nella serie \(first.title): \(books.map(\.title))")

        let file = try await client.download(book, account: account)
        defer { try? FileManager.default.removeItem(at: file) }
        let provider = try CBZPageProvider(fileURL: file)
        #expect(provider.pageCount > 0)

        let bookID = try #require(KomgaClient.bookID(fromFileURL: book.url.absoluteString))
        await client.pushProgress(bookID: bookID, page: 0, pageCount: provider.pageCount + 1, account: account)

        var request = URLRequest(url: try #require(URL(string: "\(url)/api/v1/books/\(bookID)")))
        let credentials = Data("\(user):\(pass)".utf8).base64EncodedString()
        request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: request)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let progress = json["readProgress"] as? [String: Any]
        #expect(progress?["page"] as? Int == 1, "avanzamento non registrato: \(String(describing: progress))")
    }

    @Test("Password sbagliata: errore credenziali")
    func wrongPassword() async throws {
        guard let url = env["KOMGA_TEST_URL"], !url.isEmpty else { return }
        let previous = KeychainStore.backend
        KeychainStore.backend = FakeKeychain()
        defer { KeychainStore.backend = previous }
        let context = try TestStore.makeContext()
        let account = RemoteAccountEntity.create(
            kind: .komga, name: "Komga", serverURLString: url,
            username: env["KOMGA_TEST_USER"] ?? "x", password: "sbagliata", in: context
        )
        await #expect(throws: RemoteBrowsingError.self) {
            _ = try await KomgaClient().listEntries(at: try #require(account.serverURL), account: account)
        }
    }
}

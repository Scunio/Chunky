import CoreData
import Foundation
import Testing
import ZIPFoundation
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// Un Kavita finto: ogni test usa un suo host, così possono girare insieme.
private final class FakeKavita: URLProtocol {
    struct Call {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data?

        var json: [String: Any] {
            body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
    }

    final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [Call] = []
        let answer: @Sendable (Call) -> (Int, String)

        init(answer: @escaping @Sendable (Call) -> (Int, String)) { self.answer = answer }

        var calls: [Call] { lock.withLock { recorded } }
        func record(_ call: Call) { lock.withLock { recorded.append(call) } }
    }

    nonisolated(unsafe) private static var servers: [String: Server] = [:]
    private static let lock = NSLock()

    static func client(host: String, answer: @escaping @Sendable (Call) -> (Int, String)) throws -> (KavitaClient, KavitaClient.Connection, Server) {
        let server = Server(answer: answer)
        lock.withLock { servers[host] = server }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeKavita.self]
        let base = try #require(URL(string: "http://\(host):5000"))
        return (KavitaClient(session: URLSession(configuration: configuration)), .init(base: base, apiKey: "chiave"), server)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let host = url.host,
              let server = Self.lock.withLock({ Self.servers[host] }) else { return }
        // URLSession passes a POST body to protocols as a stream.
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            stream.open()
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
            body = data
        }
        let call = Call(method: request.httpMethod ?? "GET", url: url, headers: request.allHTTPHeaderFields ?? [:], body: body)
        server.record(call)
        let (status, text) = server.answer(call)
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Kavita: risposte JSON, indirizzi, autenticazione e avanzamento inviato.
struct KavitaClientTests {
    @Test("Le librerie di libri segnano i loro EPUB, e Apple TV non li elenca", arguments: [2, 4])
    func bookLibraries(type: Int) async throws {
        var (client, connection, _) = try FakeKavita.client(host: "libri\(type).test") { call in
            if call.url.path == "/api/Library/libraries" {
                return (200, #"[{"id":1,"name":"Romanzi","type":\#(type)},{"id":2,"name":"Manga","type":0}]"#)
            }
            if call.url.path == "/api/Series/v2" {
                return (200, #"[{"id":7,"name":"Saga","libraryId":1},{"id":8,"name":"Altra","libraryId":2}]"#)
            }
            return (200, #"[{"id":1,"chapters":[{"id":10,"files":[{"filePath":"/b/Uno.epub","format":3}]},{"id":11,"files":[{"filePath":"/b/Due.pdf","format":4}]}]}]"#)
        }
        func files(_ client: KavitaClient, library: Int) async throws -> [RemoteEntry] {
            let libraries = try await client.entries(at: connection.base, connection: connection)
            let series = try await client.entries(at: libraries[library].url, connection: connection)
            return try await client.entries(at: try #require(series.first).url, connection: connection)
        }

        client.platform = .iOS
        let books = try await files(client, library: 0)
        #expect(books.map(\.title) == ["Uno.epub", "Due.pdf"])
        #expect(books.map(\.isTextBook) == [true, false])
        #expect(books.first?.url.absoluteString == "http://libri\(type).test:5000/api/Download/chapter?chapterId=10")

        let comics = try await files(client, library: 1)
        #expect(comics.map(\.isTextBook) == [false, false])

        var television = client
        television.platform = .tvOS
        #expect(try await files(television, library: 0).map(\.title) == ["Due.pdf"])
        #expect(try await files(television, library: 1).map(\.title) == ["Uno.epub", "Due.pdf"])
    }

    @Test func aTextBookSendsTheShareReadNotThePosition() {
        #expect(KavitaClient.pageNumber(page: 87, pageCount: 400, serverPages: 20, isTextBook: true) == 4)
        #expect(KavitaClient.pageNumber(page: 399, pageCount: 400, serverPages: 20, isTextBook: true) == 20)
        #expect(KavitaClient.pageNumber(page: 398, pageCount: 400, serverPages: 20, isTextBook: true) == 19)
    }

    @Test func librariesThenTheirSeriesAcrossPages() async throws {
        // A first page full of another library's series must not end the listing.
        let other = (0..<KavitaClient.pageSize).map { #"{"id":\#($0),"name":"Altro","libraryId":2}"# }
        let firstPage = "[" + other.joined(separator: ",") + "]"
        let (client, connection, server) = try FakeKavita.client(host: "serie.test") { call in
            if call.url.path == "/api/Library/libraries" { return (200, #"[{"id":1,"name":"Fumetti"}]"#) }
            if call.url.query?.contains("PageNumber=1&") == true { return (200, firstPage) }
            return (200, #"[{"id":900,"name":"Dylan Dog","libraryId":1},{"id":901,"name":" ","originalName":"Tex","libraryId":1}]"#)
        }

        let libraries = try await client.entries(at: connection.base, connection: connection)
        #expect(libraries.map(\.title) == ["Fumetti"])
        #expect(libraries.first?.isContainer == true)
        #expect(libraries.first?.url.absoluteString == "http://serie.test:5000/api/Series/v2?libraryId=1")

        let series = try await client.entries(at: try #require(libraries.first).url, connection: connection)
        #expect(series.map(\.title) == ["Dylan Dog", "Tex"])
        #expect(series.first?.url.absoluteString == "http://serie.test:5000/api/Series/volumes?seriesId=900&name=Dylan%20Dog")

        let posts = server.calls.filter { $0.method == "POST" }
        #expect(posts.count == 2)
        #expect(posts.first?.headers["x-api-key"] == "chiave")
        #expect(posts.first?.json["combination"] as? Int == 1)
        #expect((posts.first?.json["statements"] as? [Any])?.isEmpty == true)
        #expect((posts.first?.json["sortOptions"] as? [String: Any])?["sortField"] as? Int == 1)
    }

    @Test func seriesFilesAreFlatInServerOrderAndNamed() async throws {
        let json = #"""
        [{"id":1,"minNumber":-100000,"chapters":[
            {"id":12,"minNumber":12,"files":[{"filePath":"C:\\comics\\Tex\\Tex c12.cbr","format":1}]},
            {"id":13,"minNumber":13,"files":[{"filePath":"/c/Tex/13a.cbz","format":1},{"filePath":"/c/Tex/13b.cbz","format":1}]},
            {"id":14,"minNumber":14,"files":[{"filePath":"/c/Tex/14/001.jpg","format":0}]},
            {"id":15,"minNumber":15,"files":[]},
            {"id":16,"minNumber":16,"files":[{"filePath":"/c/Tex/note.txt","format":2}]}
         ]},
         {"id":2,"minNumber":2,"chapters":[
            {"id":2,"minNumber":-100000,"files":[{"filePath":"/c/Tex/v2/001.png","format":0},{"filePath":"/c/Tex/v2/002.png","format":0}]},
            {"id":3,"minNumber":-100000,"files":[{"filePath":"/c/Tex/Tex v3.pdf","format":4}]}
         ]}]
        """#
        let (client, connection, _) = try FakeKavita.client(host: "file.test") { _ in (200, json) }
        let url = try #require(URL(string: "http://file.test:5000/api/Series/volumes?seriesId=7&name=Tex"))
        let files = try await client.entries(at: url, connection: connection)
        #expect(files.map(\.title) == ["Tex c12.cbr", "Tex c13.cbz", "Tex c14.cbz", "Tex v2.cbz", "Tex v3.pdf"])
        #expect(files.allSatisfy { !$0.isContainer })
        #expect(files.map { KavitaClient.chapterID(fromDownloadURL: $0.url.absoluteString) } == [12, 13, 14, 2, 3])
        #expect(files.first?.url.absoluteString == "http://file.test:5000/api/Download/chapter?chapterId=12")
    }

    /// A zip holding the given files.
    private func zip(_ files: [(String, Data)], named name: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let archive = try Archive(url: url, accessMode: .create, pathEncoding: nil)
        for (path, data) in files {
            let source = folder.appendingPathComponent(UUID().uuidString)
            try data.write(to: source)
            try archive.addEntry(with: path, fileURL: source)
        }
        return url
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @Test func aChapterZippedAsSeveralArchivesBecomesOneComic() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try zip([("b.jpg", Data("2".utf8)), ("a.jpg", Data("1".utf8))], named: "one", in: folder)
        let second = try zip([("a.jpg", Data("3".utf8))], named: "two", in: folder)
        // As the server builds it, with "part 10" after "part 2".
        let chapter = try zip(
            [("part 10.cbz", try Data(contentsOf: second)), ("part 2.cbz", try Data(contentsOf: first))],
            named: "chapter.cbz", in: folder
        )

        try KavitaClient.mergeNestedArchives(in: chapter)

        let provider = try CBZPageProvider(fileURL: chapter)
        #expect(provider.pageCount == 3)
        let pages = try (0..<provider.pageCount).map { try provider.rawData(atPage: $0) }
        #expect(pages == [Data("1".utf8), Data("2".utf8), Data("3".utf8)])
    }

    @Test func aPartThatCannotBeMergedIsAnError() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let chapter = try zip([("a.cbr", Data("Rar!".utf8)), ("b.cbr", Data("Rar!".utf8))], named: "chapter.cbz", in: folder)
        #expect(throws: RemoteBrowsingError.unreadableChapter) {
            try KavitaClient.mergeNestedArchives(in: chapter)
        }
    }

    @Test func aChapterWithPagesIsLeftAlone() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let chapter = try zip([("v2/001.png", Data("1".utf8))], named: "chapter.cbz", in: folder)
        let before = try Data(contentsOf: chapter)
        try KavitaClient.mergeNestedArchives(in: chapter)
        #expect(try Data(contentsOf: chapter) == before)
    }

    @Test func aRefusedKeyIsExchangedForAToken() async throws {
        let (client, connection, server) = try FakeKavita.client(host: "vecchio.test") { call in
            if call.url.path == "/api/Plugin/authenticate" { return (200, #"{"username":"lori","token":"T1"}"#) }
            return call.headers["Authorization"] == "Bearer T1" ? (200, "[]") : (401, "")
        }
        #expect(try await client.entries(at: connection.base, connection: connection).isEmpty)
        #expect(try await client.entries(at: connection.base, connection: connection).isEmpty)

        let calls = server.calls
        // Key, sign in, token; then the token at once.
        #expect(calls.map(\.url.path) == ["/api/Library/libraries", "/api/Plugin/authenticate", "/api/Library/libraries", "/api/Library/libraries"])
        #expect(calls[1].method == "POST")
        #expect(calls[1].url.query == "apiKey=chiave&pluginName=Chunky")
    }

    @Test func aWrongKeyIsACredentialsError() async throws {
        let (client, connection, _) = try FakeKavita.client(host: "sbagliata.test") { _ in (401, "") }
        await #expect(throws: RemoteBrowsingError.unauthorized) {
            _ = try await client.entries(at: connection.base, connection: connection)
        }
    }

    @Test func theKeyIsEncodedInTheSignInAddress() throws {
        let base = try #require(URL(string: "http://nas:5000/kavita"))
        let url = KavitaClient.authenticationURL(.init(base: base, apiKey: "a+b/c=&d"))
        #expect(url.absoluteString == "http://nas:5000/kavita/api/Plugin/authenticate?apiKey=a%2Bb%2Fc%3D%26d&pluginName=Chunky")
    }

    @Test func addressIsCutWhereTheAPIStarts() {
        #expect(KavitaClient.baseURL(from: " http://nas:5000/ ")?.absoluteString == "http://nas:5000")
        #expect(KavitaClient.baseURL(from: "https://example.com/kavita//")?.absoluteString == "https://example.com/kavita")
        #expect(KavitaClient.baseURL(from: "http://nas:5000/api/opds/segreta")?.absoluteString == "http://nas:5000")
        #expect(KavitaClient.baseURL(from: "https://api.example.com/api")?.absoluteString == "https://api.example.com")
        #expect(KavitaClient.baseURL(from: "https://api/kavita")?.absoluteString == "https://api/kavita")
        #expect(KavitaClient.baseURL(from: "nas:5000") == nil)
        #expect(KavitaClient.baseURL(from: "") == nil)
    }

    @Test func chapterIDOnlyFromADownloadAddress() {
        #expect(KavitaClient.chapterID(fromDownloadURL: "http://nas/kavita/api/Download/chapter?chapterId=42") == 42)
        #expect(KavitaClient.chapterID(fromDownloadURL: "http://nas/api/v1/books/1/file") == nil)
        #expect(KavitaClient.chapterID(fromDownloadURL: "smb://nas/share/chapter?chapterId=1") == nil)
    }

    @Test func pagesCountFromZeroAndTheLastOneCompletes() {
        #expect(KavitaClient.pageNumber(page: 0, pageCount: 20, serverPages: 20) == 0)
        #expect(KavitaClient.pageNumber(page: 4, pageCount: 20, serverPages: 20) == 4)
        #expect(KavitaClient.pageNumber(page: 19, pageCount: 20, serverPages: 20) == 20)
        // The server's count wins on completion, and isn't reached early.
        #expect(KavitaClient.pageNumber(page: 19, pageCount: 20, serverPages: 22) == 22)
        #expect(KavitaClient.pageNumber(page: 18, pageCount: 30, serverPages: 10) == 9)
        #expect(KavitaClient.pageNumber(page: 3, pageCount: 0, serverPages: 0) == 3)
    }

    @Test func progressAsksForTheChapterOnceAndSendsEveryRequiredField() async throws {
        let (client, connection, server) = try FakeKavita.client(host: "avanzamento.test") { call in
            call.url.path == "/api/Reader/chapter-info"
                ? (200, #"{"volumeId":3,"seriesId":7,"libraryId":1,"pages":20}"#)
                : (200, "")
        }
        await client.pushProgress(chapterID: 42, page: 4, pageCount: 20, connection: connection)
        await client.pushProgress(chapterID: 42, page: 19, pageCount: 20, connection: connection)

        let calls = server.calls
        #expect(calls.map(\.url.path) == ["/api/Reader/chapter-info", "/api/Reader/progress", "/api/Reader/progress"])
        #expect(calls.first?.url.query == "chapterId=42")
        let body = try #require(calls.dropFirst().first?.json)
        #expect(body["volumeId"] as? Int == 3)
        #expect(body["seriesId"] as? Int == 7)
        #expect(body["libraryId"] as? Int == 1)
        #expect(body["chapterId"] as? Int == 42)
        #expect(body["pageNum"] as? Int == 4)
        #expect((body["lastModifiedUtc"] as? String)?.hasSuffix("Z") == true)
        #expect(calls.last?.json["pageNum"] as? Int == 20)
    }
}

/// Kavita come tipo di account: elenchi, chiave di sync, chiave da chiedere su un altro dispositivo.
struct KavitaAccountTests {
    private func account(username: String?, in context: NSManagedObjectContext) -> RemoteAccountEntity {
        RemoteAccountEntity.create(
            kind: .kavita, name: "Kavita", serverURLString: "http://NAS.local:5000",
            username: username, password: nil, in: context
        )
    }

    @Test func everyKindCanBeAddedAndHasItsTexts() {
        // The folder has no "add" button on tvOS.
        // The cloud drives are offered only with an ID, which the test bundle hasn't.
        let offered = RemoteAccountKind.allCases.filter { $0.cloudProvider == nil }.filter { kind in
            #if os(tvOS)
            kind != .folder
            #else
            true
            #endif
        }
        #expect(Set(RemoteAccountKind.addOrder) == Set(offered))
        #expect(RemoteAccountKind.addOrder.count == offered.count)
        for kind in RemoteAccountKind.allCases {
            #expect(!kind.label.isEmpty)
            #expect(!kind.addSubtitle.isEmpty)
            #expect(!kind.systemImage.isEmpty)
        }
        #expect(Set(RemoteAccountKind.allCases.map(\.systemImage)).count == RemoteAccountKind.allCases.count)
        #expect(RemoteAccountKind(rawValue: "kavita") == .kavita)
        #expect(RemoteBrowsingFactory.makeBrowser(for: .kavita) is KavitaClient)
    }

    @Test func syncKeyCarriesKindServerAndUser() throws {
        let context = try TestStore.makeContext()
        let descriptor = try #require(RemoteProgressSyncKey.descriptor(for: account(username: "Lori", in: context)))
        #expect(RemoteProgressSyncKey.accountSyncKey(for: descriptor) == "kavita/nas.local/5000/lori")
        #expect(RemoteProgressSyncKey.serverPath(
            rootAbsoluteString: "http://NAS.local:5000",
            sourceAbsoluteString: "http://nas.local:5000/api/Download/chapter?chapterId=4"
        ) == "/api/Download/chapter?chapterId=4")
    }

    @Test func chapterAddressesAreNotFolders() {
        #expect(LibrarySources.remoteFolder(
            sourceAbsoluteString: "http://nas:5000/api/Download/chapter?chapterId=4",
            rootAbsoluteString: "http://nas:5000"
        ) == "")
    }

    @Test func anAccountSyncedWithoutItsKeyAsksForIt() throws {
        let context = try TestStore.makeContext()
        let synced = account(username: "lori", in: context)
        #expect(!synced.needsPasswordOnThisDevice) // made here
        let id = try #require(synced.id)
        UserDefaults.standard.removeObject(forKey: "remoteAccountConfiguredOnThisDevice_" + id.uuidString)
        #expect(synced.needsPasswordOnThisDevice)
    }
}

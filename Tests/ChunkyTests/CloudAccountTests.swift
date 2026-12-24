import CoreData
import Foundation
import Testing

/// Stands in for the network: records the requests and answers them.
private final class FakeCloud: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let answer: @Sendable (URLRequest, Int) throws -> (Int, String, [String: String])

    init(answer: @escaping @Sendable (URLRequest, Int) throws -> (Int, String, [String: String])) {
        self.answer = answer
    }

    var requests: [URLRequest] { lock.withLock { recorded } }

    var transport: CloudTransport {
        { [self] request in
            let index = lock.withLock {
                recorded.append(request)
                return recorded.count - 1
            }
            let (status, body, headers) = try answer(request, index)
            guard let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)
            else { throw URLError(.badServerResponse) }
            return (Data(body.utf8), response)
        }
    }
}

private final class MemoryTokens: CloudTokenStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [UUID: String]

    init(_ tokens: [UUID: String]) { self.tokens = tokens }

    func refreshToken(accountID: UUID) -> String? { lock.withLock { tokens[accountID] } }

    func save(refreshToken: String, accountID: UUID) -> Bool {
        lock.withLock { tokens[accountID] = refreshToken }
        return true
    }

    func remove(_ accountID: UUID) { lock.withLock { tokens[accountID] = nil } }
}

private func body(_ request: URLRequest) -> String {
    String(decoding: request.httpBody ?? Data(), as: UTF8.self)
}

private func isTokenCall(_ request: URLRequest) -> Bool {
    request.url?.path.hasSuffix("/token") == true
}

private func tokens(_ access: String, refresh: String? = nil) -> (Int, String, [String: String]) {
    let extra = refresh.map { #","refresh_token":"\#($0)""# } ?? ""
    return (200, #"{"access_token":"\#(access)","expires_in":3600\#(extra)}"#, [:])
}

private struct Setup {
    let connection: CloudConnection
    let store: MemoryTokens
    let cloud: FakeCloud
    let session: CloudSession
    var api: CloudAPI { CloudAPI(session: session, transport: cloud.transport, sleep: { _ in }) }

    init(_ provider: CloudProvider,
         now: @escaping @Sendable () -> Date = { Date() },
         answer: @escaping @Sendable (URLRequest, Int) throws -> (Int, String, [String: String])) {
        let connection = CloudConnection(accountID: UUID(), provider: provider, clientID: "id-pubblico")
        let store = MemoryTokens([connection.accountID: "rinnovo"])
        let cloud = FakeCloud(answer: answer)
        self.connection = connection
        self.store = store
        self.cloud = cloud
        session = CloudSession(store: store, transport: cloud.transport, now: now)
    }
}

struct CloudSignInTests {
    /// The example of RFC 7636, appendix B.
    @Test func challengeMatchesTheRFC() {
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(pkce.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func verifiersAreRandomAndWellFormed() {
        let verifier = PKCE().verifier
        #expect(verifier.count == 43)
        #expect(verifier.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-._~".contains($0)) })
        #expect(PKCE().verifier != verifier)
    }

    private func query(_ request: OAuthRequest) -> [String: String] {
        let items = URLComponents(url: request.authorizeURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    @Test func signInPagesAskForReadOnlyAccessWithPKCE() throws {
        let pkce = PKCE()
        let dropbox = try #require(CloudProvider.dropbox.signInRequest(clientID: "chiave", pkce: pkce, state: "s"))
        #expect(dropbox.authorizeURL.host == "www.dropbox.com")
        #expect(query(dropbox)["scope"] == "files.metadata.read files.content.read")
        #expect(query(dropbox)["token_access_type"] == "offline")
        #expect(query(dropbox)["redirect_uri"] == "chunky://oauth/dropbox")
        let oneDrive = try #require(CloudProvider.onedrive.signInRequest(clientID: "id", pkce: pkce, state: "s"))
        #expect(query(oneDrive)["scope"] == "Files.Read offline_access")
        #expect(query(oneDrive)["redirect_uri"] == "chunky://oauth/onedrive")
        for request in [dropbox, oneDrive] {
            #expect(request.requiresState)
            #expect(query(request)["response_type"] == "code")
            #expect(query(request)["code_challenge"] == pkce.challenge)
            #expect(query(request)["code_challenge_method"] == "S256")
            #expect(query(request)["client_secret"] == nil)
        }
    }

    @Test func formBodiesEscapeEverythingReserved() {
        let data = OAuthTokenRequest.body([("code", "a+b/c=d&e f"), ("x", "-._~")])
        #expect(String(decoding: data, as: UTF8.self) == "code=a%2Bb%2Fc%3Dd%26e%20f&x=-._~")
    }

    @Test func dropboxTakesTheAccountFromTheTokenAnswer() async throws {
        let cloud = FakeCloud { _, _ in (200, #"{"access_token":"a","refresh_token":"r","account_id":"dbid:AbC"}"#, [:]) }
        let credential = try await CloudSignIn.credential(
            provider: .dropbox, clientID: "chiave", parameters: ["code": "codice"],
            pkce: PKCE(verifier: "v"), transport: cloud.transport
        )
        #expect(credential == CloudCredential(refreshToken: "r", accountID: "dbid:AbC"))
        #expect(cloud.requests.count == 1)
        let sent = body(cloud.requests[0])
        #expect(sent.contains("grant_type=authorization_code"))
        #expect(sent.contains("code_verifier=v"))
        #expect(!sent.contains("client_secret"))
    }

    @Test func oneDriveAsksWhoseDriveItIs() async throws {
        let cloud = FakeCloud { request, _ in
            if isTokenCall(request) { return tokens("a", refresh: "r") }
            return (200, #"{"id":"drive","owner":{"user":{"id":"utente","displayName":"Ada"}}}"#, [:])
        }
        let credential = try await CloudSignIn.credential(
            provider: .onedrive, clientID: "id", parameters: ["code": "codice"],
            pkce: PKCE(), transport: cloud.transport
        )
        #expect(credential == CloudCredential(refreshToken: "r", accountID: "utente", userName: "Ada"))
        #expect(cloud.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer a")
    }

    @Test func signInWithoutARefreshTokenFails() async {
        let cloud = FakeCloud { _, _ in (200, #"{"access_token":"a","account_id":"x"}"#, [:]) }
        await #expect(throws: RemoteBrowsingError.self) {
            _ = try await CloudSignIn.credential(provider: .dropbox, clientID: "k", parameters: ["code": "c"],
                                                 pkce: PKCE(), transport: cloud.transport)
        }
    }
}

struct CloudSessionTests {
    @Test func theAccessTokenIsRenewedOnceAndReused() async throws {
        let setup = Setup(.dropbox) { _, _ in tokens("accesso") }
        async let first = setup.session.accessToken(for: setup.connection)
        async let second = setup.session.accessToken(for: setup.connection)
        let both = try await [first, second]
        _ = try await setup.session.accessToken(for: setup.connection)
        #expect(both == ["accesso", "accesso"])
        #expect(setup.cloud.requests.count == 1)
        #expect(body(setup.cloud.requests[0]) == "grant_type=refresh_token&refresh_token=rinnovo&client_id=id-pubblico")
    }

    @Test func anExpiredAccessTokenIsRenewed() async throws {
        let clock = Clock()
        let setup = Setup(.dropbox, now: { clock.now }) { _, index in tokens("accesso\(index)") }
        #expect(try await setup.session.accessToken(for: setup.connection) == "accesso0")
        clock.advance(3600)
        #expect(try await setup.session.accessToken(for: setup.connection) == "accesso1")
    }

    @Test func aReplacedRefreshTokenIsSaved() async throws {
        let setup = Setup(.onedrive) { _, _ in tokens("a", refresh: "nuovo") }
        _ = try await setup.session.accessToken(for: setup.connection)
        #expect(setup.store.refreshToken(accountID: setup.connection.accountID) == "nuovo")
        _ = try await setup.session.accessToken(for: setup.connection)
        #expect(setup.cloud.requests.count == 1)
    }

    /// The account deleted while the renewal was on its way: its secret stays gone.
    @Test func aRenewalNeverBringsBackADeletedToken() async throws {
        let id = UUID()
        let store = MemoryTokens([id: "rinnovo"])
        let cloud = FakeCloud { _, _ in
            store.remove(id)
            return tokens("a", refresh: "nuovo")
        }
        let session = CloudSession(store: store, transport: cloud.transport)
        _ = try await session.accessToken(for: CloudConnection(accountID: id, provider: .onedrive, clientID: "x"))
        #expect(store.refreshToken(accountID: id) == nil)
    }

    @Test func aRevokedTokenAsksToSignInAgain() async {
        let setup = Setup(.dropbox) { _, _ in (400, #"{"error":"invalid_grant"}"#, [:]) }
        await #expect(throws: CloudError.signInAgain(.dropbox)) {
            _ = try await setup.session.accessToken(for: setup.connection)
        }
    }

    @Test func serverAndNetworkErrorsKeepTheToken() async {
        let setup = Setup(.dropbox) { _, index in
            if index == 0 { throw URLError(.notConnectedToInternet) }
            return (500, "", [:])
        }
        await #expect(throws: URLError.self) { _ = try await setup.session.accessToken(for: setup.connection) }
        await #expect(throws: RemoteBrowsingError.self) { _ = try await setup.session.accessToken(for: setup.connection) }
        #expect(setup.store.refreshToken(accountID: setup.connection.accountID) == "rinnovo")
    }

    @Test func anAccountWithoutATokenHereAsksToSignIn() async {
        let setup = Setup(.onedrive) { _, _ in tokens("a") }
        setup.store.remove(setup.connection.accountID)
        await #expect(throws: CloudError.signInAgain(.onedrive)) {
            _ = try await setup.session.accessToken(for: setup.connection)
        }
        #expect(setup.cloud.requests.isEmpty)
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 1_000_000)
        var now: Date { lock.withLock { date } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
    }
}

struct CloudClientTests {
    @Test(arguments: CloudProvider.allCases)
    func fileURLsKeepTheIDAndStayUnderTheRoot(provider: CloudProvider) throws {
        for id in ["id:a4ayc_80_OEAAAAAAAAAXw", "A1b2C3!101", "with space/slash%"] {
            let url = try #require(provider.fileURL(id: id))
            // What the library stores, and reads back.
            let stored = try #require(URL(string: url.absoluteString))
            #expect(CloudProvider.itemID(in: stored) == id)
            #expect(RemoteProgressSyncKey.serverPath(rootAbsoluteString: provider.rootURLString,
                                                     sourceAbsoluteString: url.absoluteString) != nil)
            let folder = try #require(provider.folderURL(id: id))
            #expect(folder != url)
            #expect(CloudProvider.itemID(in: folder) == id)
        }
        #expect(CloudProvider.itemID(in: try #require(URL(string: provider.rootURLString))) == nil)
    }

    @Test func dropboxListsFoldersAndComicsAcrossPages() async throws {
        let setup = Setup(.dropbox) { request, _ in
            if isTokenCall(request) { return tokens("a") }
            if request.url?.path == "/2/files/list_folder" {
                return (200, #"""
                {"entries":[{".tag":"folder","id":"id:cartella","name":"Manga"},
                            {".tag":"file","id":"id:uno","name":"Uno.CBZ","is_downloadable":true},
                            {".tag":"file","id":"id:note","name":"note.txt"}],
                 "cursor":"c1","has_more":true}
                """#, [:])
            }
            return (200, #"""
            {"entries":[{".tag":"file","id":"id:due","name":"Due.pdf"},
                        {".tag":"file","id":"id:no","name":"No.cbz","is_downloadable":false}],
             "cursor":"c2","has_more":false}
            """#, [:])
        }
        let root = try #require(URL(string: CloudProvider.dropbox.rootURLString))
        let entries = try await DropboxClient(api: setup.api).entries(at: root, connection: setup.connection)
        #expect(entries.map(\.title) == ["Manga", "Uno.CBZ", "Due.pdf"])
        #expect(entries.map(\.isContainer) == [true, false, false])
        #expect(entries[1].url.absoluteString == "chunky-dropbox://files/id%3Auno")
        let calls = setup.cloud.requests.filter { !isTokenCall($0) }
        #expect(body(calls[0]) == #"{"path":""}"#)
        #expect(calls[1].url?.path == "/2/files/list_folder/continue")
        #expect(body(calls[1]) == #"{"cursor":"c1"}"#)
        _ = try await DropboxClient(api: setup.api).entries(at: entries[0].url, connection: setup.connection)
        #expect(setup.cloud.requests.contains { body($0) == #"{"path":"id:cartella"}"# })
    }

    @Test func dropboxDownloadArgumentIsPlainASCII() throws {
        let request = try #require(DropboxClient.downloadRequest(id: "id:è", token: "a"))
        #expect(request.url?.absoluteString == "https://content.dropboxapi.com/2/files/download")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Dropbox-API-Arg") == #"{"path":"id:\u00e8"}"#)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer a")
        #expect(request.httpBody == nil)
    }

    @Test func oneDriveFollowsNextLink() async throws {
        let setup = Setup(.onedrive) { request, _ in
            if isTokenCall(request) { return tokens("a") }
            if request.url?.query?.contains("skiptoken") == true {
                return (200, #"{"value":[{"id":"B!2","name":"Due.cbr","file":{}}]}"#, [:])
            }
            return (200, #"""
            {"value":[{"id":"F!1","name":"Fumetti","folder":{"childCount":2}},
                      {"id":"A!1","name":"Uno.cbz","file":{}},
                      {"id":"N!1","name":"Blocco note.cbz"}],
             "@odata.nextLink":"https://graph.microsoft.com/v1.0/me/drive/root/children?$skiptoken=x"}
            """#, [:])
        }
        let root = try #require(URL(string: CloudProvider.onedrive.rootURLString))
        let entries = try await OneDriveClient(api: setup.api).entries(at: root, connection: setup.connection)
        #expect(entries.map(\.title) == ["Fumetti", "Uno.cbz", "Due.cbr"])
        #expect(entries.map(\.isContainer) == [true, false, false])
        #expect(OneDriveClient.childrenURL(folderID: "F!1")?.path == "/v1.0/me/drive/items/F!1/children")
    }

    @Test func oneDriveNeverSendsTheTokenToAnotherHost() async {
        let setup = Setup(.onedrive) { request, _ in
            if isTokenCall(request) { return tokens("a") }
            return (200, #"{"value":[],"@odata.nextLink":"https://altrove.example/pagina"}"#, [:])
        }
        await #expect(throws: RemoteBrowsingError.self) {
            _ = try await OneDriveClient(api: setup.api)
                .entries(at: URL(fileURLWithPath: "/"), connection: setup.connection)
        }
        #expect(!setup.cloud.requests.contains { $0.url?.host == "altrove.example" })
    }

    @Test func oneDriveDownloadsFromThePreauthenticatedAddress() async throws {
        let setup = Setup(.onedrive) { request, _ in
            if isTokenCall(request) { return tokens("a") }
            return (200, #"{"id":"A!1","@microsoft.graph.downloadUrl":"https://files.example/pre?k=1"}"#, [:])
        }
        let url = try await OneDriveClient(api: setup.api).contentURL(id: "A!1", connection: setup.connection)
        #expect(url.absoluteString == "https://files.example/pre?k=1")
    }

    @Test func aRefusedAccessTokenIsRenewedOnce() async throws {
        let setup = Setup(.dropbox) { request, index in
            if isTokenCall(request) { return tokens("accesso\(index)") }
            let renewed = request.value(forHTTPHeaderField: "Authorization") != "Bearer accesso0"
            return renewed ? (200, "ok", [:]) : (401, "", [:])
        }
        let url = try #require(URL(string: "https://api.dropboxapi.com/2/files/list_folder"))
        let data = try await setup.api.send(URLRequest(url: url), connection: setup.connection)
        #expect(String(decoding: data, as: UTF8.self) == "ok")
        #expect(setup.cloud.requests.filter(isTokenCall).count == 2)
    }

    @Test func throttledRequestsWaitAsAsked() async throws {
        let setup = Setup(.dropbox) { request, index in
            if isTokenCall(request) { return tokens("a") }
            return index == 1 ? (429, "", ["Retry-After": "7"]) : (200, "ok", [:])
        }
        let waited = Waits()
        var api = setup.api
        api.sleep = { waited.add($0) }
        let url = try #require(URL(string: "https://api.dropboxapi.com/2/files/list_folder"))
        _ = try await api.send(URLRequest(url: url), connection: setup.connection)
        #expect(waited.all == [7])
    }

    private final class Waits: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: [TimeInterval] = []
        var all: [TimeInterval] { lock.withLock { seconds } }
        func add(_ value: TimeInterval) { lock.withLock { seconds.append(value) } }
    }
}

struct CloudAccountRulesTests {
    @Test func drivesAreOfferedOnlyWithTheirID() {
        let none = RemoteAccountKind.addOrder(configuration: CloudConfiguration())
        #expect(!none.contains(.dropbox) && !none.contains(.onedrive))
        let dropbox = RemoteAccountKind.addOrder(configuration: CloudConfiguration(dropboxAppKey: "k"))
        #if os(tvOS)
        #expect(dropbox == none)
        #else
        #expect(dropbox.contains(.dropbox) && !dropbox.contains(.onedrive))
        #expect(dropbox.last == .folder)
        #endif
    }

    @Test func drivesNeedProEvenAsTheFirstAccount() {
        for kind in [RemoteAccountKind.dropbox, .onedrive] {
            #expect(!ServerLimitPolicy.canAdd(kind, existing: [], isPro: false))
            #expect(ServerLimitPolicy.canAdd(kind, existing: [.smb], isPro: true))
        }
        // One already there still counts as the free server.
        #expect(!ServerLimitPolicy.canAdd(.smb, existing: [.dropbox], isPro: false))
    }

    @Test func syncKeyFollowsTheProviderAccount() throws {
        let context = try TestStore.makeContext()
        let account = RemoteAccountEntity.create(
            kind: .dropbox, name: "Il mio", serverURLString: CloudProvider.dropbox.rootURLString,
            username: "dbid:AbC", password: nil, in: context
        )
        let descriptor = try #require(RemoteProgressSyncKey.descriptor(for: account))
        #expect(RemoteProgressSyncKey.accountSyncKey(for: descriptor) == "dropbox/files/0/dbid:abc")
        #expect(account.kind == .dropbox)
        #expect(RemoteBrowsingFactory.makeBrowser(for: .dropbox) is DropboxClient)
        #expect(RemoteBrowsingFactory.makeBrowser(for: .onedrive) is OneDriveClient)
    }
}

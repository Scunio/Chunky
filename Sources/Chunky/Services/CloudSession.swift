import CoreData
import Foundation

/// How a request reaches the network; tests replace it.
typealias CloudTransport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

enum CloudNetwork {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()

    static let transport: CloudTransport = { try await session.data(for: $0) }
}

/// What a cloud client needs from an account, read from it before any network wait.
struct CloudConnection: Sendable {
    let accountID: UUID
    let provider: CloudProvider
    let clientID: String?

    @MainActor
    init(account: RemoteAccountEntity, provider: CloudProvider) throws {
        #if os(tvOS)
        throw CloudError.unavailableOnAppleTV(provider)
        #else
        self.init(accountID: account.stableID, provider: provider,
                  clientID: CloudConfiguration.current.clientID(for: provider))
        #endif
    }

    init(accountID: UUID, provider: CloudProvider, clientID: String?) {
        self.accountID = accountID
        self.provider = provider
        self.clientID = clientID
    }
}

/// Where an account's refresh token is kept.
protocol CloudTokenStoring: Sendable {
    func refreshToken(accountID: UUID) -> String?
    @discardableResult func save(refreshToken: String, accountID: UUID) -> Bool
}

/// The account's "password" in this device's Keychain: deleting the account deletes it, and an
/// account arriving through iCloud without it asks to sign in.
struct KeychainCloudTokenStore: CloudTokenStoring {
    func refreshToken(accountID: UUID) -> String? {
        KeychainStore.password(forAccount: accountID)
    }

    func save(refreshToken: String, accountID: UUID) -> Bool {
        KeychainStore.savePassword(refreshToken, forAccount: accountID).ok
    }
}

/// Access tokens, kept in memory only and renewed with the refresh token. One renewal at a
/// time per account: the scan, the browser and the downloads overlap.
actor CloudSession {
    static let shared = CloudSession()

    private struct Access {
        let token: String
        let expiresAt: Date
        /// The one in the Keychain when it was obtained: a new sign-in replaces it.
        let refreshToken: String
    }

    private let store: CloudTokenStoring
    private let transport: CloudTransport
    private let now: @Sendable () -> Date
    private var cache: [UUID: Access] = [:]
    private var renewals: [UUID: Task<String, Error>] = [:]

    init(store: CloudTokenStoring = KeychainCloudTokenStore(),
         transport: @escaping CloudTransport = CloudNetwork.transport,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.transport = transport
        self.now = now
    }

    /// A working access token. `rejected` is one the service just refused.
    func accessToken(for connection: CloudConnection, rejected: String? = nil) async throws -> String {
        let id = connection.accountID
        guard let refreshToken = store.refreshToken(accountID: id), !refreshToken.isEmpty else {
            throw CloudError.signInAgain(connection.provider)
        }
        if let access = cache[id], access.refreshToken == refreshToken, access.token != rejected,
           access.expiresAt.timeIntervalSince(now()) > 60 {
            return access.token
        }
        if let renewal = renewals[id] { return try await renewal.value }
        let renewal = Task { try await renew(connection, refreshToken: refreshToken) }
        renewals[id] = renewal
        defer { renewals[id] = nil }
        return try await renewal.value
    }

    /// Network and server errors throw without touching the stored token: only `invalid_grant`
    /// means it's no longer good.
    private func renew(_ connection: CloudConnection, refreshToken: String) async throws -> String {
        let provider = connection.provider
        guard let clientID = connection.clientID, let url = provider.tokenURL else {
            throw CloudError.notConfigured(provider)
        }
        let request = OAuthTokenRequest.make(url: url, parameters: [
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", clientID)
        ])
        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let answer = try? JSONDecoder().decode(OAuthTokenResponse.self, from: data) else {
            if OAuthTokenRequest.errorCode(in: data) == "invalid_grant" { throw CloudError.signInAgain(provider) }
            throw RemoteBrowsingError.invalidResponse
        }
        var current = refreshToken
        // Microsoft hands out a new refresh token each time. It's saved only over the one that
        // was used: the account may have been deleted, or signed in again, in the meantime.
        if let replacement = answer.refreshToken, replacement != refreshToken,
           store.refreshToken(accountID: connection.accountID) == refreshToken,
           store.save(refreshToken: replacement, accountID: connection.accountID) {
            current = replacement
        }
        cache[connection.accountID] = Access(token: answer.accessToken,
                                             expiresAt: now().addingTimeInterval(answer.expiresIn ?? 3600),
                                             refreshToken: current)
        return answer.accessToken
    }
}

/// Signed API calls, shared by the two clients.
struct CloudAPI: Sendable {
    var session = CloudSession.shared
    var transport = CloudNetwork.transport
    var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    /// Sends `request` with the account's token. A refused token is renewed once; a throttled
    /// request is repeated after the wait the service asks for.
    func send(_ original: URLRequest, connection: CloudConnection) async throws -> Data {
        var rejected: String?
        var waits = 0
        while true {
            let token = try await session.accessToken(for: connection, rejected: rejected)
            var request = original
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await transport(request)
            guard let http = response as? HTTPURLResponse else { throw RemoteBrowsingError.invalidResponse }
            switch http.statusCode {
            case 200..<300:
                return data
            case 401:
                guard rejected == nil else { throw RemoteBrowsingError.unauthorized }
                rejected = token
            case 403:
                throw RemoteBrowsingError.unauthorized
            case 429, 503:
                guard waits < 3 else { throw RemoteBrowsingError.invalidResponse }
                waits += 1
                let asked = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
                try await sleep(min(max(asked ?? 2, 1), 60))
            default:
                throw RemoteBrowsingError.invalidResponse
            }
        }
    }

    /// Runs a download with the account's token, renewing it once if it's refused.
    func withToken(connection: CloudConnection, _ download: (String) async throws -> URL) async throws -> URL {
        let token = try await session.accessToken(for: connection)
        do {
            return try await download(token)
        } catch RemoteBrowsingError.unauthorized {
            return try await download(try await session.accessToken(for: connection, rejected: token))
        }
    }
}

/// A new sign-in: the page's code traded for the tokens, and whose account it is.
struct CloudCredential: Equatable {
    let refreshToken: String
    /// The provider's account ID, stored as the account's user name.
    let accountID: String
    var userName: String?
}

enum CloudSignIn {
    static func credential(provider: CloudProvider,
                           clientID: String,
                           parameters: [String: String],
                           pkce: PKCE,
                           transport: CloudTransport = CloudNetwork.transport) async throws -> CloudCredential {
        guard let code = parameters["code"], !code.isEmpty, let url = provider.tokenURL else {
            throw OAuthError.invalidCallback
        }
        let request = OAuthTokenRequest.make(url: url, parameters: [
            ("grant_type", "authorization_code"),
            ("code", code),
            ("code_verifier", pkce.verifier),
            ("client_id", clientID),
            ("redirect_uri", provider.redirectURI)
        ])
        let (data, response) = try await transport(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let answer = try? JSONDecoder().decode(OAuthTokenResponse.self, from: data),
              let refreshToken = answer.refreshToken, !refreshToken.isEmpty else {
            throw RemoteBrowsingError.invalidResponse
        }
        switch provider {
        case .dropbox:
            // Not `users/get_current_account`: it needs a scope the app doesn't ask for.
            guard let accountID = answer.accountID, !accountID.isEmpty else { throw RemoteBrowsingError.parsingFailed }
            return CloudCredential(refreshToken: refreshToken, accountID: accountID)
        case .onedrive:
            let owner = try await OneDriveClient.owner(accessToken: answer.accessToken, transport: transport)
            return CloudCredential(refreshToken: refreshToken, accountID: owner.id, userName: owner.name)
        }
    }
}

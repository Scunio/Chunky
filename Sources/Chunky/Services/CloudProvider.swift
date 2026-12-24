import Foundation

/// The cloud drives Chunky signs in to itself (`.dropbox` and `.onedrive` accounts). Sign-in is
/// the authorization code grant with PKCE: no client secret, read-only access.
enum CloudProvider: String, CaseIterable {
    case dropbox, onedrive

    var name: String {
        switch self {
        case .dropbox: "Dropbox"
        case .onedrive: "OneDrive"
        }
    }

    var kind: RemoteAccountKind {
        switch self {
        case .dropbox: .dropbox
        case .onedrive: .onedrive
        }
    }

    /// An account's root: every file URL starts with it (see `RemoteProgressSyncKey.serverPath`).
    var rootURLString: String {
        switch self {
        case .dropbox: "chunky-dropbox://files"
        case .onedrive: "chunky-onedrive://items"
        }
    }

    var redirectURI: String { "chunky://oauth/\(rawValue)" }

    var tokenURL: URL? {
        switch self {
        case .dropbox: URL(string: "https://api.dropboxapi.com/oauth2/token")
        case .onedrive: URL(string: "https://login.microsoftonline.com/common/oauth2/v2.0/token")
        }
    }

    private var scopes: String {
        switch self {
        case .dropbox: "files.metadata.read files.content.read"
        case .onedrive: "Files.Read offline_access"
        }
    }

    /// The sign-in page.
    func signInRequest(clientID: String, pkce: PKCE, state: String = OAuthCallback.newState()) -> OAuthRequest? {
        let page = switch self {
        case .dropbox: "https://www.dropbox.com/oauth2/authorize"
        case .onedrive: "https://login.microsoftonline.com/common/oauth2/v2.0/authorize"
        }
        var components = URLComponents(string: page)
        var items = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]
        switch self {
        // Without it Dropbox gives no refresh token.
        case .dropbox: items.append(URLQueryItem(name: "token_access_type", value: "offline"))
        // The browser may already be signed in to another account.
        case .onedrive: items.append(URLQueryItem(name: "prompt", value: "select_account"))
        }
        components?.queryItems = items
        guard let authorize = components?.url, let redirect = URL(string: redirectURI) else { return nil }
        return OAuthRequest(authorizeURL: authorize, redirectURI: redirect, state: state, requiresState: true)
    }

    // MARK: - File URLs

    /// `chunky-dropbox://files/<id>`, `chunky-onedrive://items/<id>`: by ID, so that renaming or
    /// moving a file doesn't make it a new comic.
    func fileURL(id: String) -> URL? { url(rootURLString, id: id) }

    /// A folder being browsed. Never stored with a comic.
    func folderURL(id: String) -> URL? { url("chunky-\(rawValue)://folders", id: id) }

    /// The ID in a file or folder URL, nil for the account's root.
    static func itemID(in url: URL) -> String? {
        guard let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              path.count > 1 else { return nil }
        return String(path.dropFirst()).removingPercentEncoding
    }

    private func url(_ prefix: String, id: String) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard !id.isEmpty, let escaped = id.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: prefix + "/" + escaped)
    }
}

/// Which cloud drives this build is set up for: an empty ID keeps one hidden.
struct CloudConfiguration: Equatable {
    var dropboxAppKey: String?
    var oneDriveClientID: String?

    /// From `Config/Services.local.xcconfig`, through the Info.plist.
    static let current = CloudConfiguration(
        dropboxAppKey: TrackerConfiguration.clientID(Bundle.main.object(forInfoDictionaryKey: "DropboxAppKey")),
        oneDriveClientID: TrackerConfiguration.clientID(Bundle.main.object(forInfoDictionaryKey: "OneDriveClientID"))
    )

    func clientID(for provider: CloudProvider) -> String? {
        switch provider {
        case .dropbox: dropboxAppKey
        case .onedrive: oneDriveClientID
        }
    }

    /// The drives an account can be added for. None on Apple TV, which has no sign-in sheet.
    var providers: [CloudProvider] {
        #if os(tvOS)
        []
        #else
        CloudProvider.allCases.filter { clientID(for: $0) != nil }
        #endif
    }
}

enum CloudError: LocalizedError, Equatable {
    /// No token here, or the service no longer accepts it.
    case signInAgain(CloudProvider)
    /// This build has no ID for the service.
    case notConfigured(CloudProvider)
    case unavailableOnAppleTV(CloudProvider)

    var errorDescription: String? {
        switch self {
        case .signInAgain(let provider):
            AppLocalization.format(
                "Accesso a %@ necessario: modifica l'account e accedi di nuovo.",
                comment: "Cloud account without a working token",
                arguments: [provider.name as NSString]
            )
        case .notConfigured(let provider):
            AppLocalization.format(
                "Questa versione di Chunky non può collegarsi a %@.",
                comment: "Cloud account in a build without the service's ID",
                arguments: [provider.name as NSString]
            )
        case .unavailableOnAppleTV(let provider):
            AppLocalization.format("%@ si usa su iPhone, iPad e Mac.", comment: "Cloud account on Apple TV",
                                   arguments: [provider.name as NSString])
        }
    }
}

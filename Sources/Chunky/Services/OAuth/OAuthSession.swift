import Foundation
#if !os(tvOS)
import AuthenticationServices
#endif

/// What a sign-in page needs to be opened and its answer to be trusted.
struct OAuthRequest {
    let authorizeURL: URL
    /// Where the service sends the answer (`chunky://oauth/…`, set in its app registration).
    let redirectURI: URL
    let state: String
    /// False only for a service whose documentation never mentions `state` (AniList): its answer
    /// may lack it. A `state` that is there and differs is always refused.
    let requiresState: Bool
}

enum OAuthError: Error, Equatable {
    case cancelled
    case invalidCallback
    case stateMismatch
    /// The service said no (`error=access_denied`, …).
    case denied(String)
}

enum OAuthCallback {
    static func newState() -> String { UUID().uuidString }

    /// The parameters of the answer, from the query (authorization code) or the fragment
    /// (implicit grant). The callback holds the token: never log it.
    static func parameters(from url: URL, for request: OAuthRequest) throws -> [String: String] {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == request.redirectURI.scheme?.lowercased(),
              components.host?.lowercased() == request.redirectURI.host?.lowercased(),
              components.path == request.redirectURI.path
        else { throw OAuthError.invalidCallback }

        var fragment = URLComponents()
        fragment.percentEncodedQuery = components.percentEncodedFragment
        var parameters: [String: String] = [:]
        for item in (components.queryItems ?? []) + (fragment.queryItems ?? []) {
            parameters[item.name] = item.value ?? ""
        }

        if let state = parameters["state"] {
            guard state == request.state else { throw OAuthError.stateMismatch }
        } else if request.requiresState {
            throw OAuthError.stateMismatch
        }
        if let error = parameters["error"] { throw OAuthError.denied(error) }
        return parameters
    }
}

#if !os(tvOS)
/// The system's sign-in sheet. Its answer comes back here and nowhere else: it never goes
/// through `onOpenURL`, which would take an unknown URL for a file to import.
@MainActor
final class OAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    /// The answer's parameters, already checked against `request`.
    func authorize(_ request: OAuthRequest) async throws -> [String: String] {
        let callback = try await callbackURL(for: request)
        return try OAuthCallback.parameters(from: callback, for: request)
    }

    private func callbackURL(for request: OAuthRequest) async throws -> URL {
        defer { session = nil }
        return try await withCheckedThrowingContinuation { continuation in
            // A failed `start()` may call the completion handler too: answer once.
            var pending: CheckedContinuation<URL, Error>? = continuation
            let finish: (Result<URL, Error>) -> Void = { result in
                pending?.resume(with: result)
                pending = nil
            }
            let session = ASWebAuthenticationSession(
                url: request.authorizeURL,
                callbackURLScheme: request.redirectURI.scheme
            ) { url, error in
                if let url {
                    finish(.success(url))
                } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                    finish(.failure(OAuthError.cancelled))
                } else {
                    finish(.failure(error ?? OAuthError.invalidCallback))
                }
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() {
                finish(.failure(OAuthError.invalidCallback))
            }
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // Called on the main thread, where the sheet is being presented.
        MainActor.assumeIsolated {
            #if os(macOS)
            return NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
            #else
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let windows = scenes.flatMap(\.windows)
            if let window = windows.first(where: \.isKeyWindow) ?? windows.first { return window }
            return ASPresentationAnchor()
            #endif
        }
    }
}
#endif

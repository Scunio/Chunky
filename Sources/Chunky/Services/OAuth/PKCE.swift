import CryptoKit
import Foundation

/// Proof Key for Code Exchange (RFC 7636): what lets an app without a client secret trade an
/// authorization code for tokens.
struct PKCE: Equatable {
    /// Kept by the app and sent only with the code exchange.
    let verifier: String

    /// The default generator is cryptographically secure; 32 bytes make 43 characters, the
    /// shortest verifier allowed.
    init() {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        verifier = Self.base64URL(Data(bytes))
    }

    init(verifier: String) {
        self.verifier = verifier
    }

    /// `code_challenge` for `code_challenge_method=S256`.
    var challenge: String {
        Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

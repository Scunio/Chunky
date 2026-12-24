import Foundation

/// A signed-in account of an online service. The access token is a secret: never log it.
struct OAuthToken: Codable, Equatable {
    var accessToken: String
    var expiresAt: Date
    var userName: String?

    func isExpired(at date: Date = Date()) -> Bool { date >= expiresAt }

    /// When a token stops working: its own `exp` claim when it is a JWT, else the `expires_in`
    /// that came with it, else the service's documented lifetime.
    static func expiry(accessToken: String,
                       expiresIn: String?,
                       documentedLifetime: TimeInterval,
                       now: Date = Date()) -> Date {
        if let expiry = jwtExpiry(accessToken) { return expiry }
        if let seconds = expiresIn.flatMap(TimeInterval.init), seconds > 0 { return now.addingTimeInterval(seconds) }
        return now.addingTimeInterval(documentedLifetime)
    }

    private static func jwtExpiry(_ token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = claims["exp"] as? Double
        else { return nil }
        return Date(timeIntervalSince1970: exp)
    }
}

protocol OAuthTokenStoring: AnyObject {
    func token(for service: TrackerID) -> OAuthToken?
    /// False when the token could not be saved.
    @discardableResult func save(_ token: OAuthToken, for service: TrackerID) -> Bool
    func delete(for service: TrackerID)
}

/// Tokens in this device's Keychain: they are not synced.
final class KeychainOAuthTokenStore: OAuthTokenStoring {
    func token(for service: TrackerID) -> OAuthToken? {
        guard let stored = KeychainStore.password(forAccount: service.keychainID) else { return nil }
        return try? JSONDecoder().decode(OAuthToken.self, from: Data(stored.utf8))
    }

    @discardableResult
    func save(_ token: OAuthToken, for service: TrackerID) -> Bool {
        guard let data = try? JSONEncoder().encode(token),
              let string = String(data: data, encoding: .utf8) else { return false }
        return KeychainStore.savePassword(string, forAccount: service.keychainID).ok
    }

    func delete(for service: TrackerID) {
        KeychainStore.deletePassword(forAccount: service.keychainID)
    }
}

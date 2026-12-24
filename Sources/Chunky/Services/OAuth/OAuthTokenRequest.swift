import Foundation

/// A token endpoint's answer (authorization code exchange and refresh). Both tokens are
/// secrets: never log them.
struct OAuthTokenResponse: Decodable {
    let accessToken: String
    let expiresIn: Double?
    let refreshToken: String?
    /// Dropbox only: whose account it is.
    let accountID: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case accountID = "account_id"
    }
}

/// `application/x-www-form-urlencoded` requests to a token endpoint.
enum OAuthTokenRequest {
    static func make(url: URL, parameters: [(String, String)]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body(parameters)
        return request
    }

    /// Everything but the unreserved characters is escaped: a "+" left alone would be read as
    /// a space.
    static func body(_ parameters: [(String, String)]) -> Data {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        func escape(_ string: String) -> String {
            string.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        }
        return Data(parameters.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&").utf8)
    }

    /// The `error` code of a refusal (`invalid_grant`, …).
    static func errorCode(in data: Data) -> String? {
        struct Failure: Decodable { let error: String }
        return (try? JSONDecoder().decode(Failure.self, from: data))?.error
    }
}

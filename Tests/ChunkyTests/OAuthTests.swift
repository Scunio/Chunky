import Foundation
import Testing

struct OAuthTests {
    private func request(requiresState: Bool = true) throws -> OAuthRequest {
        OAuthRequest(authorizeURL: try #require(URL(string: "https://example.com/authorize")),
                     redirectURI: try #require(URL(string: "chunky://oauth/anilist")),
                     state: "abc", requiresState: requiresState)
    }

    private func parse(_ callback: String, requiresState: Bool = true) throws -> [String: String] {
        try OAuthCallback.parameters(from: try #require(URL(string: callback)),
                                     for: try request(requiresState: requiresState))
    }

    @Test func readsTheFragmentAndTheQuery() throws {
        let fragment = try parse("chunky://oauth/anilist#access_token=a.b.c&token_type=Bearer&expires_in=10&state=abc")
        #expect(fragment["access_token"] == "a.b.c")
        #expect(fragment["expires_in"] == "10")
        #expect(try parse("chunky://oauth/anilist?code=xyz&state=abc")["code"] == "xyz")
    }

    @Test func refusesAnotherState() {
        #expect(throws: OAuthError.stateMismatch) { try parse("chunky://oauth/anilist#access_token=a&state=zzz") }
        #expect(throws: OAuthError.stateMismatch) {
            try parse("chunky://oauth/anilist#access_token=a&state=zzz", requiresState: false)
        }
    }

    @Test func missingStateIsToleratedOnlyWhereAllowed() throws {
        #expect(throws: OAuthError.stateMismatch) { try parse("chunky://oauth/anilist#access_token=a") }
        #expect(try parse("chunky://oauth/anilist#access_token=a", requiresState: false)["access_token"] == "a")
    }

    @Test func reportsARefusal() {
        #expect(throws: OAuthError.denied("access_denied")) {
            try parse("chunky://oauth/anilist?error=access_denied&state=abc")
        }
    }

    @Test(arguments: ["chunky://oauth/dropbox#access_token=a&state=abc", "chunky://open?id=1",
                      "https://oauth/anilist#access_token=a&state=abc"])
    func refusesOtherAddresses(callback: String) {
        #expect(throws: OAuthError.invalidCallback) { try parse(callback) }
    }

    @Test func expiryComesFromTheTokenThenTheAnswer() {
        let now = Date(timeIntervalSince1970: 1_000)
        let payload = Data(#"{"exp":5000}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        #expect(OAuthToken.expiry(accessToken: "h.\(payload).s", expiresIn: "10", documentedLifetime: 99, now: now)
            == Date(timeIntervalSince1970: 5_000))
        #expect(OAuthToken.expiry(accessToken: "opaque", expiresIn: "10", documentedLifetime: 99, now: now)
            == Date(timeIntervalSince1970: 1_010))
        #expect(OAuthToken.expiry(accessToken: "opaque", expiresIn: nil, documentedLifetime: 99, now: now)
            == Date(timeIntervalSince1970: 1_099))
    }
}

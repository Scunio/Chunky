import Foundation
import Testing

private final class Server {
    var requests: [URLRequest] = []
    var responses: [(status: Int, body: String, headers: [String: String])] = []

    func reply(_ body: String, status: Int = 200, headers: [String: String] = [:]) {
        responses.append((status, body, headers))
    }

    func tracker(token: String? = "secret") -> AniListTracker {
        AniListTracker(accessToken: { token }, transport: { [self] request in
            requests.append(request)
            let next = responses.removeFirst()
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: next.status,
                                                        httpVersion: nil, headerFields: next.headers))
            return (Data(next.body.utf8), response)
        }, pacer: RequestPacer(interval: 0))
    }

    func body(_ index: Int) throws -> (query: String, variables: [String: Any]) {
        let data = try #require(requests[index].httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return (try #require(json["query"] as? String), try #require(json["variables"] as? [String: Any]))
    }
}

struct AniListTrackerTests {
    @Test func signInUsesTheImplicitGrant() throws {
        let request = try #require(AniListTracker.signInRequest(clientID: "123", state: "s"))
        #expect(request.authorizeURL.absoluteString
            == "https://anilist.co/api/v2/oauth/authorize?client_id=123&response_type=token&state=s")
        #expect(request.redirectURI.absoluteString == "chunky://oauth/anilist")
    }

    @Test func readsTheAccountOfANewToken() async throws {
        let server = Server()
        server.reply(#"{"data":{"Viewer":{"id":1,"name":"lettore"}}}"#)
        let now = Date(timeIntervalSince1970: 0)
        let token = try await server.tracker(token: nil).token(fromCallback: ["access_token": "abc"], now: now)
        #expect(token == OAuthToken(accessToken: "abc", expiresAt: now.addingTimeInterval(365 * 86400),
                                    userName: "lettore"))
        #expect(server.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer abc")
    }

    @Test func searchesMangaAndDecodesTheAnswer() async throws {
        let server = Server()
        // As the API answers (graphql.anilist.co, trimmed).
        server.reply(#"""
        {"data":{"Page":{"media":[{"id":30002,"title":{"romaji":"Berserk","english":"Berserk","native":"ベルセルク"},
        "format":"MANGA","chapters":null,"volumes":null,"startDate":{"year":1989},
        "coverImage":{"medium":"https://s4.anilist.co/cover.jpg"}}]}}}
        """#)
        let results = try await server.tracker().search("berserk")
        #expect(results == [TrackerMedia(id: 30002, title: "Berserk", alternativeTitle: "ベルセルク", format: "MANGA",
                                         year: 1989, coverURL: URL(string: "https://s4.anilist.co/cover.jpg"))])
        let body = try server.body(0)
        #expect(body.query.contains("type: MANGA, isAdult: false"))
        #expect(body.variables["search"] as? String == "berserk")
        #expect(server.requests[0].url?.absoluteString == "https://graphql.anilist.co")
    }

    @Test func readsTheListEntry() async throws {
        let server = Server()
        server.reply(#"""
        {"data":{"Media":{"chapters":10,"volumes":2,
        "mediaListEntry":{"progress":3,"progressVolumes":1,"status":"PAUSED"}}}}
        """#)
        server.reply(#"{"data":{"Media":{"chapters":null,"volumes":null,"mediaListEntry":null}}}"#)
        let tracker = server.tracker()
        let entry = try await tracker.entryState(mediaID: 1)
        #expect(entry == TrackerEntryState(progress: 3, progressVolumes: 1, status: .paused, chapters: 10, volumes: 2))
        #expect(try await tracker.entryState(mediaID: 1) == TrackerEntryState())
    }

    @Test func savesTheUnitBeingCounted() async throws {
        let server = Server()
        server.reply(#"{"data":{"SaveMediaListEntry":{"id":1}}}"#)
        try await server.tracker().save(TrackerUpdate(unit: .volumes, number: 4, status: nil), mediaID: 9)
        let body = try server.body(0)
        #expect(body.query.contains("SaveMediaListEntry"))
        #expect(body.variables["mediaId"] as? Int == 9)
        #expect(body.variables["progressVolumes"] as? Int == 4)
        #expect(body.variables["progress"] == nil)
        #expect(body.variables["status"] == nil)
    }

    @Test func tellsARateLimitAnExpiredTokenAndAnOutageApart() async throws {
        let server = Server()
        server.reply(#"{"data":null,"errors":[{"message":"Too Many Requests.","status":429}]}"#,
                     status: 429, headers: ["Retry-After": "30"])
        // What a bad token gets back.
        server.reply(#"{"data":null,"errors":[{"message":"Invalid token","status":400}]}"#, status: 400)
        server.reply(#"{"errors":[{"message":"Unauthorized.","status":401}]}"#, status: 401)
        server.reply(#"{"errors":[{"message":"disabled","status":403}],"data":null}"#, status: 403)
        server.reply(#"{"errors":[{"message":"validation","status":400}],"data":null}"#)
        let tracker = server.tracker()
        let expected: [TrackerError] = [.rateLimited(retryAfter: 30), .expired, .expired, .temporary,
                                        .rejected("validation")]
        for error in expected {
            // A rate limit holds the next request back: a pacer of its own for what follows.
            let target = error == expected[0] ? tracker : server.tracker()
            await #expect(throws: error) { try await target.entryState(mediaID: 1) }
        }
    }

    @Test func noRequestWithoutATokenWhereOneIsNeeded() async {
        let server = Server()
        await #expect(throws: TrackerError.notSignedIn) { try await server.tracker(token: nil).entryState(mediaID: 1) }
        #expect(server.requests.isEmpty)
    }

    @Test func hiddenWithoutAClientID() {
        #expect(TrackerConfiguration.clientID(nil) == nil)
        #expect(TrackerConfiguration.clientID("") == nil)
        #expect(TrackerConfiguration.clientID("$(ANILIST_CLIENT_ID)") == nil)
        #expect(TrackerConfiguration.clientID(" 42 ") == "42")
    }
}

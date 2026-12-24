import Foundation

/// AniList's GraphQL API. Sign-in is the implicit grant, which needs no client secret; tokens
/// last a year and can't be refreshed. AniList has no scopes, so a token is nearly the whole
/// account: never log it.
final class AniListTracker: ReadingTracker {
    typealias Transport = (URLRequest) async throws -> (Data, URLResponse)

    static let endpoint = "https://graphql.anilist.co"
    static let redirectURI = "chunky://oauth/anilist"
    static let tokenLifetime: TimeInterval = 365 * 24 * 60 * 60

    static let viewerQuery = "query { Viewer { id name } }"
    static let searchQuery = """
    query ($search: String) {
      Page(perPage: 15) {
        media(search: $search, type: MANGA, isAdult: false) {
          id title { romaji english native } format chapters volumes startDate { year } coverImage { medium }
        }
      }
    }
    """
    static let entryQuery = """
    query ($id: Int) {
      Media(id: $id, type: MANGA) { chapters volumes mediaListEntry { progress progressVolumes status } }
    }
    """
    static let saveMutation = """
    mutation ($mediaId: Int, $progress: Int, $progressVolumes: Int, $status: MediaListStatus) {
      SaveMediaListEntry(mediaId: $mediaId, progress: $progress, progressVolumes: $progressVolumes, status: $status) {
        id
      }
    }
    """

    /// One request every 2 s: AniList currently allows 30 a minute.
    private static let sharedPacer = RequestPacer(interval: 2)

    private let accessToken: () -> String?
    private let transport: Transport
    private let pacer: RequestPacer

    init(accessToken: @escaping () -> String?, transport: Transport? = nil, pacer: RequestPacer? = nil) {
        self.accessToken = accessToken
        self.pacer = pacer ?? Self.sharedPacer
        if let transport {
            self.transport = transport
        } else {
            let session = URLSession(configuration: .ephemeral)
            self.transport = { try await session.data(for: $0) }
        }
    }

    // MARK: - Sign-in

    /// The documented parameters only (`redirect_uri` is the one registered for the client),
    /// plus `state`.
    static func signInRequest(clientID: String, state: String = OAuthCallback.newState()) -> OAuthRequest? {
        var components = URLComponents(string: "https://anilist.co/api/v2/oauth/authorize")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "token"),
            URLQueryItem(name: "state", value: state)
        ]
        guard let authorize = components?.url, let redirect = URL(string: redirectURI) else { return nil }
        return OAuthRequest(authorizeURL: authorize, redirectURI: redirect, state: state, requiresState: false)
    }

    /// The token in the callback's parameters, with the account's name.
    func token(fromCallback parameters: [String: String], now: Date = Date()) async throws -> OAuthToken {
        guard let accessToken = parameters["access_token"], !accessToken.isEmpty else {
            throw OAuthError.invalidCallback
        }
        struct Viewer: Decodable {
            struct User: Decodable { let name: String }
            let Viewer: User
        }
        let viewer: Viewer = try await send(Self.viewerQuery, variables: [:], token: accessToken)
        let expiry = OAuthToken.expiry(accessToken: accessToken, expiresIn: parameters["expires_in"],
                                       documentedLifetime: Self.tokenLifetime, now: now)
        return OAuthToken(accessToken: accessToken, expiresAt: expiry, userName: viewer.Viewer.name)
    }

    // MARK: - ReadingTracker

    func search(_ text: String) async throws -> [TrackerMedia] {
        struct Result: Decodable {
            struct Page: Decodable { let media: [Media] }
            let Page: Page
        }
        let result: Result = try await send(Self.searchQuery, variables: ["search": text], token: accessToken())
        return result.Page.media.map(\.trackerMedia)
    }

    func entryState(mediaID: Int) async throws -> TrackerEntryState {
        struct Result: Decodable {
            struct Media: Decodable {
                struct Entry: Decodable {
                    let progress: Int?
                    let progressVolumes: Int?
                    let status: String?
                }
                let chapters: Int?
                let volumes: Int?
                let mediaListEntry: Entry?
            }
            let Media: Media
        }
        // `mediaListEntry` is null without a token: it would read as "not on the list".
        let media = try await (send(Self.entryQuery, variables: ["id": mediaID], token: requireToken()) as Result).Media
        let entry = media.mediaListEntry
        return TrackerEntryState(progress: entry?.progress ?? 0,
                                 progressVolumes: entry?.progressVolumes ?? 0,
                                 status: entry?.status.flatMap(TrackerListStatus.init),
                                 chapters: media.chapters,
                                 volumes: media.volumes)
    }

    func save(_ update: TrackerUpdate, mediaID: Int) async throws {
        struct Result: Decodable {
            struct Entry: Decodable { let id: Int }
            let SaveMediaListEntry: Entry
        }
        var variables: [String: Any] = ["mediaId": mediaID]
        variables[update.unit == .chapters ? "progress" : "progressVolumes"] = update.number
        if let status = update.status { variables["status"] = status.rawValue }
        let _: Result = try await send(Self.saveMutation, variables: variables, token: requireToken())
    }

    // MARK: - Transport

    private func requireToken() throws -> String {
        guard let token = accessToken() else { throw TrackerError.notSignedIn }
        return token
    }

    private struct Envelope<Payload: Decodable>: Decodable {
        let data: Payload
    }

    private struct Failure: Decodable {
        struct Item: Decodable {
            let message: String?
            let status: Int?
        }
        let errors: [Item]?
    }

    private func send<Payload: Decodable>(_ query: String,
                                          variables: [String: Any],
                                          token: String?) async throws -> Payload {
        guard let url = URL(string: Self.endpoint) else { throw TrackerError.temporary }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])

        try await pacer.wait()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            throw TrackerError.temporary
        }
        guard let http = response as? HTTPURLResponse else { throw TrackerError.temporary }
        if let error = Self.error(for: http, body: data) {
            if case .rateLimited(let seconds) = error { await pacer.block(for: seconds) }
            throw error
        }
        guard let envelope = try? JSONDecoder().decode(Envelope<Payload>.self, from: data) else {
            throw TrackerError.temporary
        }
        return envelope.data
    }

    /// Errors can come with a 200 too. A bad token answers 400 "Invalid token".
    static func error(for response: HTTPURLResponse, body: Data) -> TrackerError? {
        let first = (try? JSONDecoder().decode(Failure.self, from: body))?.errors?.first
        let status = response.statusCode == 200 ? (first?.status ?? 200) : response.statusCode
        if status == 200, first == nil { return nil }
        if status == 429 {
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            return .rateLimited(retryAfter: retryAfter ?? 60)
        }
        if status == 401 || first?.message == "Invalid token" { return .expired }
        // 403 is how AniList says the API is switched off for a while.
        if status == 400 || status == 404 { return .rejected(first?.message ?? "HTTP \(status)") }
        return .temporary
    }

    private struct Media: Decodable {
        struct Title: Decodable {
            let romaji: String?
            let english: String?
            let native: String?
        }
        struct StartDate: Decodable { let year: Int? }
        struct Cover: Decodable { let medium: String? }

        let id: Int
        let title: Title
        let format: String?
        let chapters: Int?
        let volumes: Int?
        let startDate: StartDate?
        let coverImage: Cover?

        var trackerMedia: TrackerMedia {
            let main = title.romaji ?? title.english ?? title.native ?? ""
            let other = [title.english, title.native].compactMap { $0 }.first { $0 != main }
            return TrackerMedia(id: id, title: main, alternativeTitle: other, format: format,
                                year: startDate?.year, chapters: chapters, volumes: volumes,
                                coverURL: coverImage?.medium.flatMap(URL.init(string:)))
        }
    }
}

/// Which services this build is set up for.
enum TrackerConfiguration {
    /// From `ANILIST_CLIENT_ID` (`Config/Services.local.xcconfig`): without it, AniList stays hidden.
    static let aniListClientID = clientID(Bundle.main.object(forInfoDictionaryKey: "AniListClientID"))

    static func clientID(_ value: Any?) -> String? {
        guard let string = (value as? String)?.trimmingCharacters(in: .whitespaces),
              !string.isEmpty, !string.contains("$(") else { return nil }
        return string
    }

    /// Trackers exist on iPhone, iPad and Mac.
    static var isAvailable: Bool {
        #if os(tvOS)
        false
        #else
        aniListClientID != nil
        #endif
    }
}

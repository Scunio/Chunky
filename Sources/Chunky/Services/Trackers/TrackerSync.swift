import Combine
import Foundation

/// A comic as the trackers see it.
struct TrackedComic: Equatable {
    let id: UUID?
    let title: String
    let series: String?

    var linkKey: String { TrackerLinks.key(series: series, title: title) }
}

extension TrackedComic {
    init(_ comic: ComicEntity) {
        self.init(id: comic.id, title: comic.title ?? "", series: comic.seriesName)
    }
}

/// Progress waiting to be sent. One per comic, so that protecting a comic later takes its own
/// number back out.
struct TrackerQueueItem: Codable, Equatable {
    let tracker: TrackerID
    let mediaID: Int
    let unit: TrackerUnit
    let number: Int
    let comicID: UUID?

    /// Items sharing it become a single update.
    var group: String { "\(tracker.rawValue)|\(mediaID)|\(unit.rawValue)" }
}

enum TrackerAccountState: Equatable {
    case signedOut
    case signedIn(userName: String?)
    case expired(userName: String?)
}

/// Sends finished comics to the linked entry of the online list: a persistent queue, emptied one
/// update at a time.
@MainActor
final class TrackerSync: ObservableObject {
    static let shared = TrackerSync()

    static let queueKey = "trackerQueue.v1"

    @Published private(set) var account = TrackerAccountState.signedOut

    let service = TrackerID.anilist
    let links: TrackerLinks
    let tracker: ReadingTracker
    private let tokens: OAuthTokenStoring
    private let defaults: UserDefaults
    private let isPro: () -> Bool
    private let isProtected: (UUID?) -> Bool
    private let isIncognito: () -> Bool
    private let now: () -> Date
    private let sleep: (TimeInterval) async throws -> Void
    private(set) var queue: [TrackerQueueItem]
    private var drainTask: Task<Void, Never>?

    init(tracker: ReadingTracker? = nil,
         tokens: OAuthTokenStoring = KeychainOAuthTokenStore(),
         links: TrackerLinks? = nil,
         defaults: UserDefaults = .standard,
         isPro: (() -> Bool)? = nil,
         isProtected: ((UUID?) -> Bool)? = nil,
         isIncognito: (() -> Bool)? = nil,
         now: @escaping () -> Date = { Date() },
         sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.tokens = tokens
        self.tracker = tracker ?? AniListTracker(accessToken: { tokens.token(for: .anilist)?.accessToken })
        self.links = links ?? .shared
        self.defaults = defaults
        self.isPro = isPro ?? { MainActor.assumeIsolated { ProStore.shared.isPro } }
        self.isProtected = isProtected ?? { ProtectedComics.shared.isProtected(id: $0) }
        self.isIncognito = isIncognito ?? { MainActor.assumeIsolated { IncognitoReading.shared.isOn } }
        self.now = now
        self.sleep = sleep
        queue = defaults.data(forKey: Self.queueKey)
            .flatMap { try? JSONDecoder().decode([TrackerQueueItem].self, from: $0) } ?? []
        refreshAccount()
    }

    var isSignedIn: Bool {
        if case .signedIn = account { true } else { false }
    }

    /// Whether linking can be offered for these comics: signed in (expired too, to unlink), and
    /// none of them protected, as searching sends the series title to the service.
    func canLink(_ comics: [TrackedComic]) -> Bool {
        account != .signedOut && isPro() && !isIncognito() && !comics.isEmpty
            && !comics.contains { isProtected($0.id) }
    }

    // MARK: - Account

    func refreshAccount() {
        guard let token = tokens.token(for: service) else {
            account = .signedOut
            return
        }
        account = token.isExpired(at: now())
            ? .expired(userName: token.userName)
            : .signedIn(userName: token.userName)
    }

    @discardableResult
    func signIn(_ token: OAuthToken) -> Bool {
        // Progress queued for another account is not this one's.
        if let previous = tokens.token(for: service)?.userName, previous != token.userName {
            queue.removeAll()
            persist()
        }
        guard tokens.save(token, for: service) else { return false }
        refreshAccount()
        resume()
        return true
    }

    func disconnect() {
        tokens.delete(for: service)
        queue.removeAll()
        persist()
        refreshAccount()
    }

    // MARK: - Linking

    func link(for comic: TrackedComic) -> TrackerLink? {
        links.link(for: comic.linkKey, tracker: service)
    }

    /// `nil` unlinks. Either way, what was waiting for the previous entry is dropped.
    func setLink(_ link: TrackerLink?, for key: String) {
        if let old = links.link(for: key, tracker: service), old.mediaID != link?.mediaID || old.unit != link?.unit {
            queue.removeAll { $0.mediaID == old.mediaID && $0.unit == old.unit }
            persist()
        }
        links.set(link, for: key, tracker: service)
        objectWillChange.send()
    }

    // MARK: - Progress

    /// Comics just finished or marked as read on this device.
    func comicsFinished(_ comics: [TrackedComic]) {
        guard isPro(), !isIncognito(), tokens.token(for: service) != nil else { return }
        var added = false
        for comic in comics where !isProtected(comic.id) {
            guard let link = link(for: comic),
                  let number = IssueNumber.parse(comic.title, series: comic.series).number(for: link.unit)
            else { continue }
            let item = TrackerQueueItem(tracker: service, mediaID: link.mediaID, unit: link.unit,
                                        number: number, comicID: comic.id)
            guard !queue.contains(item) else { continue }
            queue.append(item)
            added = true
        }
        guard added else { return }
        persist()
        resume()
    }

    func comicsFinished(_ comics: [ComicEntity]) {
        comicsFinished(comics.map(TrackedComic.init))
    }

    /// Sends what is waiting. Called at launch, on returning to the app and after queueing.
    func resume() {
        guard drainTask == nil, !queue.isEmpty else { return }
        drainTask = Task { [weak self] in
            await self?.drain()
            self?.drainTask = nil
        }
    }

    /// For tests: waits for the queue to stop moving.
    func waitUntilIdle() async {
        await drainTask?.value
    }

    private func drain() async {
        while isPro(), let first = queue.first(where: { $0.tracker == service }) {
            guard let token = tokens.token(for: service) else { return }
            guard !token.isExpired(at: now()) else {
                refreshAccount()
                return
            }
            // A comic protected since it was queued is never sent.
            queue.removeAll { isProtected($0.comicID) }
            persist()
            let group = queue.filter { $0.group == first.group }
            guard let number = group.map(\.number).max() else { continue }
            do {
                let state = try await tracker.entryState(mediaID: first.mediaID)
                // Unlinked, disconnected or protected while waiting for the answer.
                let stillQueued = queue.filter { $0.group == first.group && !isProtected($0.comicID) }
                guard stillQueued.contains(where: { $0.number == number }),
                      tokens.token(for: service) == token else { continue }
                // A number past the total (a misread title) must not take the good ones with it.
                let total = state.total(first.unit)
                let best = stillQueued.map(\.number).filter { total == nil || $0 <= total ?? 0 }.max()
                if let best, let update = TrackerProgressPolicy.update(for: state, unit: first.unit, number: best) {
                    try await tracker.save(update, mediaID: first.mediaID)
                }
                remove(group: first.group, upTo: number)
            } catch TrackerError.rateLimited(let retryAfter) {
                do { try await sleep(retryAfter) } catch { return }
            } catch TrackerError.expired {
                markExpired()
                return
            } catch TrackerError.rejected(let message) {
                AppLog.log("Tracker: update refused: \(message)")
                remove(group: first.group, upTo: number)
            } catch {
                // Kept for the next launch, return to the app or finished comic.
                return
            }
        }
    }

    /// The service refused the token before its expiry date.
    func markExpired() {
        guard var token = tokens.token(for: service) else { return }
        token.expiresAt = now()
        tokens.save(token, for: service)
        refreshAccount()
    }

    private func remove(group: String, upTo number: Int) {
        queue.removeAll { $0.group == group && $0.number <= number }
        persist()
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(queue), forKey: Self.queueKey)
    }
}

import Foundation
import Testing

private final class MemoryTokens: OAuthTokenStoring {
    var tokens: [TrackerID: OAuthToken] = [:]

    func token(for service: TrackerID) -> OAuthToken? { tokens[service] }

    func save(_ token: OAuthToken, for service: TrackerID) -> Bool {
        tokens[service] = token
        return true
    }

    func delete(for service: TrackerID) { tokens[service] = nil }
}

private final class FakeTracker: ReadingTracker {
    var states: [Int: TrackerEntryState] = [:]
    var saved: [(mediaID: Int, update: TrackerUpdate)] = []
    /// Thrown by the next requests, one each.
    var failures: [TrackerError] = []

    func search(_ text: String) async throws -> [TrackerMedia] { [] }

    func entryState(mediaID: Int) async throws -> TrackerEntryState {
        if !failures.isEmpty { throw failures.removeFirst() }
        return states[mediaID] ?? TrackerEntryState()
    }

    func save(_ update: TrackerUpdate, mediaID: Int) async throws {
        saved.append((mediaID, update))
    }
}

private final class Flags {
    var isPro = true
    var isIncognito = false
    var protected: Set<UUID> = []
    var slept: [TimeInterval] = []
}

@MainActor
private struct Fixture {
    let tracker = FakeTracker()
    let tokens = MemoryTokens()
    let flags = Flags()
    let suite = "TrackerSyncTests-\(UUID().uuidString)"
    let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        tokens.tokens[.anilist] = OAuthToken(accessToken: "t", expiresAt: .distantFuture, userName: "me")
    }

    func sync() -> TrackerSync {
        let flags = flags
        return TrackerSync(tracker: tracker, tokens: tokens,
                           links: TrackerLinks(defaults: defaults, cloud: nil), defaults: defaults,
                           isPro: { flags.isPro }, isProtected: { $0.map(flags.protected.contains) ?? false },
                           isIncognito: { flags.isIncognito }, sleep: { flags.slept.append($0) })
    }

    /// A sync with "Berserk" linked to entry 7.
    func linked(_ unit: TrackerUnit = .volumes) -> TrackerSync {
        let sync = sync()
        sync.setLink(TrackerLink(mediaID: 7, title: "Berserk", unit: unit), for: comic(1).linkKey)
        return sync
    }

    func comic(_ volume: Int, id: UUID = UUID()) -> TrackedComic {
        TrackedComic(id: id, title: "Berserk v0\(volume)", series: "Berserk")
    }
}

@MainActor
struct TrackerSyncTests {
    @Test func sendsOneUpdateWithTheHighestNumber() async throws {
        let fixture = try Fixture()
        let sync = fixture.linked()
        sync.comicsFinished([fixture.comic(2), fixture.comic(5), fixture.comic(3)])
        await sync.waitUntilIdle()
        #expect(fixture.tracker.saved.map(\.update) == [TrackerUpdate(unit: .volumes, number: 5, status: .current)])
        #expect(sync.queue.isEmpty)
    }

    @Test func progressOnlyMovesForwardAndStaysWithinTheTotal() async throws {
        let fixture = try Fixture()
        fixture.tracker.states[7] = TrackerEntryState(progressVolumes: 4, status: .current, volumes: 6)
        let sync = fixture.linked()
        for volume in [3, 4, 7] {
            sync.comicsFinished([fixture.comic(volume)])
            await sync.waitUntilIdle()
        }
        #expect(fixture.tracker.saved.isEmpty)
        #expect(sync.queue.isEmpty)
        sync.comicsFinished([fixture.comic(5)])
        await sync.waitUntilIdle()
        sync.comicsFinished([fixture.comic(6)])
        await sync.waitUntilIdle()
        #expect(fixture.tracker.saved.map(\.update.status) == [nil, .completed])
    }

    @Test func aNumberPastTheTotalDoesNotDiscardTheOthers() async throws {
        let fixture = try Fixture()
        fixture.tracker.states[7] = TrackerEntryState(volumes: 6)
        let sync = fixture.linked()
        sync.comicsFinished([fixture.comic(5), TrackedComic(id: UUID(), title: "Berserk v99", series: "Berserk")])
        await sync.waitUntilIdle()
        #expect(fixture.tracker.saved.map(\.update.number) == [5])
        #expect(sync.queue.isEmpty)
    }

    @Test func theStatusOfAListEntryIsLeftAlone() {
        let rereading = TrackerEntryState(status: .repeating, chapters: 1)
        #expect(TrackerProgressPolicy.update(for: rereading, unit: .chapters, number: 1)?.status == nil)
        let paused = TrackerEntryState(status: .paused)
        #expect(TrackerProgressPolicy.update(for: paused, unit: .chapters, number: 1)?.status == nil)
        let planned = TrackerEntryState(status: .planning)
        #expect(TrackerProgressPolicy.update(for: planned, unit: .chapters, number: 1)?.status == .current)
    }

    @Test func protectedIncognitoUnlinkedOrFreeSendNothing() async throws {
        let fixture = try Fixture()
        let sync = fixture.linked()
        let protected = fixture.comic(2)
        fixture.flags.protected = [try #require(protected.id)]
        sync.comicsFinished([protected])
        fixture.flags.isIncognito = true
        sync.comicsFinished([fixture.comic(3)])
        fixture.flags.isIncognito = false
        fixture.flags.isPro = false
        sync.comicsFinished([fixture.comic(4)])
        fixture.flags.isPro = true
        sync.comicsFinished([TrackedComic(id: UUID(), title: "Akira v01", series: "Akira"),
                             TrackedComic(id: UUID(), title: "Berserk", series: "Berserk")])
        await sync.waitUntilIdle()
        #expect(sync.queue.isEmpty)
        #expect(fixture.tracker.saved.isEmpty)
        #expect(!sync.canLink([protected]))
    }

    @Test func theQueueSurvivesARelaunchAndDropsWhatGotProtected() async throws {
        let fixture = try Fixture()
        fixture.tracker.failures = [.temporary]
        let high = fixture.comic(5)
        let sync = fixture.linked()
        sync.comicsFinished([fixture.comic(2), high])
        await sync.waitUntilIdle()
        #expect(sync.queue.count == 2)

        fixture.flags.protected = [try #require(high.id)]
        let relaunched = fixture.sync()
        #expect(relaunched.queue.count == 2)
        relaunched.resume()
        await relaunched.waitUntilIdle()
        #expect(fixture.tracker.saved.map(\.update.number) == [2])
        #expect(relaunched.queue.isEmpty)
    }

    @Test func waitsAsLongAsTheServiceAsks() async throws {
        let fixture = try Fixture()
        fixture.tracker.failures = [.rateLimited(retryAfter: 30)]
        let sync = fixture.linked()
        sync.comicsFinished([fixture.comic(1)])
        await sync.waitUntilIdle()
        #expect(fixture.flags.slept == [30])
        #expect(fixture.tracker.saved.count == 1)
    }

    @Test func anExpiredTokenKeepsTheQueueUntilSigningInAgain() async throws {
        let fixture = try Fixture()
        fixture.tracker.failures = [.expired]
        let sync = fixture.linked()
        sync.comicsFinished([fixture.comic(1)])
        await sync.waitUntilIdle()
        #expect(sync.account == .expired(userName: "me"))
        #expect(sync.queue.count == 1)

        sync.signIn(OAuthToken(accessToken: "new", expiresAt: .distantFuture, userName: "me"))
        await sync.waitUntilIdle()
        #expect(sync.isSignedIn)
        #expect(fixture.tracker.saved.count == 1)
    }

    @Test func disconnectingOrUnlinkingDropsWhatWasWaiting() async throws {
        let fixture = try Fixture()
        fixture.tracker.failures = [.temporary, .temporary]
        let sync = fixture.linked()
        sync.comicsFinished([fixture.comic(1)])
        await sync.waitUntilIdle()
        sync.setLink(nil, for: fixture.comic(1).linkKey)
        #expect(sync.queue.isEmpty)

        sync.setLink(TrackerLink(mediaID: 7, title: "Berserk", unit: .volumes), for: fixture.comic(1).linkKey)
        sync.comicsFinished([fixture.comic(1)])
        await sync.waitUntilIdle()
        sync.disconnect()
        #expect(sync.queue.isEmpty)
        #expect(sync.account == .signedOut)
        #expect(fixture.tokens.tokens.isEmpty)
    }

    @Test func linksAreKeptPerSeries() throws {
        let fixture = try Fixture()
        _ = fixture.linked(.chapters)
        let reloaded = TrackerLinks(defaults: fixture.defaults, cloud: nil)
        #expect(reloaded.link(for: "berserk", tracker: .anilist)
            == TrackerLink(mediaID: 7, title: "Berserk", unit: .chapters))
        #expect(TrackerLinks.key(series: nil, title: "Watchmen") == "watchmen")
    }

    @Test func requestsAreSpacedOutAndHeldBack() async throws {
        let flags = Flags()
        let start = Date(timeIntervalSince1970: 0)
        let pacer = RequestPacer(interval: 2, now: { start }, sleep: { flags.slept.append($0) })
        try await pacer.wait()
        try await pacer.wait()
        try await pacer.wait()
        await pacer.block(for: 60)
        try await pacer.wait()
        #expect(flags.slept == [2, 4, 60])
    }
}

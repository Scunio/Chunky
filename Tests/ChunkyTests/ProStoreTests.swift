import Combine
import CoreData
import StoreKit
import XCTest

private final class FakeProBackend: ProStoreBackend {
    var purchase = ProPurchaseState.none
    var app = ProAppTransaction.unavailable
    var appAfterRefresh: ProAppTransaction?
    var syncError: Error?
    var refreshError: Error?
    var product: ProOffer?
    /// Locked: `start()` checks in its own task while a test checks in another.
    private let lock = NSLock()
    private var recorded: [String] = []
    var calls: [String] { lock.withLock { recorded } }
    private func record(_ call: String) { lock.withLock { recorded.append(call) } }

    func purchaseState() async -> ProPurchaseState { record("purchaseState"); return purchase }
    func appTransaction() async -> ProAppTransaction { record("appTransaction"); return app }
    func refreshAppTransaction() async throws {
        record("refresh")
        if let refreshError { throw refreshError }
        if let appAfterRefresh { app = appAfterRefresh }
    }
    func sync() async throws {
        record("sync")
        if let syncError { throw syncError }
    }
    func offer() async throws -> ProOffer? { record("offer"); return product }
    func updates() -> AsyncStream<ProTransaction> {
        record("updates")
        return AsyncStream { $0.finish() }
    }
}

@MainActor
private final class FakeEvidence: ProEvidenceSource {
    var evidence = ProReadingEvidence.none
    let subject = PassthroughSubject<Void, Never>()
    private(set) var reads = 0

    func readingEvidence() -> ProReadingEvidence { reads += 1; return evidence }
    var changes: AnyPublisher<Void, Never> { subject.eraseToAnyPublisher() }
}

private final class FakeCloudFlags: ProCloudFlags {
    var values: [String: Bool] = [:]
    func bool(forKey key: String) -> Bool { values[key] ?? false }
    func set(_ value: Bool, forKey key: String) { values[key] = value }
}

@MainActor
final class ProStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "ProStoreTests"
    private let backend = FakeProBackend()
    private var history: FakeEvidence!
    private var cloud: FakeCloudFlags!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        history = FakeEvidence()
        cloud = FakeCloudFlags()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeStore(onSale: Bool = true, simulated: ProStatus? = nil) -> ProStore {
        ProStore(backend: backend, onSale: onSale, defaults: defaults, evidence: history, cloudFlags: cloud,
                 simulated: simulated)
    }

    private var remembered: String? { defaults.string(forKey: ProStore.lastKnownKey) }

    func testSwitchOffNeverTouchesStoreKit() async {
        let store = makeStore(onSale: false)
        store.start()
        await store.refresh()
        await store.loadOffer()
        let outcome = await store.restore()
        XCTAssertEqual(outcome, .nothingFound)
        XCTAssertEqual(store.status, .notOnSale)
        XCTAssertTrue(store.isPro)
        XCTAssertEqual(backend.calls, [])
        XCTAssertNil(remembered)
    }

    func testRemembersWhatStoreKitSaidForTheNextFailure() async {
        backend.purchase = .owned
        await makeStore().refresh()
        XCTAssertEqual(remembered, "purchased")

        backend.purchase = .none
        let next = makeStore()
        XCTAssertEqual(next.status, .purchased, "Before any check")
        await next.refresh()
        XCTAssertEqual(next.status, .purchased, "StoreKit can't answer")

        backend.app = .verified(originalAppVersion: "1.0", isProduction: false)
        await next.refresh()
        XCTAssertEqual(next.status, .free)
        XCTAssertEqual(remembered, "free")
    }

    func testAFailureWithNothingRememberedIsNotSaved() async {
        let store = makeStore()
        await store.refresh()
        XCTAssertEqual(store.status, .undetermined)
        XCTAssertNil(remembered)
    }

    func testSimulationIsOnSaleAndNeverSaved() async {
        backend.purchase = .owned
        let store = makeStore(onSale: false, simulated: .free)
        await store.refresh()
        XCTAssertTrue(store.isOnSale)
        XCTAssertEqual(store.status, .free)
        await store.handle(ProTransaction(isRevoked: false, finish: {}))
        XCTAssertEqual(store.status, .purchased)
        XCTAssertNil(remembered)
    }

    func testSimulationArgument() {
        XCTAssertEqual(ProStore.simulatedStatus("free"), .free)
        XCTAssertEqual(ProStore.simulatedStatus("pro"), .purchased)
        XCTAssertEqual(ProStore.simulatedStatus("early"), .earlyUser)
        XCTAssertNil(ProStore.simulatedStatus(nil))
    }

    func testTransactionsAreAppliedAndFinished() async {
        var finished = 0
        let store = makeStore()
        await store.handle(ProTransaction(isRevoked: false, finish: { finished += 1 }))
        XCTAssertEqual(store.status, .purchased)

        backend.purchase = .revoked
        await store.handle(ProTransaction(isRevoked: true, finish: { finished += 1 }))
        XCTAssertEqual(store.status, .free)
        XCTAssertEqual(finished, 2)
    }

    func testRestoreChecksTheEarlyUserAgain() async {
        backend.appAfterRefresh = .verified(originalAppVersion: "1.0.9", isProduction: true)
        history.evidence = .found
        let store = makeStore()
        let outcome = await store.restore()
        XCTAssertEqual(outcome, .restored)
        XCTAssertEqual(store.status, .earlyUser)
        XCTAssertEqual(Array(backend.calls.prefix(3)), ["sync", "appTransaction", "refresh"])
    }

    func testRestoreDoesNotAskTwiceAndReportsWhatHappened() async {
        backend.app = .verified(originalAppVersion: "1.0", isProduction: false)
        let store = makeStore()
        var outcome = await store.restore()
        XCTAssertEqual(outcome, .nothingFound)
        XCTAssertFalse(backend.calls.contains("refresh"))

        backend.syncError = StoreKitError.userCancelled
        outcome = await store.restore()
        XCTAssertEqual(outcome, .cancelled)

        backend.syncError = URLError(.notConnectedToInternet)
        outcome = await store.restore()
        XCTAssertEqual(outcome, .failed)
    }

    func testCancellingTheSecondPromptKeepsWhatTheSyncFound() async {
        backend.purchase = .owned
        backend.refreshError = StoreKitError.userCancelled
        let store = makeStore()
        let outcome = await store.restore()
        XCTAssertEqual(outcome, .restored)
        XCTAssertEqual(store.status, .purchased)
    }

    func testOfferIsUnavailableWhenTheStoreReturnsNothing() async {
        let store = makeStore()
        await store.loadOffer()
        guard case .unavailable = store.offerPhase else { return XCTFail("\(store.offerPhase)") }
        backend.product = ProOffer(displayPrice: "7,99 €", isFamilyShareable: true)
        await store.loadOffer()
        guard case .ready(let offer) = store.offerPhase else { return XCTFail("\(store.offerPhase)") }
        XCTAssertEqual(offer.displayPrice, "7,99 €")
    }

    // MARK: Early users

    private let oldDownload = ProAppTransaction.verified(originalAppVersion: "1.0.9", isProduction: true)
    private let newDownload = ProAppTransaction.verified(originalAppVersion: "202701050000", isProduction: true)

    private func checkedStatus() async -> ProStatus {
        let store = makeStore()
        await store.refresh()
        return store.status
    }

    func testAnOldDownloadThatHadReadGetsProForGood() async {
        backend.app = oldDownload
        history.evidence = .found
        var status = await checkedStatus()
        XCTAssertEqual(status, .earlyUser)
        XCTAssertEqual(cloud.values[ProEarlyUserMemory.grantedKey], true)

        // The comics and statistics are deleted.
        history.evidence = .none
        status = await checkedStatus()
        XCTAssertEqual(status, .earlyUser)

        // Reinstalled, or another device: only iCloud remembers.
        defaults.removePersistentDomain(forName: suite)
        status = await checkedStatus()
        XCTAssertEqual(status, .earlyUser)
    }

    func testAnOldDownloadThatNeverReadIsFree() async {
        backend.app = oldDownload
        let status = await checkedStatus()
        XCTAssertEqual(status, .free)
        XCTAssertTrue(cloud.values.isEmpty)
    }

    func testANewDownloadWithOldICloudHistoryIsFree() async {
        backend.app = newDownload
        history.evidence = .found
        cloud.values = [ProEarlyUserMemory.grantedKey: true, ProEarlyUserMemory.readingSeenKey: true]
        let status = await checkedStatus()
        XCTAssertEqual(status, .free)
    }

    func testSandboxIsFreeWhateverTheHistory() async {
        backend.app = .verified(originalAppVersion: "1.0", isProduction: false)
        history.evidence = .found
        let status = await checkedStatus()
        XCTAssertEqual(status, .free)
        XCTAssertNil(cloud.values[ProEarlyUserMemory.grantedKey])
    }

    func testHistoryArrivingLateTurnsFreeIntoEarlyUser() async {
        backend.app = oldDownload
        let store = makeStore()
        await store.refresh()
        XCTAssertEqual(store.status, .free)

        history.evidence = .found
        await store.recheckEarlyUser()
        XCTAssertEqual(store.status, .earlyUser)
    }

    func testAChangeWithNothingNewAsksStoreKitNothing() async {
        backend.app = oldDownload
        let store = makeStore()
        await store.refresh()
        let calls = backend.calls.count
        await store.recheckEarlyUser()
        XCTAssertEqual(backend.calls.count, calls)
    }

    func testALibraryNotLoadedYetIsNotLocked() async {
        backend.app = oldDownload
        history.evidence = .notLoaded
        let store = makeStore()
        await store.refresh()
        XCTAssertEqual(store.status, .undetermined)

        history.evidence = .none
        await store.recheckEarlyUser()
        XCTAssertEqual(store.status, .free)
    }

    /// The reading is noted at launch even if StoreKit answers only much later, when a new
    /// reading has overwritten its date.
    func testReadingSeenAtLaunchSurvivesUntilStoreKitAnswers() async {
        history.evidence = .found
        let store = makeStore()
        store.start()
        XCTAssertEqual(defaults.bool(forKey: ProEarlyUserMemory.readingSeenKey), true, "Before any await")
        await store.refresh()
        XCTAssertEqual(store.status, .undetermined)

        history.evidence = .none
        backend.app = oldDownload
        let status = await checkedStatus()
        XCTAssertEqual(status, .earlyUser)
    }

    func testStoreKitUnavailableKeepsAGrantFromICloud() async {
        cloud.values = [ProEarlyUserMemory.grantedKey: true]
        let store = makeStore()
        XCTAssertEqual(store.status, .earlyUser, "Before any check")
        await store.refresh()
        XCTAssertEqual(store.status, .earlyUser)
    }

    func testAChangeFromTheSourceRechecks() async {
        backend.app = oldDownload
        let store = makeStore()
        store.start()
        await store.refresh()
        XCTAssertEqual(store.status, .free)
        history.evidence = .found
        history.subject.send()
        for _ in 0..<100 where store.status != .earlyUser { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.status, .earlyUser)
    }

    func testNothingIsReadWhileProIsNotOnSale() {
        makeStore(onSale: false).start()
        XCTAssertEqual(history.reads, 0)
        XCTAssertTrue(cloud.values.isEmpty)
    }

    // MARK: What counts as reading

    private var gregorian: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    private func day(_ month: Int, _ day: Int, year: Int = 2027) throws -> Date {
        try XCTUnwrap(gregorian.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
    }

    func testStatisticsCountOnlyReadingBeforeTheDate() throws {
        func shows(_ change: (inout ReadingStatsData) -> Void) -> Bool {
            var stats = ReadingStatsData()
            change(&stats)
            return ProReadingEvidence.statsShowReading(stats, calendar: gregorian)
        }
        let before = try day(1, 9)
        let onTheDate = try day(1, 10)
        XCTAssertTrue(shows { $0.addPages(1, on: before, calendar: gregorian) })
        XCTAssertTrue(shows { $0.addFinishedComic(on: before, calendar: gregorian) })
        XCTAssertFalse(shows { $0.addPages(5, on: onTheDate, calendar: gregorian) })
        XCTAssertFalse(shows { $0.addSeconds(60, on: before, calendar: gregorian) })
        XCTAssertFalse(shows { _ in })
    }

    func testTheLibraryCountsOnlyOwnComicsOpenedBeforeTheDate() throws {
        let context = try TestStore.makeContext()
        func add(_ title: String, opened: Date?, lastReadPage: Int32 = 0) {
            let comic = ComicEntity.create(title: title, relativePath: "\(title).cbz", format: .cbz, in: context)
            comic.dateLastOpened = opened
            comic.lastReadPage = lastReadPage
        }
        add("Mai aperto", opened: nil, lastReadPage: 4)
        add("Dopo", opened: try day(1, 10))
        add(DemoComics.titles[0], opened: try day(12, 1, year: 2026))
        XCTAssertFalse(ProReadingEvidence.libraryShowsReading(in: context))
        add("Prima", opened: try day(12, 1, year: 2026))
        XCTAssertTrue(ProReadingEvidence.libraryShowsReading(in: context))
    }
}

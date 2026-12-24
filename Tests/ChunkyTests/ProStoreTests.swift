import StoreKit
import XCTest

private final class FakeProBackend: ProStoreBackend {
    var purchase = ProPurchaseState.none
    var app = ProAppTransaction.unavailable
    var appAfterRefresh: ProAppTransaction?
    var syncError: Error?
    var refreshError: Error?
    var product: ProOffer?
    private(set) var calls: [String] = []

    func purchaseState() async -> ProPurchaseState { calls.append("purchaseState"); return purchase }
    func appTransaction() async -> ProAppTransaction { calls.append("appTransaction"); return app }
    func refreshAppTransaction() async throws {
        calls.append("refresh")
        if let refreshError { throw refreshError }
        if let appAfterRefresh { app = appAfterRefresh }
    }
    func sync() async throws {
        calls.append("sync")
        if let syncError { throw syncError }
    }
    func offer() async throws -> ProOffer? { calls.append("offer"); return product }
    func updates() -> AsyncStream<ProTransaction> {
        calls.append("updates")
        return AsyncStream { $0.finish() }
    }
}

@MainActor
final class ProStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "ProStoreTests"
    private let backend = FakeProBackend()

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeStore(onSale: Bool = true, simulated: ProStatus? = nil) -> ProStore {
        ProStore(backend: backend, onSale: onSale, defaults: defaults, simulated: simulated)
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
}

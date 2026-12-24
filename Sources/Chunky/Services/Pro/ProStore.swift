import Combine
import Foundation
import StoreKit

/// The Pro product as the purchase screen needs it.
struct ProOffer {
    var displayPrice: String
    var isFamilyShareable: Bool
    /// nil only in tests, which can't build a `Product`.
    var product: Product?
}

enum ProOfferPhase {
    case loading
    case unavailable
    case ready(ProOffer)
}

/// A verified transaction of the Pro product.
struct ProTransaction {
    var isRevoked: Bool
    var finish: () async -> Void
}

/// StoreKit, behind a protocol so the store can be tested.
protocol ProStoreBackend {
    func purchaseState() async -> ProPurchaseState
    func appTransaction() async -> ProAppTransaction
    /// Both of these may ask to sign in: only on an explicit "Ripristina".
    func refreshAppTransaction() async throws
    func sync() async throws
    func offer() async throws -> ProOffer?
    func updates() -> AsyncStream<ProTransaction>
}

enum ProRestoreOutcome: Equatable {
    case restored, nothingFound, cancelled, failed
}

/// The app's one answer to "is this person Pro?". Makes no StoreKit call while Pro is not on sale.
@MainActor
final class ProStore: ObservableObject {
    static let productID = "com.scunio.Chunky.pro"
    static let lastKnownKey = "proLastKnownStatus"

    static let shared: ProStore = {
        let onSale = ProEntitlement.isOnSale(Bundle.main.object(forInfoDictionaryKey: "ChunkyProOnSale"))
        #if DEBUG
        let simulated = simulatedStatus(UserDefaults.standard.string(forKey: simulationKey))
        #else
        let simulated: ProStatus? = nil
        #endif
        // UI tests neither read nor leave anything in iCloud.
        let cloud = CommandLine.arguments.contains("--uitesting") ? nil : NSUbiquitousKeyValueStore.default
        return ProStore(backend: StoreKitProBackend(productID: productID), onSale: onSale,
                        evidence: AppReadingEvidence(), cloudFlags: cloud, simulated: simulated)
    }()

    #if DEBUG
    /// Launch argument, DEBUG builds only: `-chunkyProSimulate free|pro|early`. Puts Pro on sale
    /// with that status, without StoreKit deciding and without remembering it.
    static let simulationKey = "chunkyProSimulate"

    /// DEBUG only, with the above: `-chunkyProSimulatePurchase YES` buys Pro a moment after
    /// the purchase screen appears, for the UI tests where StoreKit isn't available.
    static let simulatedPurchaseKey = "chunkyProSimulatePurchase"

    func simulatePurchaseIfRequested() async {
        guard isSimulated, !isPro, defaults.bool(forKey: Self.simulatedPurchaseKey) else { return }
        try? await Task.sleep(for: .seconds(1))
        await handle(ProTransaction(isRevoked: false, finish: {}))
    }

    static func simulatedStatus(_ value: String?) -> ProStatus? {
        switch value {
        case "free": .free
        case "pro": .purchased
        case "early": .earlyUser
        default: nil
        }
    }
    #endif

    let isOnSale: Bool
    @Published private(set) var status: ProStatus
    @Published private(set) var offerPhase = ProOfferPhase.loading

    var isPro: Bool { status.isPro }

    private let backend: ProStoreBackend
    private let defaults: UserDefaults
    private let cutoff: ProCutoff
    private let isSimulated: Bool
    private let evidence: ProEvidenceSource
    private let memory: ProEarlyUserMemory
    private var updatesTask: Task<Void, Never>?
    private var evidenceObserver: AnyCancellable?
    /// What the last check decided on: a later change that leaves it alone asks nothing.
    private var checkedHistory: History?
    /// Bumped by a purchase, so that a check started before it can't undo it.
    private var generation = 0

    init(backend: ProStoreBackend,
         onSale: Bool,
         defaults: UserDefaults = .standard,
         cutoff: ProCutoff = .current,
         evidence: ProEvidenceSource? = nil,
         cloudFlags: ProCloudFlags? = nil,
         simulated: ProStatus? = nil) {
        self.backend = backend
        self.defaults = defaults
        self.cutoff = cutoff
        self.evidence = evidence ?? NoProEvidence()
        memory = ProEarlyUserMemory(defaults: defaults, cloud: cloudFlags)
        isSimulated = simulated != nil
        isOnSale = onSale || simulated != nil
        if let simulated {
            status = simulated
        } else if onSale {
            status = defaults.string(forKey: Self.lastKnownKey).flatMap(ProStatus.init)
                ?? (memory.isGranted ? .earlyUser : .undetermined)
        } else {
            status = .notOnSale
        }
    }

    deinit {
        updatesTask?.cancel()
    }

    /// At launch: listen for transactions made elsewhere (Ask to Buy, another device, family
    /// sharing, refunds) and check where we stand.
    func start() {
        guard isOnSale, updatesTask == nil else { return }
        if !isSimulated {
            // Now, before the reader can open anything: opening a comic overwrites
            // `dateLastOpened`. Kept whatever StoreKit ends up saying.
            _ = history()
            evidenceObserver = evidence.changes.sink { [weak self] in
                Task { await self?.recheckEarlyUser() }
            }
        }
        let updates = backend.updates()
        updatesTask = Task { [weak self] in
            for await transaction in updates {
                await self?.handle(transaction)
            }
        }
        Task { await refresh() }
    }

    func refresh() async {
        guard isOnSale, !isSimulated else { return }
        let startedAt = generation
        let purchased = await backend.purchaseState()
        let appTransaction = await backend.appTransaction()
        guard startedAt == generation else { return }
        // Read after the awaits, so a slow check can't apply what was true before them.
        let history = history()
        checkedHistory = history
        apply(ProEntitlement.resolve(
            onSale: true,
            purchased: purchased,
            appTransaction: appTransaction,
            evidence: history.evidence,
            isGranted: history.isGranted,
            lastKnown: defaults.string(forKey: Self.lastKnownKey).flatMap(ProStatus.init),
            cutoff: cutoff
        ))
    }

    /// History arrived late (iCloud) or something was read: check again if it matters.
    func recheckEarlyUser() async {
        guard isOnSale, !isSimulated, status != .purchased, status != .earlyUser else { return }
        guard history() != checkedHistory else { return }
        await refresh()
    }

    private struct History: Equatable {
        var evidence: ProReadingEvidence
        var isGranted: Bool
    }

    private func history() -> History {
        if memory.hasSeenReading { return History(evidence: .found, isGranted: memory.isGranted) }
        let current = evidence.readingEvidence()
        if current == .found { memory.rememberReading() }
        return History(evidence: current, isGranted: memory.isGranted)
    }

    /// A verified transaction, from the purchase button or from `Transaction.updates`.
    func handle(_ transaction: ProTransaction) async {
        if transaction.isRevoked {
            await refresh()
        } else {
            generation += 1
            apply(.purchased)
        }
        await transaction.finish()
    }

    func loadOffer() async {
        guard isOnSale else { return }
        if case .ready = offerPhase { return }
        offerPhase = .loading
        // An empty answer without an error is as unavailable as an error.
        if let offer = try? await backend.offer() {
            offerPhase = .ready(offer)
        } else {
            offerPhase = .unavailable
        }
    }

    /// "Ripristina": asks the App Store again, early-user status included.
    func restore() async -> ProRestoreOutcome {
        guard isOnSale else { return .nothingFound }
        do {
            try await backend.sync()
            if await backend.appTransaction() == .unavailable {
                try await backend.refreshAppTransaction()
            }
        } catch StoreKitError.userCancelled {
            // A second prompt may be the one cancelled: what the sync found still counts.
            await refresh()
            return status == .purchased || status == .earlyUser ? .restored : .cancelled
        } catch {
            AppLog.log("Pro: restore failed: \(error)")
            await refresh()
            return status == .purchased || status == .earlyUser ? .restored : .failed
        }
        await refresh()
        return status == .purchased || status == .earlyUser ? .restored : .nothingFound
    }

    private func apply(_ newStatus: ProStatus) {
        if !isSimulated, newStatus.isWorthRemembering {
            defaults.set(newStatus.rawValue, forKey: Self.lastKnownKey)
            if newStatus == .earlyUser { memory.grant() }
        }
        if status != newStatus {
            status = newStatus
        }
    }
}

struct StoreKitProBackend: ProStoreBackend {
    let productID: String

    func purchaseState() async -> ProPurchaseState {
        // No filter on `ownershipType`: a purchase shared by the family counts.
        for await result in StoreKit.Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.productID == productID,
               transaction.revocationDate == nil {
                return .owned
            }
        }
        if case .verified(let transaction) = await StoreKit.Transaction.latest(for: productID),
           transaction.revocationDate != nil {
            return .revoked
        }
        return .none
    }

    func appTransaction() async -> ProAppTransaction {
        do {
            guard case .verified(let app) = try await AppTransaction.shared else { return .unavailable }
            #if compiler(>=6.1)
            // Logged to understand early users across platforms, never decided on.
            if #available(iOS 18.4, macOS 15.4, tvOS 18.4, *) {
                AppLog.log("Pro: first download \(app.originalAppVersion) on \(app.originalPlatform.rawValue)")
            }
            #endif
            return .verified(originalAppVersion: app.originalAppVersion, isProduction: app.environment == .production)
        } catch {
            AppLog.log("Pro: app transaction unavailable: \(error)")
            return .unavailable
        }
    }

    func refreshAppTransaction() async throws {
        _ = try await AppTransaction.refresh()
    }

    func sync() async throws {
        try await AppStore.sync()
    }

    func offer() async throws -> ProOffer? {
        guard let product = try await Product.products(for: [productID]).first else { return nil }
        return ProOffer(displayPrice: product.displayPrice,
                        isFamilyShareable: product.isFamilyShareable,
                        product: product)
    }

    func updates() -> AsyncStream<ProTransaction> {
        AsyncStream { continuation in
            let task = Task {
                for await result in StoreKit.Transaction.updates {
                    if let transaction = transaction(from: result) {
                        continuation.yield(transaction)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Unverified transactions and other products are ignored.
    func transaction(from result: VerificationResult<StoreKit.Transaction>) -> ProTransaction? {
        guard case .verified(let transaction) = result, transaction.productID == productID else { return nil }
        return ProTransaction(isRevoked: transaction.revocationDate != nil, finish: { await transaction.finish() })
    }
}

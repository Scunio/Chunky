import Foundation

/// Who has Chunky Pro, and why. Pure: StoreKit's answers come in as plain values.
enum ProStatus: String, Equatable, CaseIterable {
    /// Pro is not on sale: everything is open.
    case notOnSale
    case purchased
    /// Downloaded Chunky before Pro went on sale and had read something with it before
    /// `ProReadingEvidence.readBefore`.
    case earlyUser
    case free
    /// On sale, but StoreKit has not said anything yet and nothing is remembered: nothing is
    /// locked, and the purchase screen still offers Pro.
    case undetermined

    var isPro: Bool { self != .free }

    /// Only what StoreKit established is worth remembering for when it can't answer. Keeping
    /// `notOnSale` would hand Pro to everyone who ran a build with the switch off.
    var isWorthRemembering: Bool {
        switch self {
        case .purchased, .earlyUser, .free: true
        case .notOnSale, .undetermined: false
        }
    }
}

/// What StoreKit says about the Pro product (verified transactions only).
enum ProPurchaseState: Equatable {
    /// In `Transaction.currentEntitlements`, bought or shared by the family.
    case owned
    /// Refunded, or no longer shared by the family.
    case revoked
    case none
}

/// What StoreKit says about the download of the app itself.
enum ProAppTransaction: Equatable {
    case verified(originalAppVersion: String, isProduction: Bool)
    /// Error, offline, not signed in, or unverified.
    case unavailable
}

/// Where the free era ends.
struct ProCutoff: Equatable {
    /// First build that sells Pro: compared with an `originalAppVersion` without dots
    /// (`CFBundleVersion`, iOS and tvOS).
    var firstProBuild: Int64
    /// First version that sells Pro: compared with a dotted one (`CFBundleShortVersionString`,
    /// macOS).
    var firstProVersion: [Int]

    /// Every free build is dated 23 December 2026 or earlier; `release-appstore.sh` numbers
    /// builds with their UTC time and refuses one that sells Pro without being above this.
    static let current = ProCutoff(firstProBuild: 202_612_240_000, firstProVersion: [1, 1, 0])

    /// The format decides, not the platform running the code: Apple doesn't say what someone who
    /// first downloaded on another platform gets.
    func isEarlier(_ originalAppVersion: String) -> Bool {
        guard originalAppVersion.contains(".") else {
            guard let build = Int64(originalAppVersion) else { return false }
            return build < firstProBuild
        }
        let parts = originalAppVersion.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        let version = parts.compactMap { $0 }
        guard version.count == parts.count else { return false }
        let length = max(version.count, firstProVersion.count)
        func padded(_ numbers: [Int]) -> [Int] { numbers + Array(repeating: 0, count: length - numbers.count) }
        return padded(version).lexicographicallyPrecedes(padded(firstProVersion))
    }
}

enum ProEntitlement {
    /// - Parameters:
    ///   - evidence: what this Apple Account is known to have read before `readBefore`.
    ///   - isGranted: the early-user status was established once, here or on another device.
    ///     It stands in for the reading evidence, never for the download check.
    static func resolve(onSale: Bool,
                        purchased: ProPurchaseState,
                        appTransaction: ProAppTransaction,
                        evidence: ProReadingEvidence,
                        isGranted: Bool,
                        lastKnown: ProStatus?,
                        cutoff: ProCutoff = .current) -> ProStatus {
        guard onSale else { return .notOnSale }
        if purchased == .owned { return .purchased }
        let remembered = lastKnown.flatMap { $0.isWorthRemembering ? $0 : nil }
        switch appTransaction {
        case let .verified(originalAppVersion, isProduction):
            // In sandbox (TestFlight, App Review) the version is always "1.0": without the
            // environment check every tester would be an early user.
            guard isProduction, cutoff.isEarlier(originalAppVersion) else { return .free }
            if isGranted { return .earlyUser }
            switch evidence {
            case .found: return .earlyUser
            case .none: return .free
            // The library isn't there yet: nothing new is decided.
            case .notLoaded:
                return remembered == .earlyUser || remembered == .free ? remembered ?? .undetermined : .undetermined
            }
        case .unavailable:
            // Keep what was known, never lock on a failure. A refund is not a failure. A
            // remembered "free" stands: it may come from a download that doesn't qualify.
            if isGranted, remembered != .free { return .earlyUser }
            if purchased == .revoked, remembered == nil || remembered == .purchased { return .free }
            return remembered ?? .undetermined
        }
    }

    /// The Info.plist value of the switch arrives as a string; anything but a yes is off.
    static func isOnSale(_ plistValue: Any?) -> Bool {
        if let flag = plistValue as? Bool { return flag }
        guard let text = plistValue as? String else { return false }
        return ["YES", "TRUE", "1"].contains(text.uppercased())
    }
}

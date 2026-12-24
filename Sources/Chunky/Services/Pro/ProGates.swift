import CoreData
import Foundation

// The decisions behind each Pro gate. All of them ask `isPro`, never whether Pro is on sale:
// while it isn't, `ProStore.isPro` is true and nothing is gated.

/// Free: one server, and no cloud drive. Only *creating* one is gated: editing, browsing, scanning, downloading and
/// the accounts arriving through iCloud never are.
enum ServerLimitPolicy {
    /// Linked folders (`.folder`) are not servers: always free, never counted.
    static func canAdd(_ kind: RemoteAccountKind, existing: [RemoteAccountKind], isPro: Bool) -> Bool {
        // Cloud drives are Pro even as the first account.
        if kind.cloudProvider != nil { return isPro }
        return isPro || kind == .folder || existing.allSatisfy { $0 == .folder }
    }

    /// The same, against the accounts in the library right now.
    @MainActor
    static func canAdd(_ kind: RemoteAccountKind, in context: NSManagedObjectContext) -> Bool {
        let accounts = (try? context.fetch(RemoteAccountEntity.fetchRequest())) ?? []
        return canAdd(kind, existing: accounts.map(\.kind), isPro: ProStore.shared.isPro)
    }
}

/// The image settings the reader applies: the stored preferences, switched off without Pro (and
/// kept, to come back with it). Every reader path goes through this, prefetch included, so that
/// their cache keys match. Cropping white borders is free and doesn't pass through here.
struct EffectiveImageOptions: Equatable {
    let upscaling: Bool
    let autoTintContrast: Bool

    init(isPro: Bool, storedUpscaling: Bool, storedTintContrast: Bool) {
        upscaling = isPro && storedUpscaling
        autoTintContrast = isPro && storedTintContrast
    }
}

/// Statistics are recorded for everyone; only showing them is Pro, and only where the purchase
/// screen lists them.
enum StatisticsGate {
    static func isShown(isPro: Bool, on platform: ProPlatform = .current) -> Bool {
        isPro || !ProFeature.available(on: platform).contains(.statistics)
    }
}

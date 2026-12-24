import Foundation
import Testing

struct ProGatesTests {
    @Test func freeAllowsTheFirstServerOnly() {
        #expect(ServerLimitPolicy.canAdd(.komga, existing: [], isPro: false))
        #expect(!ServerLimitPolicy.canAdd(.komga, existing: [.smb], isPro: false))
        #expect(!ServerLimitPolicy.canAdd(.smb, existing: [.opds, .webdav, .kavita], isPro: false))
        #expect(ServerLimitPolicy.canAdd(.smb, existing: [.opds, .webdav, .kavita], isPro: true))
    }

    @Test func linkedFoldersAreNeitherCountedNorGated() {
        #expect(ServerLimitPolicy.canAdd(.smb, existing: [.folder, .folder], isPro: false))
        #expect(ServerLimitPolicy.canAdd(.folder, existing: [.smb, .komga], isPro: false))
    }

    /// Accounts arriving through iCloud can exceed the limit: the policy only answers about new
    /// ones, so it never has a say on using those.
    @Test func syncedAccountsOverTheLimitOnlyStopNewOnes() {
        let synced: [RemoteAccountKind] = [.smb, .komga, .jellyfin]
        for kind in RemoteAccountKind.addOrder {
            #expect(ServerLimitPolicy.canAdd(kind, existing: synced, isPro: false) == (kind == .folder))
        }
    }

    @Test(arguments: [false, true], [false, true])
    func imageOptionsNeedPro(upscaling: Bool, tint: Bool) {
        let free = EffectiveImageOptions(isPro: false, storedUpscaling: upscaling, storedTintContrast: tint)
        #expect(!free.upscaling)
        #expect(!free.autoTintContrast)
        let pro = EffectiveImageOptions(isPro: true, storedUpscaling: upscaling, storedTintContrast: tint)
        #expect(pro.upscaling == upscaling)
        #expect(pro.autoTintContrast == tint)
    }

    @Test func everythingIsOpenWhileProIsNotOnSale() {
        #expect(ProStatus.notOnSale.isPro)
        #expect(ProStatus.undetermined.isPro)
    }

    @Test func statisticsNeedProOnlyWhereTheScreenSellsThem() {
        #expect(!StatisticsGate.isShown(isPro: false, on: .iOS))
        #expect(!StatisticsGate.isShown(isPro: false, on: .macOS))
        #expect(StatisticsGate.isShown(isPro: false, on: .tvOS))
        #expect(StatisticsGate.isShown(isPro: true, on: .iOS))
    }

    @Test func streakCardFallsBackToClassicWithoutPro() {
        let streak = LibraryHeaderCardStyle.streak.rawValue
        #expect(LibraryHeaderCardStyle.effective(rawValue: streak, isPro: false) == .classic)
        #expect(LibraryHeaderCardStyle.effective(rawValue: streak, isPro: true) == .streak)
        for style in LibraryHeaderCardStyle.allCases where style != .streak {
            #expect(LibraryHeaderCardStyle.effective(rawValue: style.rawValue, isPro: false) == style)
        }
    }
}

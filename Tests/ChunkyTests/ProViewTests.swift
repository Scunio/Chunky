import XCTest

final class ProViewTests: XCTestCase {
    func testBenefitsByPlatform() {
        XCTAssertEqual(ProFeature.available(on: .iOS), [.unlimitedServers, .imageQuality, .statistics, .widgets, .appIcons, .textEPUB])
        XCTAssertEqual(ProFeature.available(on: .macOS), [.unlimitedServers, .imageQuality, .statistics, .textEPUB])
        XCTAssertEqual(ProFeature.available(on: .tvOS), [.unlimitedServers, .imageQuality])
    }

    func testBenefitsByConfiguration() {
        let all = ProFeatureConfiguration(hasAlternateIcons: true, hasTrackers: true,
                                          hasCloudAccounts: true, hasTextEPUB: true)
        XCTAssertEqual(ProFeature.available(on: .iOS, configuration: all), ProFeature.allCases)
        XCTAssertEqual(ProFeature.available(on: .macOS, configuration: all),
                       [.unlimitedServers, .imageQuality, .statistics, .trackers, .cloudAccounts, .textEPUB])
        XCTAssertEqual(ProFeature.available(on: .tvOS, configuration: all), [.unlimitedServers, .imageQuality])
    }

    func testViewStateMapping() {
        let ready = ProOfferPhase.ready(ProOffer(displayPrice: "7,99 €", isFamilyShareable: true))
        func state(_ status: ProStatus, _ offer: ProOfferPhase, _ notice: ProViewState.Notice? = nil) -> ProViewState {
            .make(status: status, offer: offer, notice: notice)
        }
        XCTAssertEqual(state(.free, .loading), .loading)
        XCTAssertEqual(state(.free, .unavailable), .unavailable)
        XCTAssertEqual(state(.free, ready), .offer(price: "7,99 €", familyShareable: true, notice: nil))
        for notice in [ProViewState.Notice.pendingApproval, .cancelled, .failed, .nothingToRestore] {
            XCTAssertEqual(state(.free, ready, notice), .offer(price: "7,99 €", familyShareable: true, notice: notice))
        }
        XCTAssertEqual(state(.undetermined, ready), .offer(price: "7,99 €", familyShareable: true, notice: nil))
        XCTAssertEqual(state(.purchased, .unavailable), .alreadyPro)
        XCTAssertEqual(state(.earlyUser, .loading), .included)
    }
}

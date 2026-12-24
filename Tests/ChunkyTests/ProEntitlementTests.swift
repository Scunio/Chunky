import XCTest

final class ProEntitlementTests: XCTestCase {
    private let cutoff = ProCutoff(firstProBuild: 202_701_010_000, firstProVersion: [1, 1, 0])

    private func resolve(onSale: Bool = true,
                         purchased: ProPurchaseState = .none,
                         _ appTransaction: ProAppTransaction,
                         lastKnown: ProStatus? = nil) -> ProStatus {
        ProEntitlement.resolve(onSale: onSale, purchased: purchased, appTransaction: appTransaction,
                               lastKnown: lastKnown, cutoff: cutoff)
    }

    private func production(_ version: String) -> ProAppTransaction {
        .verified(originalAppVersion: version, isProduction: true)
    }

    func testEarlyUsersByTheFormatOfTheOriginalVersion() {
        let cases: [(String, ProStatus)] = [
            ("6", .earlyUser), ("202612010000", .earlyUser),
            ("202701010000", .free), ("202702010000", .free),
            ("1.0.9", .earlyUser), ("1.0.27", .earlyUser), ("1.0", .earlyUser),
            ("1.1.0", .free), ("1.1", .free), ("1.10.0", .free), ("2.0", .free),
            ("", .free), ("abc", .free), ("1.a", .free)
        ]
        for (version, expected) in cases {
            XCTAssertEqual(resolve(production(version)), expected, version)
        }
    }

    func testSandboxIsNeverAnEarlyUser() {
        XCTAssertEqual(resolve(.verified(originalAppVersion: "1.0", isProduction: false)), .free)
        XCTAssertEqual(resolve(purchased: .owned, .verified(originalAppVersion: "1.0", isProduction: false)), .purchased)
    }

    /// `owned` is any current entitlement, a family-shared one included.
    func testPurchaseAndRevocation() {
        XCTAssertEqual(resolve(purchased: .owned, production("202702010000")), .purchased)
        XCTAssertEqual(resolve(purchased: .owned, .unavailable), .purchased)
        XCTAssertEqual(resolve(purchased: .revoked, production("202702010000")), .free)
        XCTAssertEqual(resolve(purchased: .revoked, production("6")), .earlyUser)
        XCTAssertEqual(resolve(purchased: .revoked, .unavailable, lastKnown: .purchased), .free)
        XCTAssertEqual(resolve(purchased: .revoked, .unavailable), .free)
        XCTAssertEqual(resolve(purchased: .revoked, .unavailable, lastKnown: .earlyUser), .earlyUser)
    }

    func testAFailureKeepsTheLastKnownState() {
        XCTAssertEqual(resolve(.unavailable, lastKnown: .purchased), .purchased)
        XCTAssertEqual(resolve(.unavailable, lastKnown: .earlyUser), .earlyUser)
        XCTAssertEqual(resolve(.unavailable, lastKnown: .free), .free)
        XCTAssertEqual(resolve(.unavailable), .undetermined)
        XCTAssertEqual(resolve(.unavailable, lastKnown: .notOnSale), .undetermined)
        XCTAssertTrue(ProStatus.undetermined.isPro, "Never lock on a failure")
    }

    func testSwitchOffUnlocksEverything() {
        for purchased in [ProPurchaseState.owned, .revoked, .none] {
            for lastKnown in ProStatus.allCases {
                let status = resolve(onSale: false, purchased: purchased, production("202702010000"), lastKnown: lastKnown)
                XCTAssertEqual(status, .notOnSale)
                XCTAssertTrue(status.isPro)
            }
        }
    }

    func testSwitchValue() {
        for value in ["YES", "yes", "TRUE", "1"] { XCTAssertTrue(ProEntitlement.isOnSale(value), value) }
        for value in ["NO", "", "0", "$(CHUNKY_PRO_ON_SALE)"] { XCTAssertFalse(ProEntitlement.isOnSale(value), value) }
        XCTAssertFalse(ProEntitlement.isOnSale(nil))
    }

    private var repository: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    func testTheCommittedSwitchIsOff() throws {
        let config = try String(contentsOf: repository.appendingPathComponent("Config/Services.xcconfig"), encoding: .utf8)
        XCTAssertTrue(config.split(separator: "\n").contains("CHUNKY_PRO_ON_SALE = NO"))
    }

    func testTheStoreKitFileMatchesTheProduct() throws {
        let data = try Data(contentsOf: repository.appendingPathComponent("Config/Chunky.storekit"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let product = try XCTUnwrap((root["products"] as? [[String: Any]])?.first)
        XCTAssertEqual(product["productID"] as? String, "com.scunio.Chunky.pro")
        XCTAssertEqual(product["type"] as? String, "NonConsumable")
        XCTAssertEqual(product["displayPrice"] as? String, "7.99")
        XCTAssertEqual(product["familyShareable"] as? Bool, true)
    }
}

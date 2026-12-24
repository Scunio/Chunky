import XCTest

#if os(iOS)
import StoreKitTest

/// The purchase screen with the real product of `Config/Chunky.storekit`. Its attachment is the
/// screenshot App Store review asks for with the in-app purchase.
final class ProPurchaseUITests: XCTestCase {
    private var session: SKTestSession?

    override func setUpWithError() throws {
        continueAfterFailure = false
        let configuration = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Config/Chunky.storekit")
        let session = try SKTestSession(contentsOf: configuration)
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        self.session = session
    }

    override func tearDown() {
        session?.clearTransactions()
        session = nil
        super.tearDown()
    }

    func testPurchaseScreenOffersProAndSellsIt() {
        let app = XCUIApplication()
        app.launchArguments += [
            "--uitesting", "-AppleLanguages", "(it)", "-AppleLocale", "it_IT", "-appLanguage", "italian",
            // Puts Pro on sale for a DEBUG build, whatever the switch says.
            "-chunkyProSimulate", "free"
        ]
        app.launch()
        app.activate()
        // A fresh install opens on the welcome pages.
        for _ in 0..<6 {
            if app.buttons["Impostazioni"].isHittable { break }
            for title in ["Salta", "Avanti", "Inizia", "Fine", "Chiudi"] where app.buttons[title].isHittable {
                app.buttons[title].tap()
                break
            }
        }
        let settings = app.buttons["Impostazioni"]
        XCTAssertTrue(settings.waitForExistence(timeout: 60), app.debugDescription)
        settings.tap()
        let row = app.descendants(matching: .any).matching(identifier: "settings.pro").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), app.debugDescription)
        row.tap()

        let buy = app.buttons["pro.buy"]
        XCTAssertTrue(buy.waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(buy.label.contains("7,99"), buy.label)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "pro-purchase-screen"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        // Under the fold of the iPad's sheet, where a row exists only once scrolled to.
        if !app.buttons["pro.restore"].exists { app.swipeUp() }
        XCTAssertTrue(app.buttons["pro.restore"].waitForExistence(timeout: 5), app.debugDescription)

        if !buy.isHittable { app.swipeDown() }
        buy.tap()
        XCTAssertTrue(app.staticTexts["Hai già Chunky Pro"].waitForExistence(timeout: 30), app.debugDescription)
    }
}
#endif

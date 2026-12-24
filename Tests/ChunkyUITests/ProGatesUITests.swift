#if os(iOS)
import XCTest

/// The gates as a free user meets them, with Pro on sale. The seeded library has one server, so
/// the free limit is already reached.
final class ProGatesUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "--uitesting", "--uitesting-reset", "--uitesting-seed-remote",
            "-AppleLanguages", "(it)", "-AppleLocale", "it_IT", "-appLanguage", "italian",
            "-chunkyProSimulate", "free"
        ]
        app.launch()
        app.activate()
        return app
    }

    func testASecondServerOpensThePurchaseScreen() {
        let app = launch()
        let addMenu = app.buttons["library.addMenu"]
        XCTAssertTrue(addMenu.waitForExistence(timeout: 60), app.debugDescription)
        addMenu.tap()
        let kavita = app.buttons["Kavita"]
        XCTAssertTrue(kavita.waitForExistence(timeout: 10), app.debugDescription)
        kavita.tap()

        XCTAssertTrue(app.buttons["pro.restore"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.secureTextFields["Chiave API"].exists)
    }

    func testStatisticsAndImageQualityOpenThePurchaseScreen() {
        let app = launch()
        let settings = app.buttons["Impostazioni"]
        XCTAssertTrue(settings.waitForExistence(timeout: 60), app.debugDescription)
        settings.tap()

        let statistics = app.descendants(matching: .any).matching(identifier: "settings.stats").firstMatch
        XCTAssertTrue(statistics.waitForExistence(timeout: 15), app.debugDescription)
        statistics.tap()
        XCTAssertTrue(app.buttons["pro.restore"].waitForExistence(timeout: 15), app.debugDescription)
        app.navigationBars["Chunky Pro"].buttons.firstMatch.tap()

        let appearance = app.buttons["Aspetto"]
        XCTAssertTrue(appearance.waitForExistence(timeout: 15), app.debugDescription)
        appearance.tap()
        let locked = app.descendants(matching: .any).matching(identifier: "pro.locked").firstMatch
        XCTAssertTrue(locked.waitForExistence(timeout: 15), app.debugDescription)
        for _ in 0..<4 where !locked.isHittable { app.swipeUp() }
        locked.tap()
        XCTAssertTrue(app.buttons["pro.restore"].waitForExistence(timeout: 15), app.debugDescription)
    }
}
#endif

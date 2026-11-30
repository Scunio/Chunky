import XCTest

#if os(iOS)

/// The comic open when iOS ends the app in the background (device switched off, memory
/// pressure) opens again at the next launch, instead of the library.
final class ReaderRestoreUITests: XCTestCase {
    private let common = [
        "--uitesting", "--uitesting-seed",
        "-AppleLanguages", "(it)",
        "-AppleLocale", "it_IT"
    ]

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testOpenComicReopensAfterTermination() {
        let app = XCUIApplication()
        // The reset clears a comic remembered by a previous run.
        app.launchArguments = common + ["--uitesting-reset"]
        app.launch()
        var comic = app.buttons[UITestSeedNames.comic]
        if !comic.waitForExistence(timeout: 15) {
            // Same as `ReaderLayoutUITests`: on a clean container the fixture appears on the
            // next launch.
            app.terminate()
            app.launchArguments = common
            app.launch()
            comic = app.buttons[UITestSeedNames.comic]
            XCTAssertTrue(comic.waitForExistence(timeout: 30),
                          "Il fumetto di test non è comparso in libreria: il seeding non ha funzionato")
        }
        comic.tap()
        let page = app.descendants(matching: .any).matching(identifier: UITestSeedNames.page).firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 30), "Il lettore non si è aperto")
        // The reader remembers the comic a few seconds after opening it.
        Thread.sleep(forTimeInterval: 5)

        // Background, then ended by the system.
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 1)
        app.terminate()

        app.launchArguments = common + ["--uitesting-restore-reader"]
        app.launch()
        let reopened = app.descendants(matching: .any).matching(identifier: UITestSeedNames.page).firstMatch
        XCTAssertTrue(reopened.waitForExistence(timeout: 30),
                      "Al riavvio il fumetto aperto non è stato riaperto")
        add(XCTAttachment(screenshot: app.screenshot()))
    }
}

#endif

#if os(iOS)
import XCTest

/// Text EPUBs: opening, turning pages, resuming, contents and settings; without Pro, the
/// purchase screen.
final class TextReaderUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func launch(_ app: XCUIApplication, pro: String, reset: Bool = true) {
        app.launchArguments = [
            "--uitesting", "--uitesting-seed-text",
            "-AppleLanguages", "(it)", "-AppleLocale", "it_IT", "-appLanguage", "italian",
            "-chunkyProSimulate", pro
        ] + (reset ? ["--uitesting-reset"] : [])
        app.launch()
        app.activate()
    }

    /// The fixture may be written after the first scan: then a relaunch finds it.
    private func openBook(_ app: XCUIApplication) {
        var book = app.buttons["uitest-book"]
        if !book.waitForExistence(timeout: 20) {
            app.terminate()
            app.launchArguments.removeAll { $0 == "--uitesting-reset" }
            app.launch()
            book = app.buttons["uitest-book"]
            XCTAssertTrue(book.waitForExistence(timeout: 30), app.debugDescription)
        }
        book.tap()
    }

    private func position(_ app: XCUIApplication) -> Int {
        let label = app.staticTexts["textReader.position"].label
        return Int(label.split(separator: " ").dropFirst().first ?? "") ?? -1
    }

    private func wait(_ app: XCUIApplication, for condition: () -> Bool) {
        for _ in 0..<40 where !condition() { usleep(250_000) }
        XCTAssertTrue(condition(), app.debugDescription)
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func text(_ app: XCUIApplication, containing part: String) -> XCUIElement {
        app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    private func openChapter(_ title: String, in app: XCUIApplication) {
        app.buttons["textReader.contents"].tap()
        let chapter = app.buttons[title]
        XCTAssertTrue(chapter.waitForExistence(timeout: 10), app.debugDescription)
        chapter.tap()
    }

    func testReadingResumesWhereItStopped() {
        let app = XCUIApplication()
        launch(app, pro: "pro")
        openBook(app)

        XCTAssertTrue(app.buttons["textReader.next"].waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(text(app, containing: "Capitolo primo").waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(text(app, containing: "ESEGUITO").exists, "Il JavaScript del libro è stato eseguito")
        XCTAssertEqual(position(app), 1)
        attach("epub-first-page")

        app.buttons["textReader.next"].tap()
        wait(app) { position(app) > 1 }
        let second = position(app)
        attach("epub-second-page")
        // A tap on the right side of the page turns it too. A screen holds less than a
        // position, so it takes a couple.
        for _ in 0..<2 { app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        wait(app) { position(app) > second }
        let reached = position(app)

        app.buttons["textReader.close"].tap()
        XCTAssertTrue(app.buttons["uitest-book"].waitForExistence(timeout: 15), app.debugDescription)
        app.terminate()
        launch(app, pro: "pro", reset: false)
        if !app.buttons["textReader.next"].waitForExistence(timeout: 8) { openBook(app) }
        XCTAssertTrue(app.buttons["textReader.next"].waitForExistence(timeout: 30), app.debugDescription)
        wait(app) { position(app) == reached }

        // Back first: on a big screen the page turns above already reach the second chapter.
        openChapter("Capitolo primo", in: app)
        wait(app) { position(app) < reached }
        let start = position(app)
        openChapter("Capitolo secondo", in: app)
        wait(app) { position(app) > start }

        app.buttons["textReader.settings"].tap()
        XCTAssertTrue(app.staticTexts["Dimensione testo: 19"].waitForExistence(timeout: 10), app.debugDescription)
        attach("epub-settings")
    }

    func testWithoutProTheBookOpensThePurchaseScreen() {
        let app = XCUIApplication()
        launch(app, pro: "free")
        openBook(app)
        XCTAssertTrue(app.buttons["pro.restore"].waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertFalse(app.buttons["textReader.next"].exists)
        attach("epub-purchase")
    }
}
#endif

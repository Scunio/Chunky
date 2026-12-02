import XCTest

#if os(iOS)

/// A protected comic asks for the passcode when opened, and again after the app went to the
/// background ("Quando lascio Chunky" set to "Blocca subito") — the session unlock must not
/// survive leaving the app, or the protection would last only until the first unlock.
final class ProtectedComicsUITests: XCTestCase {
    private let passcode = "1234"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    /// The passcode (Keychain) and the protected set outlive the app: left behind, they would put
    /// the shared landmark comic behind the gate for the next suites (`ReaderLayoutUITests` opens
    /// it without a passcode). A reset launch clears both.
    override func tearDown() {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--uitesting-reset", "-AppleLanguages", "(it)", "-AppleLocale", "it_IT"]
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 20)
        app.terminate()
        super.tearDown()
    }

    private func launchWithSeededComic() -> XCUIApplication {
        let app = XCUIApplication()
        let common = [
            "--uitesting", "--uitesting-seed",
            "-AppleLanguages", "(it)",
            "-AppleLocale", "it_IT"
            // No auto-lock trigger on purpose: protected comics must lock again on leaving
            // the app with the default setting ("Non fare nulla") too.
        ]
        // The reset clears the passcode and the protected set a previous run left behind.
        app.launchArguments = common + ["--uitesting-reset"]
        app.launch()

        // Same as `ReaderLayoutUITests`: on a clean container the fixture is written after the
        // first scan, so it appears on the next launch. Without the reset this time, or the
        // relaunch would wipe the fixture again.
        var comic = app.buttons[UITestSeedNames.comic]
        if !comic.waitForExistence(timeout: 15) {
            app.terminate()
            app.launchArguments = common
            app.launch()
            comic = app.buttons[UITestSeedNames.comic]
            XCTAssertTrue(comic.waitForExistence(timeout: 30),
                          "Il fumetto di test non è comparso in libreria: il seeding non ha funzionato")
        }
        return app
    }

    private func enterPasscode(in app: XCUIApplication) {
        let field = app.secureTextFields["Codice"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "Il campo del codice non è comparso")
        field.tap()
        field.typeText(passcode)
        app.buttons["Sblocca"].tap()
    }

    func testProtectedComicAsksForPasscodeAfterBackground() {
        let app = launchWithSeededComic()
        let comic = app.buttons[UITestSeedNames.comic]

        // Protect it: no passcode yet, so the passcode setup comes first.
        let protect = app.buttons["Proteggi con codice"]
        // On a cold simulator the first long press can land before the grid settles and open
        // nothing: one more try before failing.
        for _ in 0..<2 where !protect.exists {
            comic.press(forDuration: 1.2)
            _ = protect.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(protect.exists, "Manca \"Proteggi con codice\" nel menu contestuale")
        protect.tap()
        let newField = app.secureTextFields["Nuovo codice"]
        XCTAssertTrue(newField.waitForExistence(timeout: 5), "La creazione del codice non è comparsa")
        newField.tap()
        newField.typeText(passcode)
        let confirmField = app.secureTextFields["Conferma codice"]
        confirmField.tap()
        confirmField.typeText(passcode)
        let save = app.buttons["Salva codice"]
        save.tap()
        // On a slow iPad simulator the first tap, right after typing, can be swallowed by the
        // keyboard settling: the sheet stays up with no error. One more tap if it's still there.
        if save.waitForNonExistence(timeout: 3) == false { save.tap() }

        // The title stays the label; the state is in the value.
        let protectedValue = NSPredicate(format: "value CONTAINS %@", "Protetto")
        expectation(for: protectedValue, evaluatedWith: comic)
        waitForExpectations(timeout: 10)

        // Opening it asks for the passcode.
        comic.tap()
        XCTAssertTrue(app.staticTexts["Fumetto protetto"].waitForExistence(timeout: 10),
                      "Aprire un fumetto protetto non ha chiesto il codice")
        enterPasscode(in: app)
        let page = app.descendants(matching: .any).matching(identifier: UITestSeedNames.page).firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 30), "Il lettore non si è aperto dopo il codice")

        // Back from the background: locked again.
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        XCTAssertTrue(app.staticTexts["Fumetto protetto"].waitForExistence(timeout: 10),
                      "Tornando in primo piano il fumetto protetto non ha richiesto il codice")
        XCTAssertTrue(app.buttons["Sblocca"].exists)
        add(XCTAttachment(screenshot: app.screenshot()))

        // The 1.0.12 freeze: the gate came back but nothing responded any more. Unlocking again
        // must reach the page.
        enterPasscode(in: app)
        XCTAssertTrue(page.waitForExistence(timeout: 30), "Il lettore non risponde dopo il secondo sblocco")

        // And a cold launch with a protected comic in the library (the launch reconcile wrote the
        // preferences under its lock and deadlocked the main thread): the library still responds.
        app.terminate()
        app.launchArguments = ["--uitesting", "-AppleLanguages", "(it)", "-AppleLocale", "it_IT"]
        app.launch()
        let relaunchedComic = app.buttons[UITestSeedNames.comic]
        XCTAssertTrue(relaunchedComic.waitForExistence(timeout: 30), "La libreria non è comparsa al riavvio")
        Thread.sleep(forTimeInterval: 3)
        relaunchedComic.tap()
        XCTAssertTrue(app.staticTexts["Fumetto protetto"].waitForExistence(timeout: 10),
                      "Dopo il riavvio la libreria non risponde al tocco sul fumetto protetto")
        enterPasscode(in: app)
        XCTAssertTrue(page.waitForExistence(timeout: 30), "Dopo il riavvio il lettore non si è aperto")
    }
}

#endif

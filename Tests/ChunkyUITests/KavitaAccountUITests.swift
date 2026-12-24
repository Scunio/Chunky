#if os(iOS)
import XCTest

/// The Kavita form, reached from the library's "+": address and API key, nothing else to sign in.
/// No server: the save itself is covered by `KavitaRealServerTests`.
final class KavitaAccountUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testKavitaFormAsksForAddressAndAPIKey() {
        let app = XCUIApplication()
        app.launchArguments = ["--uitesting", "-AppleLanguages", "(it)", "-AppleLocale", "it_IT"]
        app.launch()
        app.activate()

        let addMenu = app.buttons["library.addMenu"]
        XCTAssertTrue(addMenu.waitForExistence(timeout: 60), "Il menu + non è comparso")
        addMenu.tap()
        let kavita = app.buttons["Kavita"]
        XCTAssertTrue(kavita.waitForExistence(timeout: 10), "Kavita non è tra i server da collegare")
        kavita.tap()

        let address = app.textFields["URL del server"]
        XCTAssertTrue(address.waitForExistence(timeout: 10), "Il form Kavita non è comparso")
        let key = app.secureTextFields["Chiave API"]
        XCTAssertTrue(key.exists)
        XCTAssertFalse(app.textFields["Nome utente"].exists)
        XCTAssertFalse(app.secureTextFields["Password"].exists)
        let save = app.buttons["Salva"]
        XCTAssertFalse(save.isEnabled, "Senza indirizzo e chiave non si salva")

        address.tap()
        address.typeText("http://192.168.1.10:5000")
        XCTAssertFalse(save.isEnabled, "Senza chiave non si salva")
        key.tap()
        key.typeText("chiave-di-prova")
        XCTAssertTrue(save.isEnabled)

        app.buttons["Annulla"].tap()
    }
}
#endif

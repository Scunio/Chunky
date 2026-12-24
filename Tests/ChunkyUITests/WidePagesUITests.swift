import XCTest

#if os(iOS)

/// "Pagine doppie in verticale" on a CBZ with wide pages (`UITestSeed.seedWide`): page 1 is
/// red | blue, page 2 green, page 3 yellow | magenta. What is on screen is told by the colour
/// of one point of it, so a half turn (same page number) is visible too.
final class WidePagesUITests: XCTestCase {
    private enum Colour: CustomStringConvertible {
        case red, blue, green, yellow, magenta, other(Int, Int, Int)

        init(_ r: Int, _ g: Int, _ b: Int) {
            switch (r > 180, g > 180, b > 180, r < 90, g < 90, b < 90) {
            case (true, _, _, _, true, true): self = .red
            case (_, _, true, true, true, _): self = .blue
            case (_, true, _, true, _, true): self = .green
            case (true, true, _, _, _, true): self = .yellow
            case (true, _, true, _, true, _): self = .magenta
            default: self = .other(r, g, b)
            }
        }

        var description: String {
            switch self {
            case .red: "red"
            case .blue: "blue"
            case .green: "green"
            case .yellow: "yellow"
            case .magenta: "magenta"
            case .other(let r, let g, let b): "rgb(\(r), \(g), \(b))"
            }
        }
    }

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    private func launchReader(mode: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += [
            "--uitesting", "--uitesting-seed-wide",
            "-AppleLanguages", "(it)", "-AppleLocale", "it_IT",
            // The settings, in the argument domain: nothing is left behind on the simulator.
            "-widePagesInPortrait", mode, "-doublePageMode", "NO", "-doublePageAutoMode", "NO",
            "-verticalScrollEnabled", "NO", "-zoomLockEnabled", "NO", "-tapPageTurnStyle", "immediate", "-swipePageTurnStyle", "slide"
        ]
        app.launch()
        var comic = app.buttons["uitest-wide"]
        if !comic.waitForExistence(timeout: 15) {
            app.terminate()
            app.launch()
            comic = app.buttons["uitest-wide"]
            XCTAssertTrue(comic.waitForExistence(timeout: 30), "Il fumetto di test non è comparso in libreria")
        }
        comic.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "reader.page").firstMatch.waitForExistence(timeout: 30))
        // A previous test leaves its progress behind: start from the first page.
        jumpToStart(app)
        return app
    }

    private func jumpToStart(_ app: XCUIApplication) {
        let slider = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Pagina'")).firstMatch
        if !slider.waitForExistence(timeout: 3) { toggleControls(app) }
        XCTAssertTrue(slider.waitForExistence(timeout: 10), "Lo slider delle pagine non è comparso")
        drag(slider, to: 0)
        assertPage(1, app)
    }

    private func drag(_ slider: XCUIElement, to fraction: CGFloat) {
        let from = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let to = slider.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: to)
    }

    private func toggleControls(_ app: XCUIApplication) {
        let toggle = app.buttons["Mostra o nascondi i controlli"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.tap()
    }

    /// Well inside the page and clear of the bars, the edge arrows and the middle of the screen.
    private func colourOnScreen() -> Colour {
        let image = XCUIScreen.main.screenshot().image
        guard let cgImage = image.cgImage else { return .other(-1, -1, -1) }
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return }
            let x = CGFloat(cgImage.width) * 0.3
            let y = CGFloat(cgImage.height) * 0.4
            context.draw(cgImage, in: CGRect(x: -x, y: y - CGFloat(cgImage.height) + 1,
                                             width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
        }
        return Colour(Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    private func assertColour(_ expected: String, _ message: String = "", line: UInt = #line) {
        let deadline = Date().addingTimeInterval(8)
        var colour = colourOnScreen().description
        while colour != expected && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.3)
            colour = colourOnScreen().description
        }
        XCTAssertEqual(colour, expected, message, line: line)
    }

    private func assertPage(_ page: Int, _ app: XCUIApplication, line: UInt = #line) {
        let counter = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "\(page) / 3")).firstMatch
        if !counter.waitForExistence(timeout: 3) { toggleControls(app) }
        XCTAssertTrue(counter.waitForExistence(timeout: 8), "Il contatore non segna la pagina \(page)", line: line)
    }

    /// The right edge turns forward in a left-to-right comic.
    private func tapForward(_ app: XCUIApplication) {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
    }

    private func tapBack(_ app: XCUIApplication) {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
    }

    func testTapsWalkTheHalvesForwardAndBack() {
        let app = launchReader(mode: "split")
        assertColour("red", "Si apre sulla prima metà")
        tapForward(app)
        assertColour("blue")
        assertPage(1, app)
        tapForward(app)
        assertColour("green")
        assertPage(2, app)
        tapForward(app)
        assertColour("yellow")
        tapForward(app)
        assertColour("magenta")
        assertPage(3, app)
        tapBack(app)
        assertColour("yellow")
        tapBack(app)
        assertColour("green")
        tapBack(app)
        assertColour("blue", "Tornando indietro si entra dalla seconda metà")
        tapBack(app)
        assertColour("red")
    }

    func testSwipesWalkTheHalves() {
        let app = launchReader(mode: "split")
        let window = app.windows.firstMatch
        assertColour("red")
        for colour in ["blue", "green", "yellow", "magenta"] {
            window.swipeLeft()
            assertColour(colour)
        }
        for colour in ["yellow", "green", "blue", "red"] {
            window.swipeRight()
            assertColour(colour)
        }
    }

    /// With "Mantieni lo zoom" off the edges don't turn a zoomed page: that is how the zoom shows
    /// on a page of one colour.
    func testAZoomedHalfGoesBackToNormalAfterTheTurn() {
        let app = launchReader(mode: "split")
        let window = app.windows.firstMatch
        func doubleTapThePage() {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).doubleTap()
            Thread.sleep(forTimeInterval: 1)
        }
        /// A turn that must not happen: time for it to show, then the same colour.
        func assertTheEdgeDoesNotTurn(_ colour: String, line: UInt = #line) {
            tapForward(app)
            Thread.sleep(forTimeInterval: 1)
            assertColour(colour, "La pagina ingrandita non deve girare dal bordo", line: line)
        }

        assertColour("red")
        doubleTapThePage()
        assertTheEdgeDoesNotTurn("red")
        doubleTapThePage()
        tapForward(app)
        assertColour("blue")

        // The same on the second half: the half turn left nothing zoomed, and zoom still works.
        doubleTapThePage()
        assertTheEdgeDoesNotTurn("blue")
        doubleTapThePage()
        window.swipeLeft()
        assertColour("green")
    }

    func testSliderLandsOnTheFirstHalfAndRotationShowsTheWholePage() {
        let app = launchReader(mode: "split")
        tapForward(app)
        assertColour("blue")
        let slider = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Pagina'")).firstMatch
        if !slider.waitForExistence(timeout: 3) { toggleControls(app) }
        drag(slider, to: 1)
        assertColour("yellow", "Lo slider porta alla prima metà")
        assertPage(3, app)

        tapForward(app)
        assertColour("magenta")
        XCUIDevice.shared.orientation = .landscapeLeft
        // The whole page: yellow on the left of it, where the second half was magenta.
        assertColour("yellow", "In orizzontale la pagina è intera")
        assertPage(3, app)
        XCUIDevice.shared.orientation = .portrait
        assertColour("yellow", "Tornando in verticale si riparte dalla prima metà")
    }

    func testRotatedWidePageHasItsLeftEdgeOnTop() {
        let app = launchReader(mode: "rotate")
        // The sampled point is above the middle: the left (red) half of the page.
        assertColour("red")
        tapForward(app)
        assertColour("green")
        assertPage(2, app)
    }
}
#endif

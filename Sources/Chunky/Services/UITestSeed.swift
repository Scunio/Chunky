import CoreData
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZIPFoundation

/// Deterministic library fixture, written on launch only when `--uitesting-seed` is passed.
/// UI tests can't otherwise reach the app's container to put a comic there, and a test that
/// skips itself when the library happens to be empty guards nothing in CI.
enum UITestSeed {
    static let launchArgument = "--uitesting-seed"
    /// Seeds `comicCount` numbered comics instead of the single landmark one — for tests that
    /// need an actual grid (layout, focus, scrolling) rather than just "the library isn't empty".
    static let multiLaunchArgument = "--uitesting-seed-multi"
    /// The library shows a comic under its file name, so this doubles as the title the test
    /// taps on.
    static let comicTitle = "uitest-landmark"
    static let comicCount = 14
    /// Seeds `wideComicTitle`: wide pages with a different colour on each half, for the
    /// "Pagine doppie in verticale" UI tests.
    static let wideLaunchArgument = "--uitesting-seed-wide"
    static let wideComicTitle = "uitest-wide"
    /// Seeds `textBookTitle`, a small text EPUB of two chapters, for the text reader's UI tests.
    static let textLaunchArgument = "--uitesting-seed-text"
    static let textBookTitle = "uitest-book"
    /// A fake remote account with placeholder comics in a few server folders, for the library's
    /// "Sorgenti" UI. Auto-scan is off: the account never touches the network, so no local-network
    /// permission prompt and nothing to wait for.
    static let remoteLaunchArgument = "--uitesting-seed-remote"
    static let remoteAccountName = "NAS di prova"

    /// PDFKit doesn't exist on tvOS devices (see `ComicPageProviderFactory`): a `.pdf` fixture
    /// there would sit on disk forever unread, never registered into the library. `.cbz` (a
    /// zip of PNGs) is the one format every platform can actually open.
    private static var fixtureExtension: String {
        #if os(tvOS)
        "cbz"
        #else
        "pdf"
        #endif
    }

    static func seedIfRequested() {
        if CommandLine.arguments.contains(multiLaunchArgument) {
            seedMultiple()
            return
        }
        if CommandLine.arguments.contains(wideLaunchArgument) {
            seedWide()
            return
        }
        if CommandLine.arguments.contains(textLaunchArgument) {
            seedTextBook()
            return
        }
        guard CommandLine.arguments.contains(launchArgument) else { return }
        let url = LibraryStorage.localDocumentsURL.appendingPathComponent("\(comicTitle).\(fixtureExtension)")
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        writeLandmarkFixture(to: url)
    }

    /// Inserts the fake account and its comics once (keyed on the account name). Needs the store,
    /// so it runs from `ContentView` rather than at launch with the file fixtures.
    static func seedRemoteAccountIfRequested(in context: NSManagedObjectContext) {
        guard CommandLine.arguments.contains(remoteLaunchArgument) else { return }
        let request = RemoteAccountEntity.fetchRequest()
        request.predicate = NSPredicate(format: "name == %@", remoteAccountName)
        guard ((try? context.count(for: request)) ?? 0) == 0 else { return }
        let account = RemoteAccountEntity.create(
            kind: .webdav, name: remoteAccountName, serverURLString: "https://nas.invalid/Fumetti",
            username: nil, password: nil, autoScanEnabled: false, in: context
        )
        let root = account.serverURL?.absoluteString ?? "https://nas.invalid/Fumetti"
        let files = [
            "Bonelli/Dylan%20Dog/Dylan%20Dog%20001.cbz",
            "Bonelli/Dylan%20Dog/Dylan%20Dog%20002.cbz",
            "Bonelli/Tex/Tex%20700.cbz",
            "Marvel/Spider-Man%20001.cbz",
            "Leggimi%20prima.cbz"
        ]
        for file in files {
            let name = (file as NSString).lastPathComponent.removingPercentEncoding ?? file
            let title = (name as NSString).deletingPathExtension
            ComicEntity.create(
                title: title,
                relativePath: "remote-\(name)",
                format: .cbz,
                isRemotePlaceholder: true,
                sourceAccountID: account.id,
                sourceRelativePath: "\(root)/\(file)",
                in: context
            )
        }
        try? context.save()
    }

    /// Title of the Nth seeded comic (1-based) when `multiLaunchArgument` is used — grid tests
    /// tap/focus a specific one by name instead of an arbitrary/first cell.
    static func multiComicTitle(_ index: Int) -> String {
        "uitest-grid-\(String(format: "%02d", index))"
    }

    private static func seedMultiple() {
        for index in 1...comicCount {
            let url = LibraryStorage.localDocumentsURL.appendingPathComponent("\(multiComicTitle(index)).\(fixtureExtension)")
            guard !FileManager.default.fileExists(atPath: url.path) else { continue }
            writeLandmarkFixture(to: url, colorSeed: index)
        }
    }

    private static func writeLandmarkFixture(to url: URL, colorSeed: Int = 0) {
        #if os(tvOS)
        writeLandmarkCBZ(to: url, colorSeed: colorSeed)
        #else
        writeLandmarkPDF(to: url, colorSeed: colorSeed)
        #endif
        // The normal Documents adoption ignores files modified in the last five seconds
        // because user copies may still be in progress. Fixtures are already complete.
        try? FileManager.default.setAttributes(
            [.modificationDate: Date.distantPast],
            ofItemAtPath: url.path
        )
    }

    /// Page 1 wide (red | blue), page 2 upright (green), page 3 wide (yellow | magenta).
    private static func seedWide() {
        let url = LibraryStorage.localDocumentsURL.appendingPathComponent("\(wideComicTitle).cbz")
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        let wide = CGSize(width: 2400, height: 1800)
        let pages: [(size: CGSize, colours: [CGColor])] = [
            (wide, [CGColor(red: 1, green: 0, blue: 0, alpha: 1), CGColor(red: 0, green: 0, blue: 1, alpha: 1)]),
            (CGSize(width: 1200, height: 1800), [CGColor(red: 0, green: 1, blue: 0, alpha: 1)]),
            (wide, [CGColor(red: 1, green: 1, blue: 0, alpha: 1), CGColor(red: 1, green: 0, blue: 1, alpha: 1)])
        ]
        writeCBZ(to: url, pages: pages.compactMap { page in
            renderPNG(size: page.size) { context in
                let width = page.size.width / CGFloat(page.colours.count)
                for (index, colour) in page.colours.enumerated() {
                    context.setFillColor(colour)
                    context.fill(CGRect(x: CGFloat(index) * width, y: 0, width: width, height: page.size.height))
                }
            }
        })
        try? FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: url.path)
    }

    /// The first chapter's script and remote picture must never run or load.
    private static func seedTextBook() {
        let url = LibraryStorage.localDocumentsURL.appendingPathComponent("\(textBookTitle).epub")
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        func chapter(_ name: String, extra: String = "") -> String {
            let paragraphs = (1...30).map {
                "<p>\(name), paragrafo \($0). Nel mezzo del cammino di nostra vita mi ritrovai per una selva oscura.</p>"
            }.joined()
            return "<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>\(name)</title></head>"
                + "<body><h1>\(name)</h1>\(paragraphs)\(extra)</body></html>"
        }
        let hostile = "<script>document.body.innerHTML = 'ESEGUITO'</script><img src=\"https://example.invalid/x.png\" alt=\"\"/>"
        let files = [
            ("META-INF/container.xml", """
            <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
            <rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
            """),
            ("content.opf", """
            <?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
            <item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/>
            </manifest><spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>
            """),
            ("nav.xhtml", """
            <?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>
            <nav epub:type="toc"><ol><li><a href="c1.xhtml">Capitolo primo</a></li>
            <li><a href="c2.xhtml">Capitolo secondo</a></li></ol></nav></body></html>
            """),
            ("c1.xhtml", chapter("Capitolo primo", extra: hostile)),
            ("c2.xhtml", chapter("Capitolo secondo"))
        ]
        guard let archive = try? Archive(url: url, accessMode: .create, pathEncoding: nil) else { return }
        for (path, text) in files {
            let data = Data(text.utf8)
            try? archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), provider: { position, size in
                data.subdata(in: Int(position)..<min(Int(position) + size, data.count))
            })
        }
        try? FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: url.path)
    }

    /// `colorSeed == 0` (the single-comic case) keeps the original fixed palette untouched;
    /// a non-zero seed (grid seeding) picks a different, deterministic solid-ish palette per
    /// comic so cells are visually distinguishable in a screenshot.
    private static func bands(for colorSeed: Int) -> [CGColor] {
        guard colorSeed != 0 else {
            return [
                CGColor(red: 1, green: 0, blue: 0, alpha: 1),
                CGColor(red: 1, green: 1, blue: 0, alpha: 1),
                CGColor(red: 0, green: 0.47, blue: 1, alpha: 1),
                CGColor(red: 0.04, green: 0.04, blue: 0.04, alpha: 1)
            ]
        }
        let r = CGFloat((colorSeed * 47) % 255) / 255
        let g = CGFloat((colorSeed * 97) % 255) / 255
        let b = CGFloat((colorSeed * 17) % 255) / 255
        return [
            CGColor(red: r, green: g, blue: b, alpha: 1),
            CGColor(red: 1 - r, green: g, blue: b, alpha: 1),
            CGColor(red: r, green: 1 - g, blue: b, alpha: 1),
            CGColor(red: r, green: g, blue: 1 - b, alpha: 1)
        ]
    }

    /// Three 2:3 pages, each split into four colour bands by thin white lines. Those lines are
    /// what a layout test measures: they sit *inside* the page, so they can only move if the
    /// page itself does. A solid-colour page can't distinguish "revealed by the bars" from
    /// "moved by a layout bug" once it fills the screen.
    private static func writeLandmarkPDF(to url: URL, colorSeed: Int = 0) {
        var mediaBox = CGRect(x: 0, y: 0, width: 1200, height: 1800)
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else { return }
        let pageBands = bands(for: colorSeed)
        let bandHeight = mediaBox.height / CGFloat(pageBands.count)
        for _ in 0..<3 {
            context.beginPDFPage(nil)
            drawBands(pageBands, bandHeight: bandHeight, size: mediaBox.size, into: context)
            context.endPDFPage()
        }
        context.closePDF()
    }

    /// Same visual fixture as `writeLandmarkPDF`, as a zip of PNG pages instead: the format
    /// every `CBZPageProvider`-capable platform (including tvOS) can actually open.
    private static func writeLandmarkCBZ(to url: URL, colorSeed: Int = 0) {
        let pageBands = bands(for: colorSeed)
        let size = CGSize(width: 1200, height: 1800)
        let bandHeight = size.height / CGFloat(pageBands.count)

        writeCBZ(to: url, pages: (0..<3).compactMap { _ in
            renderPNG(size: size) { drawBands(pageBands, bandHeight: bandHeight, size: size, into: $0) }
        })
    }

    private static func writeCBZ(to url: URL, pages: [Data]) {
        guard let archive = try? Archive(url: url, accessMode: .create, pathEncoding: nil) else { return }
        for (page, pageData) in pages.enumerated() {
            try? archive.addEntry(
                with: "page\(page + 1).png",
                type: .file,
                uncompressedSize: Int64(pageData.count),
                provider: { position, bufferSize -> Data in
                    let start = Int(position)
                    let end = min(start + bufferSize, pageData.count)
                    return pageData.subdata(in: start..<end)
                }
            )
        }
    }

    private static func renderPNG(size: CGSize, draw: (CGContext) -> Void) -> Data? {
        guard let context = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }

        draw(context)
        guard let cgImage = context.makeImage() else { return nil }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func drawBands(_ pageBands: [CGColor], bandHeight: CGFloat, size: CGSize, into context: CGContext) {
        for (index, colour) in pageBands.enumerated() {
            context.setFillColor(colour)
            context.fill(CGRect(x: 0, y: CGFloat(index) * bandHeight, width: size.width, height: bandHeight))
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        for index in 1..<pageBands.count {
            context.fill(CGRect(x: 0, y: CGFloat(index) * bandHeight - 2, width: size.width, height: 4))
        }
    }
}

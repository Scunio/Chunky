import Foundation
import Testing

struct TextEPUBBookTests {
    private typealias Fixture = TextEPUBFixture

    private func open(_ url: URL) throws -> TextEPUBBook? {
        defer { try? FileManager.default.removeItem(at: url) }
        return try TextEPUBBook.open(fileURL: url)
    }

    @Test("Un romanzo: capitoli, lunghezze, posizioni e titolo")
    func readsNovel() throws {
        let book = try #require(try open(Fixture.book([("c1", Fixture.chapter(1500)), ("c2", Fixture.chapter(2000))])))
        #expect(book.chapters.map(\.path) == ["OEBPS/c1.xhtml", "OEBPS/c2.xhtml"])
        #expect(book.chapters.map(\.length) == [1500, 2000])
        #expect(book.positions.count == 4)
        #expect(book.title == "Il libro di prova")
    }

    @Test("Un romanzo con copertina e illustrazioni non è un fumetto")
    func illustratedNovelIsText() throws {
        let cover = #"<html><body><img src="art.png"/></body></html>"#
        let url = try Fixture.book(
            [("cover", cover), ("c1", Fixture.chapter(3000, body: #"<img src="art.png"/>"#))],
            manifest: #"<item id="art" href="art.png" media-type="image/png" properties="cover-image"/>"#,
            extra: [("OEBPS/art.png", Data([1, 2, 3]))]
        )
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try TextEPUBBook.open(fileURL: url)?.coverPath == "OEBPS/art.png")
        #expect(throws: ComicReadError.unsupportedFormat) { try EPUBPageProvider(fileURL: url) }
    }

    @Test("Un fumetto a immagini resta un fumetto, anche impaginabile e con una pagina di crediti")
    func reflowableComicStaysComic() throws {
        let pages = (1...6).map { ("p\($0)", #"<html><body><img src="\#($0).png"/></body></html>"#) }
        let images = (1...6).map { ("OEBPS/\($0).png", Data([1])) }
        let url = try Fixture.book(pages + [("credits", Fixture.chapter(1200))], extra: images)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(try TextEPUBBook.open(fileURL: url) == nil)
        #expect(try EPUBPageProvider(fileURL: url).pageCount == 6)
    }

    @Test("L'impaginazione fissa è sempre un fumetto")
    func fixedLayoutIsComic() throws {
        let url = try Fixture.book(
            [("p1", Fixture.chapter(5000, body: #"<img src="1.png"/>"#))],
            metadata: #"<meta property="rendition:layout">pre-paginated</meta>"#,
            extra: [("OEBPS/1.png", Data([1]))]
        )
        #expect(try open(url) == nil)
    }

    private func encryption(_ algorithm: String, of path: String) -> (String, Data) {
        ("META-INF/encryption.xml", Data("""
        <?xml version="1.0"?>
        <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
          <enc:EncryptedData><enc:EncryptionMethod Algorithm="\(algorithm)"/>
          <enc:CipherData><enc:CipherReference URI="\(path)"/></enc:CipherData></enc:EncryptedData>
        </encryption>
        """.utf8))
    }

    @Test("DRM rifiutato")
    func refusesDRM() throws {
        let url = try Fixture.book([("c1", Fixture.chapter(2000))],
                                   extra: [encryption("http://www.w3.org/2001/04/xmlenc#aes128-cbc", of: "OEBPS/c1.xhtml")])
        #expect(throws: ComicReadError.protectedByDRM) { try open(url) }
    }

    @Test("FairPlay rifiutato")
    func refusesFairPlay() throws {
        let url = try Fixture.book([("c1", Fixture.chapter(2000))], extra: [("META-INF/sinf.xml", Data("<sinf/>".utf8))])
        #expect(throws: ComicReadError.protectedByDRM) { try open(url) }
    }

    @Test("I font offuscati non sono DRM",
          arguments: ["http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"])
    func allowsFontObfuscation(algorithm: String) throws {
        let url = try Fixture.book([("c1", Fixture.chapter(2000))], extra: [encryption(algorithm, of: "OEBPS/font.otf")])
        #expect(try open(url) != nil)
    }

    @Test("Indice dal documento di navigazione EPUB 3")
    func navContents() throws {
        let nav = """
        <?xml version="1.0"?><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><body>
        <nav epub:type="toc"><h1>Indice</h1><ol><li><a href="c1.xhtml">Uno&nbsp;primo</a>
        <ol><li><a href="c1.xhtml#parte">Parte</a></li></ol></li><li><a href="c2.xhtml">Due</a></li></ol></nav>
        <nav epub:type="landmarks"><ol><li><a href="c2.xhtml">Altro</a></li></ol></nav></body></html>
        """
        let url = try Fixture.book(
            [("c1", Fixture.chapter(1000)), ("c2", Fixture.chapter(1000))],
            manifest: #"<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>"#,
            extra: [("OEBPS/nav.xhtml", Data(nav.utf8))]
        )
        let contents = try #require(try open(url)).contents
        #expect(contents.map(\.title) == ["Uno primo", "Parte", "Due"])
        #expect(contents.map(\.chapter) == [0, 0, 1])
        #expect(contents.map(\.level) == [0, 1, 0])
        #expect(contents.map(\.fragment) == [nil, "parte", nil])
    }

    @Test("Indice dall'NCX di EPUB 2")
    func ncxContents() throws {
        let ncx = """
        <?xml version="1.0"?><ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap>
        <navPoint id="a"><navLabel><text>Uno</text></navLabel><content src="c1.xhtml"/>
        <navPoint id="b"><navLabel><text>Sotto</text></navLabel><content src="c2.xhtml#x"/></navPoint></navPoint>
        </navMap></ncx>
        """
        let url = try Fixture.book(
            [("c1", Fixture.chapter(1000)), ("c2", Fixture.chapter(1000))],
            manifest: #"<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>"#,
            spineAttributes: #"toc="ncx""#,
            extra: [("OEBPS/toc.ncx", Data(ncx.utf8))]
        )
        let contents = try #require(try open(url)).contents
        #expect(contents.map(\.title) == ["Uno", "Sotto"])
        #expect(contents.map(\.level) == [0, 1])
    }

    @Test("I percorsi malevoli restano dentro l'archivio")
    func maliciousPaths() throws {
        let url = try Fixture.book([("c1", Fixture.chapter(2000))], extra: [("secret.txt", Data("x".utf8))])
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try EPUBArchive(fileURL: url)
        #expect(archive.data(at: "/etc/hosts") == nil)
        #expect(archive.data(at: "../../etc/hosts") == nil)
        #expect(EPUBPageProvider.resolve("../../../../etc/hosts", against: "OEBPS") == "etc/hosts")
        #expect(EPUBPageProvider.resolve("%2e%2e/%2e%2e/secret.txt", against: "OEBPS") == "secret.txt")
    }

    @Test("Posizioni: andata e ritorno")
    func positionMapping() {
        let map = TextPositionMap(lengths: [0, 1500, 0, 2600])
        #expect(map.count == 5)
        #expect(map.location(ofPosition: 0) == (0, 0))
        #expect(map.location(ofPosition: 1) == (1, 1000))
        #expect(map.location(ofPosition: 2) == (3, 500))
        #expect(map.location(ofPosition: 99) == (3, 2500))
        for position in 1..<map.count {
            let location = map.location(ofPosition: position)
            let offset = map.start(ofChapter: location.chapter) + location.offset
            #expect(map.position(showing: offset, to: offset + 300, isLastScreen: false) == min(position, map.count - 2))
        }
    }

    @Test("Solo l'ultima schermata vale come fine del libro")
    func lastScreenMeansFinished() {
        let map = TextPositionMap(lengths: [4100])
        #expect(map.count == 5)
        #expect(map.position(showing: 3900, to: 4050, isLastScreen: false) == 3)
        #expect(map.position(showing: 4050, to: 4100, isLastScreen: true) == 4)
        #expect(TextPositionMap(lengths: []).count == 2)
        let short = TextPositionMap(lengths: [200])
        #expect(short.position(showing: 0, to: 100, isLastScreen: false) == 0)
        #expect(short.position(showing: 100, to: 200, isLastScreen: true) == 1)
    }
}

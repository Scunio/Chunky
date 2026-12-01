import Foundation
import Testing
import ZIPFoundation
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// CBT ed EPUB a fumetti costruiti al volo con le pagine rosso/verde/blu di `sample.cbz`: le
/// pagine devono uscire nell'ordine giusto (il colore lo dimostra), non solo "esserci".
@Suite("CBT ed EPUB")
struct TARAndEPUBPageProviderTests {
    /// The three page images of the CBZ fixture: red, green, blue.
    private func samplePages() throws -> [Data] {
        guard let url = Fixtures.url("sample.cbz") else { throw Fixtures.FixtureError.missing("sample.cbz") }
        let cbz = try CBZPageProvider(fileURL: url)
        return try (0..<cbz.pageCount).map { try #require(try cbz.rawData(atPage: $0)) }
    }

    private func temporaryURL(_ ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("chunky-\(UUID().uuidString).\(ext)")
    }

    private func expectColors(_ provider: ComicPageProvider) throws {
        let expected: [PixelProbe.RGB] = [.red, .green, .blue]
        #expect(provider.pageCount == 3)
        for (index, color) in expected.enumerated() {
            let cgImage = try #require(try provider.image(atPage: index).cgImageRepresentation)
            let sampled = try #require(PixelProbe.sample(cgImage, atRelativeX: 0.5, y: 0.5))
            #expect(sampled.isCloseTo(color), "pagina \(index): atteso \(color), ottenuto \(sampled)")
        }
    }

    // MARK: - TAR

    /// Minimal ustar writer: enough to produce the archives the reader must accept.
    private func tarHeader(name: String, size: Int, type: UInt8 = UInt8(ascii: "0")) -> Data {
        var header = Data(count: 512)
        func put(_ string: String, at offset: Int, length: Int) {
            let bytes = Array(string.utf8.prefix(length))
            header.replaceSubrange(offset..<offset + bytes.count, with: bytes)
        }
        put(name, at: 0, length: 100)
        put("0000644", at: 100, length: 8)
        put(String(format: "%011o", size), at: 124, length: 12)
        put(String(format: "%011o", 0), at: 136, length: 12)
        header[156] = type
        put("ustar", at: 257, length: 6)
        put("00", at: 263, length: 2)
        put("        ", at: 148, length: 8)
        let sum = header.reduce(0) { $0 + Int($1) }
        put(String(format: "%06o", sum) + "\0 ", at: 148, length: 8)
        return header
    }

    private func tarMember(name: String, data: Data, type: UInt8 = UInt8(ascii: "0")) -> Data {
        var out = tarHeader(name: name, size: data.count, type: type)
        out.append(data)
        out.append(Data(count: (512 - data.count % 512) % 512))
        return out
    }

    @Test("CBT: pagine in ordine di nome, file non immagine ignorati")
    func tarPagesInOrder() throws {
        let pages = try samplePages()
        var tar = Data()
        // Written out of order on purpose: the reader sorts by name.
        tar.append(tarMember(name: "pages/03.png", data: pages[2]))
        tar.append(tarMember(name: "pages/01.png", data: pages[0]))
        tar.append(tarMember(name: "pages/", data: Data(), type: UInt8(ascii: "5")))
        tar.append(tarMember(name: "readme.txt", data: Data("ciao".utf8)))
        tar.append(tarMember(name: "pages/02.png", data: pages[1]))
        tar.append(Data(count: 1024))
        let url = temporaryURL("cbt")
        try tar.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try expectColors(try TARPageProvider(fileURL: url))
    }

    @Test("CBT: i nomi lunghi GNU (voce L) vengono rispettati")
    func tarGNULongNames() throws {
        let pages = try samplePages()
        let longDir = String(repeating: "cartella-molto-lunga/", count: 6)
        var tar = Data()
        for (index, page) in pages.enumerated() {
            let longName = longDir + "pagina-\(index + 1).png"
            tar.append(tarMember(name: "././@LongLink", data: Data(longName.utf8) + Data([0]), type: UInt8(ascii: "L")))
            tar.append(tarMember(name: "troncato", data: page))
        }
        tar.append(Data(count: 1024))
        let url = temporaryURL("tar")
        try tar.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        try expectColors(try TARPageProvider(fileURL: url))
    }

    @Test("CBT: un file che non è un TAR è segnalato come danneggiato")
    func tarRejectsGarbage() throws {
        let url = temporaryURL("cbt")
        try Data(repeating: 0x41, count: 2048).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: ComicReadError.corruptArchive) { try TARPageProvider(fileURL: url) }
    }

    // MARK: - EPUB

    private func makeEPUB(_ files: [(String, Data)]) throws -> URL {
        let url = temporaryURL("epub")
        let archive = try Archive(url: url, accessMode: .create)
        for (path, data) in files {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), provider: { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            })
        }
        return url
    }

    private let container = Data("""
    <?xml version="1.0"?>
    <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
      <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
    </container>
    """.utf8)

    @Test("EPUB: le pagine seguono lo spine, non l'ordine dei nomi")
    func epubFollowsSpine() throws {
        let pages = try samplePages()
        // Names sort c, a, b — the spine says a (red), b (green), c (blue).
        let opf = Data("""
        <?xml version="1.0"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <manifest>
            <item id="p1" href="text/p1.xhtml" media-type="application/xhtml+xml"/>
            <item id="p2" href="text/p2.xhtml" media-type="application/xhtml+xml"/>
            <item id="p3" href="images/c-red.png" media-type="image/png"/>
            <item id="i1" href="images/z-first.png" media-type="image/png"/>
            <item id="i2" href="images/a%20second.png" media-type="image/png"/>
          </manifest>
          <spine><itemref idref="p1"/><itemref idref="p2"/><itemref idref="p3"/></spine>
        </package>
        """.utf8)
        let page1 = Data(#"<html><body><img src="../images/z-first.png"/></body></html>"#.utf8)
        let page2 = Data(#"<html><body><svg><image xlink:href="../images/a%20second.png"/></svg></body></html>"#.utf8)
        let url = try makeEPUB([
            ("META-INF/container.xml", container),
            ("OEBPS/content.opf", opf),
            ("OEBPS/text/p1.xhtml", page1),
            ("OEBPS/text/p2.xhtml", page2),
            ("OEBPS/images/z-first.png", pages[0]),
            ("OEBPS/images/a second.png", pages[1]),
            ("OEBPS/images/c-red.png", pages[2])
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        try expectColors(try EPUBPageProvider(fileURL: url))
    }

    @Test("EPUB: un libro di solo testo non è un fumetto")
    func epubRejectsTextBooks() throws {
        let opf = Data("""
        <package xmlns="http://www.idpf.org/2007/opf"><manifest>
          <item id="c1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
        </manifest><spine><itemref idref="c1"/></spine></package>
        """.utf8)
        let url = try makeEPUB([
            ("META-INF/container.xml", container),
            ("OEBPS/content.opf", opf),
            ("OEBPS/ch1.xhtml", Data("<html><body><p>C'era una volta…</p></body></html>".utf8)),
            ("OEBPS/cover.png", try samplePages()[0])
        ])
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: ComicReadError.unsupportedFormat) { try EPUBPageProvider(fileURL: url) }
    }

    @Test("EPUB: i percorsi relativi con .. e %20 si risolvono dentro l'archivio")
    func resolvesRelativePaths() {
        #expect(EPUBPageProvider.resolve("../images/a%20b.jpg#x", against: "OEBPS/text") == "OEBPS/images/a b.jpg")
        #expect(EPUBPageProvider.resolve("p.png", against: "") == "p.png")
    }

    @Test("Le estensioni nuove sono riconosciute")
    func formatsFromExtensions() {
        #expect(ComicFormat(fileExtension: "CBT") == .cbt)
        #expect(ComicFormat(fileExtension: "tar") == .cbt)
        #expect(ComicFormat(fileExtension: "epub") == .epub)
        #expect(ComicFormat(fileExtension: "mobi") == nil)
    }
}

import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

@Suite("Cataloghi OPDS")
struct OPDSClientTests {
    private static let baseURL = URL(string: "http://192.168.1.10:8080/opds")!

    private static func feed(entries: String, next: String? = nil) -> Data {
        let nextLink = next.map { "<link rel=\"next\" type=\"application/atom+xml;type=feed\" href=\"\($0)\"/>" } ?? ""
        return Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <title>Test</title>
          \(nextLink)
          \(entries)
        </feed>
        """.utf8)
    }

    @Test("Le entry di acquisizione e navigazione vengono lette")
    func readsEntries() throws {
        let data = Self.feed(entries: """
        <entry>
          <title>Serie Uno</title>
          <link rel="subsection" type="application/atom+xml;profile=opds-catalog" href="/opds/serie1"/>
        </entry>
        <entry>
          <title>Fumetto Uno.cbz</title>
          <link rel="http://opds-spec.org/acquisition" type="application/zip" href="/opds/file1.cbz"/>
        </entry>
        """)
        let (entries, next) = try OPDSClient.parseFeed(data, baseURL: Self.baseURL)
        #expect(entries.count == 2)
        #expect(entries[0].isContainer)
        #expect(!entries[1].isContainer)
        #expect(next == nil)
    }

    @Test("Il link next relativo viene risolto contro la pagina corrente")
    func resolvesNextLink() throws {
        let data = Self.feed(entries: "", next: "/opds?page=2")
        let (_, next) = try OPDSClient.parseFeed(data, baseURL: Self.baseURL)
        #expect(next?.absoluteString == "http://192.168.1.10:8080/opds?page=2")
    }

    @Test("Un feed malformato dà parsingFailed")
    func malformedFeedFails() {
        #expect(throws: RemoteBrowsingError.parsingFailed) {
            try OPDSClient.parseFeed(Data("non xml <".utf8), baseURL: Self.baseURL)
        }
    }

    @Test("Il tipo MIME del link di download viene letto")
    func readsAcquisitionMimeType() throws {
        let data = Self.feed(entries: """
        <entry>
          <title>Absolute Wonder Woman v01</title>
          <link rel="http://opds-spec.org/acquisition" type="application/x-cbr" href="/opds/download/42"/>
        </entry>
        """)
        let (entries, _) = try OPDSClient.parseFeed(data, baseURL: Self.baseURL)
        #expect(entries.first?.mimeType == "application/x-cbr")
        // Il titolo porta l'estensione, così scanner e import riconoscono il formato.
        #expect(entries.first?.title == "Absolute Wonder Woman v01.cbr")
        #expect(ComicFormat(fileExtension: ((entries.first?.title ?? "") as NSString).pathExtension) == .cbr)
    }

    @Test("Un titolo senza estensione prende quella dal server, dal tipo MIME o dall'URL")
    func fileNameGetsAComicExtension() {
        let url = URL(string: "http://host/opds/download/42")!
        // Titolo con estensione: invariato.
        #expect(RemoteFileName.resolve(name: "Fumetto.cbz", mimeType: nil, url: url, responseFileName: nil) == "Fumetto.cbz")
        // Il nome dichiarato dal server vince.
        #expect(RemoteFileName.resolve(name: "Absolute Wonder Woman v01", mimeType: "application/x-cbz", url: url,
                                       responseFileName: "Absolute_Wonder_Woman.cbr") == "Absolute Wonder Woman v01.cbr")
        // Poi il MIME del link (anche con parametri).
        #expect(RemoteFileName.resolve(name: "Titolo", mimeType: "application/vnd.comicbook-rar; charset=x", url: url,
                                       responseFileName: "42") == "Titolo.cbr")
        // Infine l'estensione dell'URL.
        #expect(RemoteFileName.resolve(name: "Titolo", mimeType: nil, url: URL(string: "http://h/f/a.cb7")!,
                                       responseFileName: nil) == "Titolo.cb7")
        // Un punto nel titolo non è un'estensione.
        #expect(RemoteFileName.resolve(name: "Vol. 1", mimeType: "application/x-cbz", url: url,
                                       responseFileName: nil) == "Vol. 1.cbz")
        // Niente di utilizzabile: nome invariato.
        #expect(RemoteFileName.resolve(name: "Titolo", mimeType: nil, url: url, responseFileName: nil) == "Titolo")
    }
}

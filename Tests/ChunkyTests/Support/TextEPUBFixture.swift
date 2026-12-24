import Foundation
import ZIPFoundation

/// Small EPUBs built on the fly.
enum TextEPUBFixture {
    static let container = """
    <?xml version="1.0"?>
    <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
      <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
    </container>
    """

    static func write(_ files: [(String, Data)]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).epub")
        let archive = try Archive(url: url, accessMode: .create)
        for (path, data) in files {
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), provider: { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            })
        }
        return url
    }

    /// A chapter of exactly `length` visible characters.
    static func chapter(_ length: Int, body extra: String = "") -> String {
        """
        <?xml version="1.0"?><!DOCTYPE html><html><head><title>Ignored</title><style>p { color: red }</style></head>
        <body><!-- ignored --><p>\(String(repeating: "a", count: length))</p>\(extra)<script>var ignored = 1</script></body></html>
        """
    }

    static func opf(spine: [String], manifest: String = "", metadata: String = "", spineAttributes: String = "") -> String {
        let items = spine.map { #"<item id="\#($0)" href="\#($0).xhtml" media-type="application/xhtml+xml"/>"# }.joined()
        let refs = spine.map { #"<itemref idref="\#($0)"/>"# }.joined()
        return """
        <?xml version="1.0"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Il libro di prova</dc:title>\(metadata)</metadata>
          <manifest>\(items)\(manifest)</manifest>
          <spine \(spineAttributes)>\(refs)</spine>
        </package>
        """
    }

    /// Container, package and chapters, plus any other file.
    static func book(_ chapters: [(String, String)], manifest: String = "", metadata: String = "",
                     spineAttributes: String = "", extra: [(String, Data)] = []) throws -> URL {
        var files: [(String, Data)] = [
            ("META-INF/container.xml", Data(container.utf8)),
            ("OEBPS/content.opf", Data(opf(spine: chapters.map(\.0), manifest: manifest, metadata: metadata,
                                           spineAttributes: spineAttributes).utf8))
        ]
        files += chapters.map { ("OEBPS/\($0.0).xhtml", Data($0.1.utf8)) }
        return try write(files + extra)
    }
}

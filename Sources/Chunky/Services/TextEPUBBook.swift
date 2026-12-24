import Foundation
import ZIPFoundation

/// Positions in a text book: one every 1000 characters of its visible text. They stand in for
/// pages (`pageCount`, `lastReadPage`) because they don't depend on screen or font, so progress
/// means the same on every device.
struct TextPositionMap: Equatable {
    static let size = 1000

    /// Characters (UTF-16) of each chapter.
    let lengths: [Int]

    var total: Int { lengths.reduce(0, +) }

    /// How many positions the book has: at least two, so that a very short book isn't already
    /// finished (on the last position) before being read.
    var count: Int { max(2, (total + Self.size - 1) / Self.size) }

    /// Where a chapter starts, counting from the start of the book.
    func start(ofChapter chapter: Int) -> Int {
        lengths.prefix(max(0, chapter)).reduce(0, +)
    }

    /// The chapter and the character within it where `position` begins. Position 0 is the very
    /// start of the book, even when that is a cover with no text.
    func location(ofPosition position: Int) -> (chapter: Int, offset: Int) {
        let target = min(max(position, 0), count - 1) * Self.size
        guard target > 0 else { return (0, 0) }
        var start = 0
        for (chapter, length) in lengths.enumerated() {
            if target < start + length { return (chapter, target - start) }
            start += length
        }
        return (max(lengths.count - 1, 0), lengths.last ?? 0)
    }

    /// The position to record for a screen showing the characters `start..<end` of the book: the
    /// first one beginning on it, or else the one it is inside. The last one only for the last
    /// screen, so that it means the book was read to the end.
    func position(showing start: Int, to end: Int, isLastScreen: Bool) -> Int {
        if isLastScreen { return count - 1 }
        let next = (start + Self.size - 1) / Self.size
        let position = next * Self.size < end ? next : start / Self.size
        return min(max(position, 0), max(count - 2, 0))
    }
}

/// An EPUB's files, read one at a time straight from the archive: nothing is unpacked, and a path
/// can only name an entry of the archive, never a file of this device.
final class EPUBArchive {
    /// Larger entries are not served: no real chapter, font or picture comes close.
    static let maximumEntrySize: UInt64 = 64 * 1024 * 1024

    private let archive: Archive
    private let files: [String: Entry]
    private let lock = NSLock()

    init(fileURL: URL) throws {
        guard let archive = try? Archive(url: fileURL, accessMode: .read, pathEncoding: nil) else {
            throw ComicReadError.corruptArchive
        }
        self.archive = archive
        files = Dictionary(archive.filter { $0.type == .file }.map { ($0.path, $0) },
                           uniquingKeysWith: { first, _ in first })
    }

    func data(at path: String) -> Data? {
        guard let entry = files[path], entry.uncompressedSize <= Self.maximumEntrySize else { return nil }
        lock.lock()
        defer { lock.unlock() }
        var data = Data()
        guard (try? archive.extract(entry) { data.append($0) }) != nil else { return nil }
        return data
    }
}

/// A text EPUB (a novel): reflowable chapters of XHTML, as opposed to the image-per-page comic
/// EPUBs that `EPUBPageProvider` reads.
struct TextEPUBBook {
    struct Chapter: Equatable {
        /// Path inside the archive.
        let path: String
        let length: Int
    }

    /// One line of the table of contents.
    struct ContentsEntry: Equatable, Identifiable {
        let id: Int
        let title: String
        let chapter: Int
        let fragment: String?
        /// Nesting depth, 0 at the top.
        let level: Int
    }

    let archive: EPUBArchive
    let chapters: [Chapter]
    let contents: [ContentsEntry]
    /// Path of the cover picture inside the archive.
    let coverPath: String?
    let title: String?
    let positions: TextPositionMap

    /// Font obfuscation, which only hides embedded fonts: not DRM.
    static let fontObfuscationAlgorithms: Set<String> = [
        "http://www.idpf.org/2008/embedding",
        "http://ns.adobe.com/pdf/enc#RC"
    ]

    /// The text book in the file, or nil when it is not one (a comic EPUB, or no usable package).
    /// Throws `ComicReadError.protectedByDRM` for a book that is encrypted.
    static func open(fileURL: URL) throws -> TextEPUBBook? {
        let archive = try EPUBArchive(fileURL: fileURL)
        let read = archive.data(at:)
        guard let (package, directory) = EPUBPageProvider.package(read: read) else { return nil }
        let documents = readingOrder(of: package).map { EPUBPageProvider.resolve($0.href, against: directory) }
        let encrypted = encryptedPaths(read: read)
        if encrypted == nil || documents.contains(where: { encrypted?.contains($0) == true }) {
            throw ComicReadError.protectedByDRM
        }
        guard let chapters = textChapters(package: package, directory: directory, read: read) else { return nil }
        guard encrypted?.isEmpty == true else { throw ComicReadError.protectedByDRM }

        return TextEPUBBook(
            archive: archive,
            chapters: chapters,
            contents: contents(package: package, directory: directory, chapters: chapters, read: read),
            coverPath: coverPath(package: package, directory: directory, read: read),
            title: package.title,
            positions: TextPositionMap(lengths: chapters.map(\.length))
        )
    }

    static func isTextBook(read: (String) -> Data?) -> Bool {
        guard let (package, directory) = EPUBPageProvider.package(read: read) else { return false }
        return textChapters(package: package, directory: directory, read: read) != nil
    }

    // MARK: - Classification

    private static func readingOrder(of package: EPUBPageProvider.Package) -> [EPUBPageProvider.Package.Item] {
        let linear = package.spine.filter { !package.nonLinear.contains($0) }
        return (linear.isEmpty ? package.spine : linear)
            .compactMap { package.manifest[$0] }
            .filter { $0.mediaType.contains("html") }
    }

    /// The chapters of a text book; nil for a comic. Fixed layout is always a comic. Otherwise it
    /// takes prose: a novel with a cover and illustrations is text, a picture per page with a
    /// caption or a credits page is not.
    private static func textChapters(package: EPUBPageProvider.Package, directory: String,
                                     read: (String) -> Data?) -> [Chapter]? {
        if package.isPrePaginated || isFixedLayoutForBooks(read: read) { return nil }
        let chapters = readingOrder(of: package).map { item in
            let path = EPUBPageProvider.resolve(item.href, against: directory)
            return Chapter(path: path, length: read(path).map { visibleText($0).utf16.count } ?? 0)
        }
        let characters = chapters.reduce(0) { $0 + $1.length }
        guard characters > 0 else { return nil }
        let picturePages = EPUBPageProvider.spineImagePaths(read: read).count
        if picturePages > 0, characters < max(1000, picturePages * 500) { return nil }
        return chapters
    }

    /// Apple Books' own way of declaring fixed layout, common in comics made for it.
    private static func isFixedLayoutForBooks(read: (String) -> Data?) -> Bool {
        guard let data = read("META-INF/com.apple.ibooks.display-options.xml") else { return false }
        let text = String(decoding: data, as: UTF8.self)
        return text.range(of: #"name\s*=\s*["']fixed-layout["'][^>]*>\s*true"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The text a reader would see: no markup, no head, scripts or styles, spaces collapsed.
    static func visibleText(_ data: Data) -> String {
        var text = decode(data)
        for pattern in [#"<!--[\s\S]*?-->"#, #"<head\b[\s\S]*?</head\s*>"#, #"<script\b[\s\S]*?</script\s*>"#,
                        #"<style\b[\s\S]*?</style\s*>"#, #"<\?[\s\S]*?\?>"#, #"<![^>]*>"#, #"<[^>]*>"#] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        // An entity is one character, whichever it is: only the length matters here.
        text = text.replacingOccurrences(of: #"&#?[A-Za-z0-9]+;"#, with: "x", options: .regularExpression)
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func decode(_ data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]),
           let text = String(data: data, encoding: .utf16) {
            return text
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - DRM

    /// The files encrypted with something other than font obfuscation; nil when the encryption
    /// can't be understood, or is Apple's (`sinf.xml`).
    static func encryptedPaths(read: (String) -> Data?) -> Set<String>? {
        if read("META-INF/sinf.xml") != nil { return nil }
        guard let data = read("META-INF/encryption.xml") else { return [] }
        let collector = EncryptionParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = collector
        guard parser.parse() else { return nil }
        var paths = Set<String>()
        for item in collector.items where !fontObfuscationAlgorithms.contains(item.algorithm) {
            guard !item.uri.isEmpty else { return nil }
            paths.insert(EPUBPageProvider.resolve(item.uri, against: ""))
        }
        return paths
    }

    private final class EncryptionParser: NSObject, XMLParserDelegate {
        var items: [(algorithm: String, uri: String)] = []
        private var algorithm = ""
        private var uri = ""

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            switch elementName {
            case "EncryptedData": (algorithm, uri) = ("", "")
            case "EncryptionMethod": if algorithm.isEmpty { algorithm = attributes["Algorithm"] ?? "" }
            case "CipherReference": uri = attributes["URI"] ?? ""
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if elementName == "EncryptedData" { items.append((algorithm, uri)) }
        }
    }

    // MARK: - Cover

    private static func coverPath(package: EPUBPageProvider.Package, directory: String,
                                  read: (String) -> Data?) -> String? {
        let declared = package.manifest.values.first { $0.properties.contains("cover-image") }
            ?? package.coverID.flatMap { package.manifest[$0] }
        if let declared, declared.mediaType.hasPrefix("image/") {
            return EPUBPageProvider.resolve(declared.href, against: directory)
        }
        // Otherwise the picture on the first page, if it has one.
        guard let first = readingOrder(of: package).first else { return nil }
        let path = EPUBPageProvider.resolve(first.href, against: directory)
        guard let page = read(path), let source = EPUBPageProvider.firstImageReference(in: page) else { return nil }
        return EPUBPageProvider.resolve(source, against: (path as NSString).deletingLastPathComponent)
    }

    // MARK: - Table of contents

    /// The EPUB 3 navigation document, or else the EPUB 2 NCX.
    private static func contents(package: EPUBPageProvider.Package, directory: String,
                                 chapters: [Chapter], read: (String) -> Data?) -> [ContentsEntry] {
        let chapterByPath = Dictionary(chapters.enumerated().map { ($1.path, $0) }, uniquingKeysWith: { first, _ in first })
        func entries(at path: String, isNCX: Bool) -> [ContentsEntry] {
            guard let data = read(path) else { return [] }
            let folder = (path as NSString).deletingLastPathComponent
            var found: [ContentsEntry] = []
            for link in ContentsParser.links(in: data, isNCX: isNCX) {
                let target = link.href.hasPrefix("#") ? path : EPUBPageProvider.resolve(link.href, against: folder)
                guard let chapter = chapterByPath[target] else { continue }
                let parts = link.href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
                found.append(ContentsEntry(id: found.count, title: link.title, chapter: chapter,
                                           fragment: parts.count == 2 ? String(parts[1]) : nil, level: link.level))
            }
            return found
        }
        if let nav = package.manifest.values.first(where: { $0.properties.contains("nav") }) {
            let found = entries(at: EPUBPageProvider.resolve(nav.href, against: directory), isNCX: false)
            if !found.isEmpty { return found }
        }
        let ncx = package.tocID.flatMap { package.manifest[$0] }
            ?? package.manifest.values.first { $0.mediaType == "application/x-dtbncx+xml" }
        guard let ncx else { return [] }
        return entries(at: EPUBPageProvider.resolve(ncx.href, against: directory), isNCX: true)
    }

    private final class ContentsParser: NSObject, XMLParserDelegate {
        struct Link {
            var title = ""
            var href = ""
            var level = 0
        }

        private let isNCX: Bool
        private var links: [Link] = []
        private var depth = 0
        /// NCX: the entries still open, as indexes into `links`.
        private var open: [Int] = []
        private var collecting = false
        /// Nav: inside `<nav epub:type="toc">`.
        private var inContents = false

        private init(isNCX: Bool) { self.isNCX = isNCX }

        static func links(in data: Data, isNCX: Bool) -> [Link] {
            // HTML's named entities aren't XML: without a DTD the parser would stop at the first.
            let text = TextEPUBBook.decode(data)
                .replacingOccurrences(of: #"&(?!(amp|lt|gt|quot|apos|#)\b)[A-Za-z0-9]+;"#, with: " ",
                                      options: .regularExpression)
                .replacingOccurrences(of: #"<!DOCTYPE[^>]*>"#, with: "", options: .regularExpression)
            let delegate = ContentsParser(isNCX: isNCX)
            let parser = XMLParser(data: Data(text.utf8))
            parser.delegate = delegate
            parser.parse()
            return delegate.links.compactMap { link in
                var link = link
                link.title = link.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return link.title.isEmpty || link.href.isEmpty ? nil : link
            }
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            let name = elementName.components(separatedBy: ":").last ?? elementName
            if isNCX {
                switch name {
                case "navPoint":
                    open.append(links.count)
                    links.append(Link(level: open.count - 1))
                case "text":
                    collecting = !open.isEmpty
                case "content":
                    if let index = open.last { links[index].href = attributes["src"] ?? "" }
                default: break
                }
                return
            }
            switch name {
            case "nav":
                let type = attributes["epub:type"] ?? attributes["type"] ?? ""
                inContents = type.split(separator: " ").contains("toc")
            case "ol" where inContents:
                depth += 1
            case "a" where inContents:
                links.append(Link(href: attributes["href"] ?? "", level: max(depth - 1, 0)))
                collecting = true
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard collecting else { return }
            if isNCX {
                if let index = open.last { links[index].title += string }
            } else if !links.isEmpty {
                links[links.count - 1].title += string
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            switch elementName.components(separatedBy: ":").last ?? elementName {
            case "navPoint": if !open.isEmpty { open.removeLast() }
            case "text", "a": collecting = false
            case "ol" where inContents: depth -= 1
            case "nav": inContents = false
            default: break
            }
        }
    }
}

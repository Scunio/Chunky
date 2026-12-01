import Foundation
import ZIPFoundation

/// Comic EPUBs: fixed-layout books where every page is one image (the format digital comic
/// stores sell DRM-free). An EPUB is a ZIP; the reading order is the package's `spine`, and each
/// spine item is either an image or a small XHTML page wrapping one (`<img src>` or SVG
/// `<image href>`). The pages are those images, in that order.
///
/// Text EPUBs (novels) have no page images: they are refused as unsupported rather than shown
/// as a handful of illustrations. DRM-protected EPUBs can't be read either way (the images are
/// encrypted) and fail as unreadable.
final class EPUBPageProvider: ComicPageProvider {
    private let archive: Archive
    private let pages: [Entry]
    let comicInfoXML: Data?
    /// Same reason as `CBZPageProvider.extractionLock`.
    private let extractionLock = NSLock()

    private static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "bmp"]

    var pageCount: Int { pages.count }

    init(fileURL: URL) throws {
        guard let archive = try? Archive(url: fileURL, accessMode: .read, pathEncoding: nil) else {
            throw ComicReadError.corruptArchive
        }
        self.archive = archive
        let files = Dictionary(archive.filter { $0.type == .file }.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })

        func read(_ path: String) -> Data? {
            guard let entry = files[path] else { return nil }
            var data = Data()
            guard (try? archive.extract(entry) { data.append($0) }) != nil else { return nil }
            return data
        }

        var orderedPaths = Self.spineImagePaths(read: read)
        // A readable package whose pages show no images is a text book, not a comic. Only
        // without a usable package (an image folder zipped and renamed .epub) do the images in
        // name order stand in, like a CBZ.
        if orderedPaths.isEmpty, !Self.isTextBook(read: read) {
            orderedPaths = files.keys
                .filter { Self.imageExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        self.pages = orderedPaths.compactMap { files[$0] }
        guard !pages.isEmpty else { throw ComicReadError.unsupportedFormat }
        self.comicInfoXML = files.keys
            .first { ($0 as NSString).lastPathComponent.lowercased() == "comicinfo.xml" }
            .flatMap(read)
    }

    func image(atPage index: Int) throws -> PlatformImage {
        guard let data = try rawData(atPage: index), let image = PlatformImage.from(data: data) else {
            throw ComicReadError.corruptArchive
        }
        return image
    }

    func rawData(atPage index: Int) throws -> Data? {
        guard pages.indices.contains(index) else { throw ComicReadError.pageOutOfRange }
        extractionLock.lock()
        defer { extractionLock.unlock() }
        var data = Data()
        _ = try archive.extract(pages[index]) { data.append($0) }
        return data
    }

    // MARK: - Package

    /// The page images in spine order, as archive paths. Empty if the package can't be read.
    static func spineImagePaths(read: (String) -> Data?) -> [String] {
        guard let container = read("META-INF/container.xml"),
              let opfPath = PackageParser.rootfile(in: container),
              let opf = read(opfPath),
              let package = PackageParser.package(in: opf)
        else { return [] }
        let opfDirectory = (opfPath as NSString).deletingLastPathComponent

        var result: [String] = []
        for idref in package.spine {
            guard let item = package.manifest[idref] else { continue }
            let itemPath = resolve(item.href, against: opfDirectory)
            let path: String?
            if item.mediaType.hasPrefix("image/") {
                path = itemPath
            } else if let page = read(itemPath), let src = firstImageReference(in: page) {
                path = resolve(src, against: (itemPath as NSString).deletingLastPathComponent)
            } else {
                path = nil
            }
            if let path, imageExtensions.contains((path as NSString).pathExtension.lowercased()), result.last != path {
                result.append(path)
            }
        }
        return result
    }

    /// The first image an XHTML page shows: `<img src>` or SVG `<image href / xlink:href>`.
    static func firstImageReference(in page: Data) -> String? {
        let html = String(decoding: page, as: UTF8.self)
        let patterns = [
            #"<img\b[^>]*?\bsrc\s*=\s*["']([^"']+)["']"#,
            #"<image\b[^>]*?\b(?:xlink:)?href\s*=\s*["']([^"']+)["']"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let range = Range(match.range(at: 1), in: html)
            else { continue }
            return String(html[range])
        }
        return nil
    }

    /// `href` (relative, possibly percent-encoded, with `..`) as a path inside the archive.
    static func resolve(_ href: String, against directory: String) -> String {
        let clean = (href.components(separatedBy: "#").first ?? href).removingPercentEncoding ?? href
        let joined = clean.hasPrefix("/") ? String(clean.dropFirst()) : (directory.isEmpty ? clean : directory + "/" + clean)
        var parts: [Substring] = []
        for part in joined.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(part)
            }
        }
        return parts.joined(separator: "/")
    }

    private static func isTextBook(read: (String) -> Data?) -> Bool {
        guard let container = read("META-INF/container.xml"),
              let opfPath = PackageParser.rootfile(in: container),
              let opf = read(opfPath),
              let package = PackageParser.package(in: opf)
        else { return false }
        return package.spine.contains { package.manifest[$0]?.mediaType.contains("html") == true }
    }

    struct Package {
        struct Item { let href: String; let mediaType: String }
        var manifest: [String: Item] = [:]
        var spine: [String] = []
    }

    /// Minimal OPF/container reader: only the elements needed for the reading order.
    private final class PackageParser: NSObject, XMLParserDelegate {
        private var rootfile: String?
        private var package = Package()

        static func rootfile(in data: Data) -> String? {
            let delegate = PackageParser()
            let parser = XMLParser(data: data)
            parser.delegate = delegate
            parser.parse()
            return delegate.rootfile
        }

        static func package(in data: Data) -> Package? {
            let delegate = PackageParser()
            let parser = XMLParser(data: data)
            parser.delegate = delegate
            parser.shouldProcessNamespaces = true
            guard parser.parse() || !delegate.package.spine.isEmpty else { return nil }
            return delegate.package.spine.isEmpty ? nil : delegate.package
        }

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?, attributes: [String: String] = [:]
        ) {
            let name = (elementName as NSString).lastPathComponent.components(separatedBy: ":").last ?? elementName
            switch name {
            case "rootfile":
                if rootfile == nil { rootfile = attributes["full-path"] }
            case "item":
                if let id = attributes["id"], let href = attributes["href"] {
                    package.manifest[id] = Package.Item(href: href, mediaType: attributes["media-type"] ?? "")
                }
            case "itemref":
                if let idref = attributes["idref"] { package.spine.append(idref) }
            default:
                break
            }
        }
    }
}

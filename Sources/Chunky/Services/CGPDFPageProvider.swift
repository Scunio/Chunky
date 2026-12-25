import Foundation
import CoreGraphics

/// PDF pages drawn with CoreGraphics, for Apple TV, which has no PDFKit. It builds everywhere so
/// that it can be tested everywhere; the other platforms read PDFs with `PDFPageProvider`, which
/// also has their text.
final class CGPDFPageProvider: ComicPageProvider {
    /// The longest side of a rendered page: enough for a 4K screen, about 25 MB
    /// for a portrait page. Scanned PDFs declare pages far larger than that.
    static let maxPixelSide: CGFloat = 3000

    private let document: CGPDFDocument

    var pageCount: Int { document.numberOfPages }

    init(fileURL: URL, password: String? = nil) throws {
        guard Self.looksComplete(fileURL),
              let opened = PDFCrashGuard.run(fileURL, { CGPDFDocument(fileURL as CFURL) }),
              let document = opened
        else { throw ComicReadError.corruptArchive }
        // Many "protected" PDFs only restrict printing and open with an empty password.
        if document.isEncrypted, !document.isUnlocked, !document.unlockWithPassword("") {
            guard let password = password ?? PDFPasswords.password(for: fileURL), document.unlockWithPassword(password)
            else { throw ComicReadError.passwordRequired }
        }
        guard document.numberOfPages > 0 else { throw ComicReadError.corruptArchive }
        self.document = document
    }

    /// CoreGraphics crashes, instead of returning nil, on a file it can't parse (seen on the
    /// tvOS 27.3 Simulator), so a half downloaded or damaged PDF must never reach it: header at
    /// the start, and at the end a `startxref` that points at a cross-reference.
    static func looksComplete(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        func text(at offset: UInt64, count: Int) -> String {
            guard (try? file.seek(toOffset: offset)) != nil, let data = try? file.read(upToCount: count) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
        guard text(at: 0, count: 1024).contains("%PDF-"), let size = try? file.seekToEnd() else { return false }
        let tail = text(at: size > 2048 ? size - 2048 : 0, count: 2048)
        guard let marker = tail.range(of: "startxref", options: .backwards),
              let offset = UInt64(tail[marker.upperBound...].drop(while: \.isWhitespace).prefix(while: \.isNumber)),
              offset > 0, offset < size else { return false }
        // A table starts with "xref" and has a "trailer" before the end; a compressed one is an
        // object: "12 0 obj".
        if text(at: offset, count: 32).drop(while: \.isWhitespace).hasPrefix("xref"), !tail.contains("trailer") { return false }
        return text(at: offset, count: 32).range(of: #"^\s*(xref|\d+\s+\d+\s+obj)"#, options: .regularExpression) != nil
    }

    func pagePixelSize(atPage index: Int) throws -> CGSize? {
        displaySize(of: try page(at: index))
    }

    func image(atPage index: Int) throws -> PlatformImage {
        try render(atPage: index, maxSide: Self.maxPixelSide)
    }

    func coverImage(atPage index: Int, maxDimension: CGFloat) throws -> PlatformImage {
        try render(atPage: index, maxSide: maxDimension)
    }

    /// `CGPDFDocument` counts from 1.
    private func page(at index: Int) throws -> CGPDFPage {
        guard index >= 0, let page = document.page(at: index + 1) else { throw ComicReadError.pageOutOfRange }
        return page
    }

    /// The page as it's meant to be seen: a quarter turn swaps its sides.
    private func displaySize(of page: CGPDFPage) -> CGSize {
        // The crop box is the part meant to be seen; it's the media box when there is none.
        let box = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
        return page.rotationAngle % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    private func render(atPage index: Int, maxSide: CGFloat) throws -> PlatformImage {
        let page = try page(at: index)
        let size = displaySize(of: page)
        let scale = min(4, maxSide / max(size.width, size.height, 1))
        let width = Int((size.width * scale).rounded())
        let height = Int((size.height * scale).rounded())
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ComicReadError.corruptArchive }
        // PDF pages often have no background.
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // Scaled here: `getDrawingTransform` handles rotation and origin but never enlarges.
        context.scaleBy(x: scale, y: scale)
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                                     rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { throw ComicReadError.corruptArchive }
        return PlatformImage.from(cgImage: image)
    }
}

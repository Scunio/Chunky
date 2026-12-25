import CoreGraphics
import Foundation
import Testing

/// The PDF reader Apple TV uses; CoreGraphics is the same on every platform.
@Suite("PDF without PDFKit")
struct CGPDFPageProviderTests {
    /// Writes a one page PDF whose left half is black.
    private func makePDF(size: CGSize, password: String? = nil) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        var box = CGRect(origin: .zero, size: size)
        let info = password.map {
            [kCGPDFContextUserPassword: $0, kCGPDFContextOwnerPassword: $0] as CFDictionary
        }
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, info))
        context.beginPDFPage(nil)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size.width / 2, height: size.height))
        context.endPDFPage()
        context.closePDF()
        return url
    }

    private func pixels(of image: PlatformImage) throws -> CGSize {
        #if os(macOS)
        let cgImage = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #else
        let cgImage = try #require(image.cgImage)
        #endif
        return CGSize(width: cgImage.width, height: cgImage.height)
    }

    @Test("Pages render enlarged, up to the limit")
    func renderSize() throws {
        let small = try CGPDFPageProvider(fileURL: makePDF(size: CGSize(width: 200, height: 300)))
        #expect(small.pageCount == 1)
        #expect(try small.pagePixelSize(atPage: 0) == CGSize(width: 200, height: 300))
        #expect(try pixels(of: small.image(atPage: 0)) == CGSize(width: 800, height: 1200))
        #expect(try pixels(of: small.coverImage(atPage: 0, maxDimension: 150)) == CGSize(width: 100, height: 150))

        let huge = try CGPDFPageProvider(fileURL: makePDF(size: CGSize(width: 4000, height: 6000)))
        #expect(try pixels(of: huge.image(atPage: 0)) == CGSize(width: 2000, height: 3000))
    }

    @Test("A page outside the document is an error")
    func outOfRange() throws {
        let provider = try CGPDFPageProvider(fileURL: makePDF(size: CGSize(width: 20, height: 30)))
        #expect(throws: ComicReadError.self) { try provider.image(atPage: 1) }
        #expect(throws: ComicReadError.self) { try provider.image(atPage: -1) }
    }

    @Test("A password or a broken file is an error")
    func unreadable() throws {
        let locked = try makePDF(size: CGSize(width: 20, height: 30), password: "segreta")
        #expect(throws: ComicReadError.self) { try CGPDFPageProvider(fileURL: locked) }
        let broken = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        try Data("not a pdf".utf8).write(to: broken)
        #expect(throws: ComicReadError.self) { try CGPDFPageProvider(fileURL: broken) }
    }

    @Test("A half downloaded file is an error, not a crash")
    func truncated() throws {
        let whole = try Data(contentsOf: makePDF(size: CGSize(width: 600, height: 900)))
        let half = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        try whole.prefix(whole.count / 2).write(to: half)
        #expect(throws: ComicReadError.self) { try CGPDFPageProvider(fileURL: half) }
    }

    @Test("The right password opens a protected file")
    func password() throws {
        let locked = try makePDF(size: CGSize(width: 20, height: 30), password: "segreta")
        #expect(try CGPDFPageProvider(fileURL: locked, password: "segreta").pageCount == 1)
        #expect(throws: ComicReadError.passwordRequired) { try CGPDFPageProvider(fileURL: locked, password: "altra") }
        #if !os(tvOS)
        #expect(try PDFPageProvider(fileURL: locked, password: "segreta").pageCount == 1)
        #expect(throws: ComicReadError.passwordRequired) { try PDFPageProvider(fileURL: locked) }
        #endif
    }

    @Test("A file that never came back from opening is not opened again")
    func crashGuard() throws {
        let url = try makePDF(size: CGSize(width: 20, height: 30))
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        #expect(PDFCrashGuard.run(url, defaults: defaults) { 1 } == 1)
        #expect(PDFCrashGuard.run(url, defaults: defaults) { 2 } == 2)
        // What a crash leaves behind: the attempt counted before opening.
        let entry = try #require(PDFCrashGuard.entry(for: url))
        defaults.set([entry: 1], forKey: PDFCrashGuard.defaultsKey)
        #expect(PDFCrashGuard.run(url, defaults: defaults) { 3 } == 3)
        defaults.set([entry: 2], forKey: PDFCrashGuard.defaultsKey)
        #expect(PDFCrashGuard.run(url, defaults: defaults) { 4 } == nil)
    }

    /// Red (the red channel) of the pixel at a fraction of the image, from its top left corner.
    private func red(of image: PlatformImage, x: CGFloat, y: CGFloat) throws -> UInt8 {
        #if os(macOS)
        let cgImage = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #else
        let cgImage = try #require(image.cgImage)
        #endif
        let data = try #require(cgImage.dataProvider?.data) as Data
        let row = Int(CGFloat(cgImage.height - 1) * y), column = Int(CGFloat(cgImage.width - 1) * x)
        return data[row * cgImage.bytesPerRow + column * cgImage.bitsPerPixel / 8]
    }

    @Test("The page is drawn where it belongs, also when rotated or with a shifted box")
    func content() throws {
        let plain = try CGPDFPageProvider(fileURL: makePDF(size: CGSize(width: 200, height: 300))).image(atPage: 0)
        #expect(try red(of: plain, x: 0.25, y: 0.5) < 40)
        #expect(try red(of: plain, x: 0.75, y: 0.5) > 215)

        // A quarter turn clockwise: the black left half ends up on top.
        let turned = try CGPDFPageProvider(fileURL: handmadePDF(box: "0 0 200 300", rotate: 90, fill: "0 0 100 300"))
        #expect(try turned.pagePixelSize(atPage: 0) == CGSize(width: 300, height: 200))
        let turnedImage = try turned.image(atPage: 0)
        #expect(try red(of: turnedImage, x: 0.5, y: 0.25) < 40)
        #expect(try red(of: turnedImage, x: 0.5, y: 0.75) > 215)

        let shifted = try CGPDFPageProvider(fileURL: handmadePDF(box: "50 70 250 370", rotate: 0, fill: "50 70 100 300"))
            .image(atPage: 0)
        #expect(try red(of: shifted, x: 0.25, y: 0.5) < 40)
        #expect(try red(of: shifted, x: 0.75, y: 0.5) > 215)
    }

    @Test("Only the crop box is shown, turned as the page asks")
    func cropAndRotation() throws {
        // A 200x300 page cropped to its black left half.
        let url = try handmadePDF(box: "0 0 200 300", rotate: 90, fill: "0 0 100 300", crop: "0 0 100 300")
        var providers: [ComicPageProvider] = [try CGPDFPageProvider(fileURL: url)]
        #if !os(tvOS)
        providers.append(try PDFPageProvider(fileURL: url))
        #endif
        for provider in providers {
            #expect(try provider.pagePixelSize(atPage: 0) == CGSize(width: 300, height: 100))
            let image = try provider.image(atPage: 0)
            #expect(try red(of: image, x: 0.1, y: 0.1) < 40)
            #expect(try red(of: image, x: 0.9, y: 0.9) < 40)
        }
    }

    /// `CGContext` can't write rotated pages: a one page PDF written by hand.
    private func handmadePDF(box: String, rotate: Int, fill: String, crop: String? = nil) throws -> URL {
        let stream = "0 g \(fill) re f"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [\(box)] /CropBox [\(crop ?? box)] /Rotate \(rotate) /Contents 4 0 R >>",
            "<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream"
        ]
        var pdf = "%PDF-1.4\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        try Data(pdf.utf8).write(to: url)
        return url
    }
}

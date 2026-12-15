import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import ZIPFoundation

/// Sample comics for the "try Chunky without your own library" button on the empty library.
/// Apple TV has no file picker and App Review has no NAS to connect, so without these a
/// reviewer (or a curious new user) sees an empty screen and can't try the reader. The pages are
/// drawn here, so the app ships no extra assets and nothing needs licensing.
enum DemoComics {
    static let titles = ["Chunky Demo 1", "Chunky Demo 2"]
    static let pagesPerComic = 6
    private static let pageSize = CGSize(width: 1200, height: 1800)

    /// Writes the demo CBZ files into a fresh temporary directory and returns it with the URLs.
    /// The caller imports them and then removes the directory.
    static func makeFiles() -> (directory: URL, files: [URL])? {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("chunky-demo-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        var files: [URL] = []
        for (index, title) in titles.enumerated() {
            let url = directory.appendingPathComponent("\(title).cbz")
            if writeComic(number: index + 1, to: url) { files.append(url) }
        }
        guard !files.isEmpty else {
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
        return (directory, files)
    }

    private static func writeComic(number: Int, to url: URL) -> Bool {
        guard let archive = try? Archive(url: url, accessMode: .create, pathEncoding: nil) else { return false }
        for page in 1...pagesPerComic {
            guard let data = renderPage(comic: number, page: page) else { return false }
            let name = String(format: "page%02d.png", page)
            do {
                try archive.addEntry(
                    with: name,
                    type: .file,
                    uncompressedSize: Int64(data.count),
                    provider: { position, bufferSize -> Data in
                        let start = Int(position)
                        let end = min(start + bufferSize, data.count)
                        return data.subdata(in: start..<end)
                    }
                )
            } catch {
                return false
            }
        }
        return true
    }

    /// A colour-blocked page with the comic's number and the page number in the middle, so
    /// page turns, zoom and the page counter are all easy to see.
    private static func renderPage(comic: Int, page: Int) -> Data? {
        let size = pageSize
        guard let context = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }

        let hue = CGFloat((comic * 3 + page) % 12) / 12
        let background = CGColor(red: 0.12 + 0.5 * hue, green: 0.35 + 0.3 * (1 - hue), blue: 0.85 - 0.5 * hue, alpha: 1)
        let panel = CGColor(red: 1, green: 1, blue: 1, alpha: 0.9)
        context.setFillColor(background)
        context.fill(CGRect(origin: .zero, size: size))

        // Three panels like a comic page.
        context.setFillColor(panel)
        let margin: CGFloat = 70
        let gutter: CGFloat = 40
        let panelHeight = (size.height - 2 * margin - 2 * gutter) / 3
        for row in 0..<3 {
            let y = margin + CGFloat(row) * (panelHeight + gutter)
            context.fill(CGRect(x: margin, y: y, width: size.width - 2 * margin, height: panelHeight))
        }

        let dark = CGColor(red: 0.08, green: 0.08, blue: 0.12, alpha: 1)
        draw("Chunky Demo \(comic)", at: CGPoint(x: size.width / 2, y: size.height - margin - panelHeight / 2 + 40),
             fontSize: 110, color: dark, in: context)
        draw("\(page) / \(pagesPerComic)", at: CGPoint(x: size.width / 2, y: size.height / 2 - 60),
             fontSize: 260, color: dark, in: context)
        draw("Sample page", at: CGPoint(x: size.width / 2, y: margin + panelHeight / 2 - 30),
             fontSize: 90, color: dark, in: context)

        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// Draws `text` centred horizontally on `point.x`, baseline at `point.y` (bitmap contexts
    /// are y-up, so no flip is needed).
    private static func draw(_ text: String, at point: CGPoint, fontSize: CGFloat, color: CGColor, in context: CGContext) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        context.textPosition = CGPoint(x: point.x - CGFloat(width) / 2, y: point.y)
        CTLineDraw(line, context)
    }
}

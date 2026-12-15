import CoreGraphics
import Foundation

/// Finds the panels of a comic page, for reading one panel at a time.
///
/// Classic page layouts separate panels with gutters: strips of the page's background color
/// (usually white, sometimes black) that run across the whole page or across a whole tier.
/// The page is cut recursively along those strips (an "X-Y cut"): first into tiers, each tier
/// into panels, each panel again if it still contains a full-length gutter. What comes out is
/// already in reading order: tiers top to bottom, panels left to right (right to left for a
/// manga).
///
/// Pages without clear gutters (splash pages, borderless art, panels that overlap) give no
/// panels: the reader then shows the whole page, which is the right fallback.
enum PanelDetector {
    /// Working width: plenty to find gutters, fast enough to run on every page turn.
    static let analysisWidth = 600
    /// A pixel this close to the background color is gutter.
    static let tolerance = 40
    /// A row/column is a gutter when at least this share of it is background (scans, noise
    /// and lettering that crosses a gutter still leave it mostly clear).
    static let gutterShare = 0.985
    /// Panels smaller than this share of the page are noise (page numbers, signatures).
    static let minimumPanelArea = 0.015

    /// Panels in reading order, as rects normalized to the page (origin top-left, 0…1).
    static func panels(in image: CGImage, rightToLeft: Bool = false) -> [CGRect] {
        // Panels bordering the gutter on their sides first (balloons crossing the gutters don't
        // matter); pages that give fewer than two that way fall back to cutting along clear lines.
        let framed = PanelFrameDetector.panels(in: image, rightToLeft: rightToLeft)
        if framed.count >= 2 { return framed }
        // Light pages: a pixel is gutter only if its *darkest* channel is light too, so a pale
        // yellow sky isn't mistaken for white paper. Dark pages: the lightest channel instead.
        guard var bitmap = GrayBitmap(image: image, width: analysisWidth, channel: .darkest) else { return [] }
        var background = bitmap.borderColor()
        if background < 128 {
            guard let lightest = GrayBitmap(image: image, width: analysisWidth, channel: .lightest) else { return [] }
            bitmap = lightest
            background = bitmap.borderColor()
        }
        var found: [PixelRect] = []
        cut(bitmap, background: background,
            rect: PixelRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height),
            horizontalFirst: true, rightToLeft: rightToLeft, depth: 0, into: &found)
        let page = Double(bitmap.width * bitmap.height)
        let panels = found
            .filter { Double($0.width * $0.height) / page >= minimumPanelArea }
            .map { CGRect(x: CGFloat($0.x) / CGFloat(bitmap.width), y: CGFloat($0.y) / CGFloat(bitmap.height),
                          width: CGFloat($0.width) / CGFloat(bitmap.width), height: CGFloat($0.height) / CGFloat(bitmap.height)) }
        // One "panel" covering (almost) the whole page means no layout was found.
        if panels.count == 1, panels[0].width * panels[0].height > 0.8 { return [] }
        return panels
    }

    /// Tiers (rows of panels sharing vertical extent) top to bottom, each left to right (right to
    /// left for a manga).
    static func readingOrder(_ rects: [CGRect], rightToLeft: Bool) -> [CGRect] {
        var tiers: [[CGRect]] = []
        for rect in rects.sorted(by: { $0.minY < $1.minY }) {
            let sharesTier: ([CGRect]) -> Bool = { tier in
                tier.contains { min($0.maxY, rect.maxY) - max($0.minY, rect.minY) > 0.4 * min($0.height, rect.height) }
            }
            if let index = tiers.firstIndex(where: sharesTier) { tiers[index].append(rect) } else { tiers.append([rect]) }
        }
        return tiers.flatMap { $0.sorted { rightToLeft ? $0.minX > $1.minX : $0.minX < $1.minX } }
    }

    struct PixelRect: Equatable {
        var x: Int, y: Int, width: Int, height: Int
    }

    private static func cut(_ bitmap: GrayBitmap, background: Int, rect: PixelRect,
                            horizontalFirst: Bool, rightToLeft: Bool, depth: Int, into result: inout [PixelRect]) {
        guard let trimmed = bitmap.trim(rect, background: background) else { return }
        guard depth < 8 else { result.append(trimmed); return }
        for horizontal in horizontalFirst ? [true, false] : [false, true] {
            var parts = bitmap.split(trimmed, background: background, horizontally: horizontal)
            guard parts.count > 1 else { continue }
            if !horizontal && rightToLeft { parts.reverse() }
            for part in parts {
                cut(bitmap, background: background, rect: part, horizontalFirst: !horizontal,
                    rightToLeft: rightToLeft, depth: depth + 1, into: &result)
            }
            return
        }
        result.append(trimmed)
    }

    /// The page downscaled, one byte per pixel: the darkest or the lightest of its RGB channels.
    struct GrayBitmap {
        enum Channel { case darkest, lightest }

        let width: Int
        let height: Int
        let pixels: [UInt8]
        /// Set by `floodGutter`: the background connected to the page edge.
        private(set) var gutterMask: [Bool]?

        init?(image: CGImage, width targetWidth: Int, channel: Channel) {
            guard image.width > 0, image.height > 0 else { return nil }
            let width = min(targetWidth, image.width)
            let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded()))
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = rgba.withUnsafeMutableBytes { raw -> Bool in
                guard let context = CGContext(
                    data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ) else { return false }
                context.interpolationQuality = .medium
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            var buffer = [UInt8](repeating: 0, count: width * height)
            for index in 0..<(width * height) {
                let red = rgba[index * 4], green = rgba[index * 4 + 1], blue = rgba[index * 4 + 2]
                buffer[index] = channel == .darkest ? min(red, green, blue) : max(red, green, blue)
            }
            self.width = width
            self.height = height
            pixels = buffer
        }

        init(width: Int, height: Int, pixels: [UInt8]) {
            self.width = width
            self.height = height
            self.pixels = pixels
        }

        func value(_ x: Int, _ y: Int) -> Int { Int(pixels[y * width + x]) }

        func isGutter(_ x: Int, _ y: Int) -> Bool { gutterMask?[y * width + x] ?? false }

        /// Marks the gutter: background pixels reachable from the page edge. The white inside a
        /// balloon or a sky is background-colored too, but enclosed, so it is not gutter.
        mutating func floodGutter(background: Int) {
            var mask = [Bool](repeating: false, count: width * height)
            var stack: [Int] = []
            func isBackground(_ index: Int) -> Bool { abs(Int(pixels[index]) - background) <= PanelDetector.tolerance }
            func seed(_ index: Int) {
                if !mask[index], isBackground(index) { mask[index] = true; stack.append(index) }
            }
            for x in 0..<width { seed(x); seed((height - 1) * width + x) }
            for y in 0..<height { seed(y * width); seed(y * width + width - 1) }
            while let index = stack.popLast() {
                let x = index % width, y = index / width
                if x > 0 { seed(index - 1) }
                if x < width - 1 { seed(index + 1) }
                if y > 0 { seed(index - width) }
                if y < height - 1 { seed(index + width) }
            }
            gutterMask = mask
        }

        /// The most common tone along the page's outer edge: the gutter color.
        func borderColor() -> Int {
            var histogram = [Int](repeating: 0, count: 256)
            for x in 0..<width {
                histogram[value(x, 0)] += 1
                histogram[value(x, height - 1)] += 1
            }
            for y in 0..<height {
                histogram[value(0, y)] += 1
                histogram[value(width - 1, y)] += 1
            }
            // Bucketed, so a slightly uneven scan still has one clear peak.
            var best = 0
            var bestCount = -1
            for center in stride(from: 0, to: 256, by: 8) {
                let count = histogram[max(0, center - 12)...min(255, center + 12)].reduce(0, +)
                if count > bestCount { best = center; bestCount = count }
            }
            return best
        }

        private func isBackground(_ x: Int, _ y: Int, _ background: Int) -> Bool {
            abs(value(x, y) - background) <= PanelDetector.tolerance
        }

        private func lineIsGutter(_ rect: PixelRect, index: Int, horizontal: Bool, background: Int) -> Bool {
            let length = horizontal ? rect.width : rect.height
            guard length > 0 else { return true }
            var clear = 0
            for offset in 0..<length {
                let (x, y) = horizontal ? (rect.x + offset, index) : (index, rect.y + offset)
                if isBackground(x, y, background) { clear += 1 }
            }
            return Double(clear) / Double(length) >= PanelDetector.gutterShare
        }

        /// The rect shrunk to its content (no gutter rows/columns around it); nil if empty.
        func trim(_ rect: PixelRect, background: Int) -> PixelRect? {
            var top = rect.y, bottom = rect.y + rect.height - 1
            var left = rect.x, right = rect.x + rect.width - 1
            while top <= bottom, lineIsGutter(PixelRect(x: left, y: 0, width: right - left + 1, height: 0), index: top, horizontal: true, background: background) { top += 1 }
            while bottom >= top, lineIsGutter(PixelRect(x: left, y: 0, width: right - left + 1, height: 0), index: bottom, horizontal: true, background: background) { bottom -= 1 }
            guard top <= bottom else { return nil }
            while left <= right, lineIsGutter(PixelRect(x: 0, y: top, width: 0, height: bottom - top + 1), index: left, horizontal: false, background: background) { left += 1 }
            while right >= left, lineIsGutter(PixelRect(x: 0, y: top, width: 0, height: bottom - top + 1), index: right, horizontal: false, background: background) { right -= 1 }
            guard left <= right else { return nil }
            return PixelRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        }

        /// Splits along full-length gutters: into tiers (`horizontally`, cuts between rows) or
        /// into side-by-side panels. A gutter must be at least 0.4% of the page thick, so a
        /// single light row inside the art doesn't count.
        func split(_ rect: PixelRect, background: Int, horizontally: Bool) -> [PixelRect] {
            let start = horizontally ? rect.y : rect.x
            let end = start + (horizontally ? rect.height : rect.width)
            let minimumGutter = max(2, (horizontally ? height : width) * 4 / 1000)
            var parts: [PixelRect] = []
            var segmentStart: Int?
            var gutterRun = 0
            for index in start..<end {
                let gutter = lineIsGutter(rect, index: index, horizontal: horizontally, background: background)
                if gutter {
                    gutterRun += 1
                    if let begin = segmentStart, gutterRun >= minimumGutter {
                        parts.append(makePart(rect, from: begin, to: index - gutterRun + 1, horizontally: horizontally))
                        segmentStart = nil
                    }
                } else {
                    if segmentStart == nil { segmentStart = index }
                    gutterRun = 0
                }
            }
            if let begin = segmentStart {
                parts.append(makePart(rect, from: begin, to: end, horizontally: horizontally))
            }
            return parts
        }

        private func makePart(_ rect: PixelRect, from begin: Int, to end: Int, horizontally: Bool) -> PixelRect {
            horizontally
                ? PixelRect(x: rect.x, y: begin, width: rect.width, height: end - begin)
                : PixelRect(x: begin, y: rect.y, width: end - begin, height: rect.height)
        }
    }
}

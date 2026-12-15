import CoreGraphics
import Foundation

/// Panels as rectangles whose sides border the gutter, for pages where balloons and art spill over
/// the gutters.
///
/// The "cut along a clear gutter line" method of `PanelDetector` needs a row or column that is
/// clear across the whole tier. On many pages (Disney and Franco-Belgian comics above all) a
/// balloon or a tail crosses every gutter, so no line is clear and several panels come out as one.
/// Here the gutter is the background connected to the page edge (the white inside a balloon is
/// not), and a panel is a rectangle whose four sides mostly border it. A balloon hides part of one
/// side, rarely all four.
enum PanelFrameDetector {
    /// Working width: the frame is found on its sides, a coarse bitmap is enough.
    static let analysisWidth = 400
    /// Every side must border the gutter for at least this share of its length, and on average
    /// for `minimumMeanSupport`.
    static let minimumSideSupport = 0.15
    static let minimumMeanSupport = 0.5
    /// A row/column is a candidate side when this share of the page's length borders the gutter.
    static let minimumCandidateShare = 0.08
    static let minimumPanelArea = 0.015
    /// The inside of a panel is art: little gutter (the white of a balloon is enclosed, so it is
    /// not gutter). Text pages are full of white connected to the page edge.
    static let maximumInteriorGutter = 0.2
    /// The panels found must hold most of the page's content, else they are fragments of something
    /// that is not a panel layout (an index, a text page).
    static let minimumContentCoverage = 0.85

    private struct Candidate {
        var x0: Int, y0: Int, x1: Int, y1: Int
        var support: Double
        var area: Int { (x1 - x0) * (y1 - y0) }
    }

    /// Panels in reading order (normalized, top-left origin); empty when no layout is found.
    static func panels(in image: CGImage, rightToLeft: Bool) -> [CGRect] {
        guard var bitmap = PanelDetector.GrayBitmap(image: image, width: analysisWidth, channel: .darkest) else { return [] }
        var background = bitmap.borderColor()
        if background < 128 {
            guard let lightest = PanelDetector.GrayBitmap(image: image, width: analysisWidth, channel: .lightest) else { return [] }
            bitmap = lightest
            background = bitmap.borderColor()
        }
        bitmap.floodGutter(background: background)
        let sides = SideSupport(bitmap)
        let accepted = accept(candidates(sides))
        guard coversContent(accepted, sides) else { return [] }
        let width = Double(bitmap.width), height = Double(bitmap.height)
        let rects = accepted.map {
            CGRect(x: Double($0.x0) / width, y: Double($0.y0) / height,
                   width: Double($0.x1 - $0.x0 + 1) / width, height: Double($0.y1 - $0.y0 + 1) / height)
        }
        if rects.count == 1, rects[0].width * rects[0].height > 0.8 { return [] }
        return PanelDetector.readingOrder(rects, rightToLeft: rightToLeft)
    }

    /// Prefix sums of "this pixel borders the gutter on that side", tolerant to one pixel across.
    private struct SideSupport {
        let width: Int
        let height: Int
        let top: [[Int]]
        let bottom: [[Int]]
        let left: [[Int]]
        let right: [[Int]]
        /// Integral image of the gutter: `gutterSum(x0, y0, x1, y1)` counts gutter pixels in a rect.
        private let gutterIntegral: [Int]

        func gutterSum(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> Int {
            let stride = width + 1
            return gutterIntegral[(y1 + 1) * stride + x1 + 1] - gutterIntegral[y0 * stride + x1 + 1]
                - gutterIntegral[(y1 + 1) * stride + x0] + gutterIntegral[y0 * stride + x0]
        }

        init(_ bitmap: PanelDetector.GrayBitmap) {
            width = bitmap.width
            height = bitmap.height
            let w = width, h = height
            func gutter(_ x: Int, _ y: Int) -> Bool {
                x < 0 || y < 0 || x >= w || y >= h ? true : bitmap.isGutter(x, y)
            }
            var top = [Bool](repeating: false, count: w * h), bottom = top, left = top, right = top
            for y in 0..<h {
                for x in 0..<w where !gutter(x, y) {
                    let i = y * w + x
                    top[i] = gutter(x, y - 1)
                    bottom[i] = gutter(x, y + 1)
                    left[i] = gutter(x - 1, y)
                    right[i] = gutter(x + 1, y)
                }
            }
            var integral = [Int](repeating: 0, count: (w + 1) * (h + 1))
            for y in 0..<h {
                var row = 0
                for x in 0..<w {
                    row += gutter(x, y) ? 1 : 0
                    integral[(y + 1) * (w + 1) + x + 1] = integral[y * (w + 1) + x + 1] + row
                }
            }
            gutterIntegral = integral
            self.top = SideSupport.rowSums(top, w, h)
            self.bottom = SideSupport.rowSums(bottom, w, h)
            self.left = SideSupport.columnSums(left, w, h)
            self.right = SideSupport.columnSums(right, w, h)
        }

        private static func rowSums(_ map: [Bool], _ w: Int, _ h: Int) -> [[Int]] {
            var sums = [[Int]](repeating: [Int](repeating: 0, count: w + 1), count: h)
            for y in 0..<h {
                for x in 0..<w {
                    let near = (max(0, y - 1)...min(h - 1, y + 1)).contains { map[$0 * w + x] }
                    sums[y][x + 1] = sums[y][x] + (near ? 1 : 0)
                }
            }
            return sums
        }

        private static func columnSums(_ map: [Bool], _ w: Int, _ h: Int) -> [[Int]] {
            var sums = [[Int]](repeating: [Int](repeating: 0, count: h + 1), count: w)
            for x in 0..<w {
                for y in 0..<h {
                    let near = (max(0, x - 1)...min(w - 1, x + 1)).contains { map[y * w + $0] }
                    sums[x][y + 1] = sums[x][y] + (near ? 1 : 0)
                }
            }
            return sums
        }

        /// Rows/columns (one per cluster of neighbours: the strongest) that border the gutter
        /// along enough of the page to be the side of a panel.
        func strongLines(_ sums: [[Int]], length: Int) -> [Int] {
            var lines: [Int] = []
            var cluster: [Int] = []
            func close() {
                if let best = cluster.max(by: { sums[$0][length] < sums[$1][length] }) { lines.append(best) }
                cluster = []
            }
            for index in sums.indices where Double(sums[index][length]) >= PanelFrameDetector.minimumCandidateShare * Double(length) {
                if let last = cluster.last, index != last + 1 { close() }
                cluster.append(index)
            }
            close()
            return lines
        }
    }

    private static func candidates(_ sides: SideSupport) -> [Candidate] {
        let tops = sides.strongLines(sides.top, length: sides.width)
        let bottoms = sides.strongLines(sides.bottom, length: sides.width)
        let lefts = sides.strongLines(sides.left, length: sides.height)
        let rights = sides.strongLines(sides.right, length: sides.height)
        let minimumWidth = Int(0.08 * Double(sides.width)), minimumHeight = Int(0.06 * Double(sides.height))
        let pageArea = Double(sides.width * sides.height)
        var found: [Candidate] = []
        for y0 in tops {
            for y1 in bottoms where y1 - y0 >= minimumHeight {
                for x0 in lefts {
                    for x1 in rights where x1 - x0 >= minimumWidth {
                        guard Double((x1 - x0) * (y1 - y0)) / pageArea >= minimumPanelArea else { continue }
                        let supports = [
                            Double(sides.top[y0][x1 + 1] - sides.top[y0][x0]) / Double(x1 - x0 + 1),
                            Double(sides.bottom[y1][x1 + 1] - sides.bottom[y1][x0]) / Double(x1 - x0 + 1),
                            Double(sides.left[x0][y1 + 1] - sides.left[x0][y0]) / Double(y1 - y0 + 1),
                            Double(sides.right[x1][y1 + 1] - sides.right[x1][y0]) / Double(y1 - y0 + 1)
                        ]
                        guard let weakest = supports.min(), weakest >= minimumSideSupport else { continue }
                        let mean = supports.reduce(0, +) / 4
                        guard mean >= minimumMeanSupport else { continue }
                        let inside = Double(sides.gutterSum(x0, y0, x1, y1)) / Double((x1 - x0 + 1) * (y1 - y0 + 1))
                        guard inside <= maximumInteriorGutter else { continue }
                        found.append(Candidate(x0: x0, y0: y0, x1: x1, y1: y1, support: mean))
                    }
                }
            }
        }
        return found
    }

    /// Whether the panels hold at least `minimumContentCoverage` of the page's non-gutter pixels.
    private static func coversContent(_ panels: [Candidate], _ sides: SideSupport) -> Bool {
        let content = sides.width * sides.height - sides.gutterSum(0, 0, sides.width - 1, sides.height - 1)
        guard content > 0 else { return false }
        let covered = panels.reduce(0) { total, panel in
            total + (panel.x1 - panel.x0 + 1) * (panel.y1 - panel.y0 + 1) - sides.gutterSum(panel.x0, panel.y0, panel.x1, panel.y1)
        }
        return Double(covered) / Double(content) >= minimumContentCoverage
    }

    /// Smallest first: a rectangle that covers two real panels loses to the panels themselves,
    /// but still stands in for them when one of the two is missed.
    private static func accept(_ found: [Candidate]) -> [Candidate] {
        let ordered = found.sorted { $0.area != $1.area ? $0.area < $1.area : $0.support > $1.support }
        var accepted: [Candidate] = []
        for candidate in ordered {
            let overlaps = accepted.contains { other in
                let overlapX = min(candidate.x1, other.x1) - max(candidate.x0, other.x0)
                let overlapY = min(candidate.y1, other.y1) - max(candidate.y0, other.y0)
                return overlapX > 0 && overlapY > 0
                    && Double(overlapX * overlapY) > 0.15 * Double(min(candidate.area, other.area))
            }
            if !overlaps { accepted.append(candidate) }
        }
        return accepted
    }
}

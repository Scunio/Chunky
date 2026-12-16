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
    /// A frameless panel recovered from what the others leave out must be this big: smaller
    /// leftovers are balloons or limbs crossing a gutter, not panels.
    static let minimumRecoveredArea = 0.06
    /// How far a panel may grow to take in its frame line and the art spilling out of it (share
    /// of the page width), and how much of a side's length that art must cover to count.
    static let growthReach = 0.06
    static let growthShare = 0.04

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
        var accepted = accept(candidates(sides))
        guard coversContent(accepted, sides) else { return [] }
        // Only a layout that already holds together may be completed: on pages without frames the
        // leftovers are not panels.
        let framed = accepted
        accepted = grownToTheirArt(framed + uncoveredPanels(bitmap, sides, alreadyFound: framed), bitmap, sides)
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

    /// Panels with no frame of their own (art bleeding into the gutter on two or three sides, so
    /// the four-sides test misses them): what is left of the page's content once the panels found
    /// are taken away, if it is big enough to be a panel on its own. Thin leftovers (the margin of
    /// a neighbouring panel, a page number) vanish in the erosion.
    private static func uncoveredPanels(_ bitmap: PanelDetector.GrayBitmap, _ sides: SideSupport,
                                        alreadyFound found: [Candidate]) -> [Candidate] {
        guard found.count >= 2 else { return [] }
        let w = sides.width, h = sides.height
        var open = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w where !bitmap.isGutter(x, y) { open[y * w + x] = true } }
        for panel in found {
            for y in max(0, panel.y0 - 1)...min(h - 1, panel.y1 + 1) {
                for x in max(0, panel.x0 - 1)...min(w - 1, panel.x1 + 1) { open[y * w + x] = false }
            }
        }
        // Erosion by `radius`: only solid areas survive.
        let radius = max(3, w / 80)
        var solid = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w where open[y * w + x] {
            var all = true
            check: for dy in -radius...radius { for dx in -radius...radius {
                let nx = x + dx, ny = y + dy
                if nx < 0 || ny < 0 || nx >= w || ny >= h || !open[ny * w + nx] { all = false; break check }
            } }
            solid[y * w + x] = all
        } }
        var seen = [Bool](repeating: false, count: w * h)
        let pageArea = Double(w * h)
        var result: [Candidate] = []
        for start in 0..<(w * h) where solid[start] && !seen[start] {
            var stack = [start]
            seen[start] = true
            var x0 = w, y0 = h, x1 = 0, y1 = 0
            while let index = stack.popLast() {
                let x = index % w, y = index / w
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                where nx >= 0 && ny >= 0 && nx < w && ny < h && solid[ny * w + nx] && !seen[ny * w + nx] {
                    seen[ny * w + nx] = true
                    stack.append(ny * w + nx)
                }
            }
            // Back to the true extent of what the erosion shaved: the open pixels within reach.
            var ex0 = x0, ey0 = y0, ex1 = x1, ey1 = y1
            for y in max(0, y0 - 2 * radius)...min(h - 1, y1 + 2 * radius) {
                for x in max(0, x0 - 2 * radius)...min(w - 1, x1 + 2 * radius) where open[y * w + x] {
                    ex0 = min(ex0, x); ex1 = max(ex1, x); ey0 = min(ey0, y); ey1 = max(ey1, y)
                }
            }
            let candidate = Candidate(x0: ex0, y0: ey0, x1: ex1, y1: ey1, support: 0)
            guard candidate.x1 - candidate.x0 >= Int(0.08 * Double(w)),
                  candidate.y1 - candidate.y0 >= Int(0.06 * Double(h)),
                  Double(candidate.area) / pageArea >= minimumRecoveredArea else { continue }
            let clashes = found.contains { other in
                let overlapX = min(candidate.x1, other.x1) - max(candidate.x0, other.x0)
                let overlapY = min(candidate.y1, other.y1) - max(candidate.y0, other.y0)
                return overlapX > 0 && overlapY > 0
                    && Double(overlapX * overlapY) > 0.15 * Double(min(candidate.area, other.area))
            }
            if !clashes { result.append(candidate) }
        }
        return result
    }

    /// Art that spills out of a panel's frame (the frame line itself, a sound effect over the
    /// margin, feet below the last row) belongs to the panel: each side grows while the line just
    /// outside it still holds content that no panel claims, for a few percent of the page at most.
    /// Sides grow one pixel at a time, in turn, so neighbours share what lies between them.
    private static func grownToTheirArt(_ panels: [Candidate], _ bitmap: PanelDetector.GrayBitmap,
                                        _ sides: SideSupport) -> [Candidate] {
        let w = sides.width, h = sides.height
        var claimed = [Bool](repeating: false, count: w * h)
        for panel in panels {
            for y in panel.y0...panel.y1 { for x in panel.x0...panel.x1 { claimed[y * w + x] = true } }
        }
        func free(_ x: Int, _ y: Int) -> Bool { !claimed[y * w + x] && !bitmap.isGutter(x, y) }
        let reach = Int(growthReach * Double(w))
        var grown = panels
        for _ in 0..<reach {
            var grew = false
            for index in grown.indices {
                var panel = grown[index]
                let across = Double(panel.x1 - panel.x0 + 1), down = Double(panel.y1 - panel.y0 + 1)
                func claim(_ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) {
                    for y in y0...y1 { for x in x0...x1 { claimed[y * w + x] = true } }
                }
                if panel.y0 > 0, Double((panel.x0...panel.x1).filter { free($0, panel.y0 - 1) }.count) >= growthShare * across {
                    panel.y0 -= 1; claim(panel.x0, panel.y0, panel.x1, panel.y0); grew = true
                }
                if panel.y1 < h - 1, Double((panel.x0...panel.x1).filter { free($0, panel.y1 + 1) }.count) >= growthShare * across {
                    panel.y1 += 1; claim(panel.x0, panel.y1, panel.x1, panel.y1); grew = true
                }
                if panel.x0 > 0, Double((panel.y0...panel.y1).filter { free(panel.x0 - 1, $0) }.count) >= growthShare * down {
                    panel.x0 -= 1; claim(panel.x0, panel.y0, panel.x0, panel.y1); grew = true
                }
                if panel.x1 < w - 1, Double((panel.y0...panel.y1).filter { free(panel.x1 + 1, $0) }.count) >= growthShare * down {
                    panel.x1 += 1; claim(panel.x1, panel.y0, panel.x1, panel.y1); grew = true
                }
                grown[index] = panel
            }
            if !grew { break }
        }
        return grown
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

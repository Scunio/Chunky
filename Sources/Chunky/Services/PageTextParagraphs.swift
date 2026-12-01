import CoreGraphics
import Foundation

/// Turns a page's recognized lines into readable paragraphs, one per balloon/caption: OCR
/// returns every printed line on its own, and translating "WHERE DO YOU" and "THINK YOU'RE
/// GOING?" separately gives nonsense.
///
/// Two lines belong to the same balloon when the second starts right under the first (a gap
/// smaller than a line's height) and the two overlap horizontally. Balloons are then ordered
/// top to bottom, left to right — or right to left for a manga.
enum PageTextParagraphs {
    static func paragraphs(from lines: [RecognizedTextLine], rightToLeft: Bool = false) -> [String] {
        // Vision's normalized boxes have their origin at the bottom: flip to top-down.
        let boxes = lines
            .filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { (text: $0.text, rect: CGRect(x: $0.boundingBox.minX, y: 1 - $0.boundingBox.maxY,
                                               width: $0.boundingBox.width, height: $0.boundingBox.height)) }
            .sorted { $0.rect.minY < $1.rect.minY }

        var groups: [(rect: CGRect, lines: [String])] = []
        for box in boxes {
            if let index = groups.lastIndex(where: { belongs(box.rect, under: $0.rect) }) {
                groups[index].rect = groups[index].rect.union(box.rect)
                groups[index].lines.append(box.text)
            } else {
                groups.append((box.rect, [box.text]))
            }
        }

        // Reading order: rows of balloons top to bottom; within a row, by horizontal position.
        let ordered = groups.sorted { first, second in
            let sameRow = abs(first.rect.minY - second.rect.minY) < min(first.rect.height, second.rect.height) / 2
            if sameRow {
                return rightToLeft ? first.rect.minX > second.rect.minX : first.rect.minX < second.rect.minX
            }
            return first.rect.minY < second.rect.minY
        }
        return ordered.map { join($0.lines) }
    }

    private static func belongs(_ rect: CGRect, under group: CGRect) -> Bool {
        let lineHeight = max(rect.height, 0.005)
        let gap = rect.minY - group.maxY
        let overlap = min(rect.maxX, group.maxX) - max(rect.minX, group.minX)
        return gap < lineHeight * 1.2 && gap > -lineHeight && overlap > 0
    }

    /// Joins a balloon's lines with spaces, gluing back words hyphenated across lines.
    static func join(_ lines: [String]) -> String {
        var result = ""
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if result.hasSuffix("-"), let first = line.first, first.isLetter {
                result.removeLast()
                result += line
            } else {
                result += result.isEmpty ? line : " " + line
            }
        }
        return result
    }
}

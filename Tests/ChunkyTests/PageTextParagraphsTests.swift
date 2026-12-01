import CoreGraphics
import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// Righe OCR → nuvolette: le righe di una stessa nuvoletta vanno unite, nuvolette diverse no.
struct PageTextParagraphsTests {
    /// A line at `top` (0 = top of the page) in Vision's bottom-origin coordinates.
    private func line(_ text: String, x: CGFloat, top: CGFloat, width: CGFloat = 0.3, height: CGFloat = 0.03) -> RecognizedTextLine {
        RecognizedTextLine(text: text, boundingBox: CGRect(x: x, y: 1 - top - height, width: width, height: height))
    }

    @Test func linesOfOneBalloonAreJoined() {
        let lines = [
            line("WHERE DO YOU", x: 0.1, top: 0.10),
            line("THINK YOU'RE", x: 0.12, top: 0.135),
            line("GOING?", x: 0.15, top: 0.17, width: 0.1)
        ]
        #expect(PageTextParagraphs.paragraphs(from: lines) == ["WHERE DO YOU THINK YOU'RE GOING?"])
    }

    @Test func separateBalloonsStaySeparateInReadingOrder() {
        let lines = [
            line("SECOND", x: 0.6, top: 0.1),
            line("FIRST", x: 0.1, top: 0.1),
            line("THIRD", x: 0.3, top: 0.6)
        ]
        #expect(PageTextParagraphs.paragraphs(from: lines) == ["FIRST", "SECOND", "THIRD"])
        #expect(PageTextParagraphs.paragraphs(from: lines, rightToLeft: true) == ["SECOND", "FIRST", "THIRD"])
    }

    @Test func hyphenatedWordsAreGluedBack() {
        #expect(PageTextParagraphs.join(["INCRE-", "DIBLE!"]) == "INCREDIBLE!")
        #expect(PageTextParagraphs.join(["WAIT -", "- NO"]) == "WAIT - - NO")
    }

    @Test func emptyPageGivesNothing() {
        #expect(PageTextParagraphs.paragraphs(from: []).isEmpty)
        #expect(PageTextParagraphs.paragraphs(from: [line("  ", x: 0, top: 0)]).isEmpty)
    }
}

import CoreGraphics
import Testing

/// "Traduci pagina" sui manga: quando usare il riconoscimento dei documenti e in che ordine.
struct EastAsianPageTextTests {
    private func balloon(_ text: String, x: CGFloat, top: CGFloat) -> EastAsianPageText.Balloon {
        EastAsianPageText.Balloon(text: text, boundingBox: CGRect(x: x, y: 1 - top - 0.1, width: 0.1, height: 0.1))
    }

    @Test func japaneseBalloonsReadRightToLeftRowByRow() {
        let balloons = [
            balloon("変な\n森だわ", x: 0.8, top: 0.7),
            balloon("まあ\nステキ", x: 0.6, top: 0.1),
            balloon("今丁度", x: 0.8, top: 0.11)
        ]
        #expect(EastAsianPageText.paragraphs(from: balloons) == ["今丁度", "まあステキ", "変な森だわ"])
    }

    @Test func latinPagesKeepTheUsualRecognition() {
        #expect(EastAsianPageText.paragraphs(from: [balloon("WHERE ARE YOU GOING?", x: 0.1, top: 0.1)]) == nil)
        // A Japanese sound effect on an English page.
        let mixed = [balloon("WHERE ARE YOU GOING?", x: 0.1, top: 0.1), balloon("ドドドド", x: 0.5, top: 0.5)]
        #expect(EastAsianPageText.paragraphs(from: mixed) == nil)
        #expect(EastAsianPageText.paragraphs(from: []) == nil)
    }

    @Test func koreanKeepsItsSpaces() {
        #expect(EastAsianPageText.join("어디에\n가니") == "어디에 가니")
    }
}

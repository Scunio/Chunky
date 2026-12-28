import Foundation
import CoreGraphics
import Vision

/// Japanese, Chinese and Korean pages for "Traduci pagina".
///
/// `PageTextRecognizer` reads only the device's languages, and `VNRecognizeTextRequest` can't
/// read vertical Japanese even when asked to. The document recognizer (iOS and macOS 26) can,
/// detects the language by itself and returns one paragraph per balloon.
enum EastAsianPageText {
    struct Balloon: Equatable {
        let text: String
        /// Normalized, origin at the bottom left, like `RecognizedTextLine.boundingBox`.
        let boundingBox: CGRect
    }

    /// The page's balloons in reading order, or `nil` when the page isn't mostly East Asian
    /// text: the caller then keeps the usual recognition.
    static func paragraphs(from balloons: [Balloon]) -> [String]? {
        var eastAsian = 0
        var otherLetters = 0
        for scalar in balloons.flatMap({ $0.text.unicodeScalars }) {
            if isEastAsian(scalar) {
                eastAsian += 1
            } else if scalar.properties.isAlphabetic {
                otherLetters += 1
            }
        }
        // A sound effect or two on a Latin page must not switch it over.
        guard eastAsian >= 4, eastAsian >= otherLetters else { return nil }

        // Rows top to bottom, each read right to left as manga are.
        return balloons
            .sorted { first, second in
                let a = first.boundingBox, b = second.boundingBox
                if abs(a.maxY - b.maxY) < min(a.height, b.height) / 2 { return a.minX > b.minX }
                return a.maxY > b.maxY
            }
            .map { join($0.text) }
            .filter { !$0.isEmpty }
    }

    /// A balloon's columns are one sentence: Japanese and Chinese take no space between them,
    /// Korean does.
    static func join(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let isKorean = text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
        return lines.joined(separator: isKorean ? " " : "")
    }

    private static func isEastAsian(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3041...0x30FF,  // hiragana and katakana
             0x3400...0x4DBF, 0x4E00...0x9FFF,  // ideographs
             0xAC00...0xD7A3,  // hangul
             0xFF66...0xFF9F:  // half-width katakana
            true
        default:
            false
        }
    }

    #if !os(tvOS)
    @available(iOS 26.0, macOS 26.0, *)
    static func recognize(in image: CGImage) async -> [String]? {
        guard let observations = try? await RecognizeDocumentsRequest().perform(on: image) else { return nil }
        let balloons = observations.flatMap(\.document.paragraphs).map {
            Balloon(text: $0.transcript, boundingBox: $0.boundingRegion.boundingBox.cgRect)
        }
        return paragraphs(from: balloons)
    }
    #endif
}

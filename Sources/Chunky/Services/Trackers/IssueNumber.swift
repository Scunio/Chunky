import Foundation

/// The volume or chapter a comic's title says it is. Nothing found means nothing is sent.
struct IssueNumber: Equatable {
    var volume: Int?
    var chapter: Int?
    /// A number on its own at the end of the title, or after "#": either of the two.
    var bare: Int?

    /// The number to send for a series counted in `unit`: an explicit volume is never taken for
    /// a chapter, nor the other way round.
    func number(for unit: TrackerUnit) -> Int? {
        switch unit {
        case .volumes: volume ?? (chapter == nil ? bare : nil)
        case .chapters: chapter ?? (volume == nil ? bare : nil)
        }
    }

    /// The unit to propose when linking a series.
    var suggestedUnit: TrackerUnit { volume != nil && chapter == nil ? .volumes : .chapters }

    private static let digits = #"(\d{1,4}(?:[.,]\d{1,3})?)"#
    private static let volumePattern = #"(?<!\p{L})(?:volume|vol\.?|v\.?|tome|tomo|band|bd\.?)\s*"#
        + digits + #"(?![\p{L}\d])"#
    private static let chapterPattern = #"(?<!\p{L})(?:chapter|chapitre|capitolo|capítulo|kapitel|hoofdstuk"#
        + #"|chap\.?|cap\.?|ch\.?|c\.?|episode|ep\.?)\s*"# + digits + #"(?![\p{L}\d])"#
    private static let hashPattern = #"#\s*"# + digits
    /// Not the 23 of "X-23".
    private static let barePattern = #"(?<![\p{L}\d.,])(?<!\p{L}-)"# + digits + #"\s*(?=$|\s[-–—:]\s)"#

    /// `series` is cut off the start of the title first: "100 Bullets" says nothing about the issue.
    static func parse(_ title: String, series: String? = nil) -> IssueNumber {
        var text = title.replacingOccurrences(of: "_", with: " ")
        if let series, !series.isEmpty,
           let range = text.range(of: series.replacingOccurrences(of: "_", with: " "),
                                  options: [.anchored, .caseInsensitive, .diacriticInsensitive]) {
            text.removeSubrange(range)
        }
        // "(2019)", "[Digital]", "(of 5)", "3 of 5".
        text = text.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]|\{[^}]*\}"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)(?<=\d)\s+(?:of|di|de|von|van|sur)\s+\d+"#, with: "",
                                         options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)

        var result = IssueNumber()
        result.volume = value(volumePattern, in: text)
        result.chapter = value(chapterPattern, in: text)
        result.bare = value(hashPattern, in: text)
        if result.bare == nil, result.volume == nil, result.chapter == nil {
            result.bare = value(barePattern, in: text, skippingYears: true)
        }
        return result
    }

    /// The first match, as a whole number: "12.5" has only finished 12. Zero is not progress.
    private static func value(_ pattern: String, in text: String, skippingYears: Bool = false) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches {
            guard let range = Range(match.range(at: 1), in: text) else { continue }
            let found = String(text[range])
            if skippingYears, found.count == 4, let year = Int(found), (1900...2099).contains(year) { continue }
            guard let number = Double(found.replacingOccurrences(of: ",", with: ".")), number >= 1 else { continue }
            return Int(number)
        }
        return nil
    }
}

import Foundation

/// Grouping of the library by series.
///
/// Lives outside `LibraryView` because it's needed in two places — the grid and the Mac
/// sidebar — and duplicating it would mean seeing two different lists of groups in the
/// same window. Being pure logic, it's also the only part of the grouping that can be tested.
enum LibraryGrouping {
    /// Section for comics that don't belong to any series.
    static let ungroupedTitle = "Altri fumetti"

    struct Section: Identifiable {
        let title: String
        let comics: [ComicEntity]

        var id: String { title }

        /// Every comic in the group is finished (see `isFullyRead`).
        var isFullyRead: Bool { LibraryGrouping.isFullyRead(comics) }
    }

    /// A group is "all read" when it has comics and every one is finished: the header shows a
    /// checkmark, so a finished series reads as done at a glance.
    static func isFullyRead(_ comics: [ComicEntity]) -> Bool {
        !comics.isEmpty && comics.allSatisfy(\.isFinished)
    }

    /// Series sorted alphabetically; comics without a series end up in a separate section,
    /// at the bottom.
    static func sections(for comics: [ComicEntity]) -> [Section] {
        let groups = Dictionary(grouping: comics) { $0.seriesName ?? ungroupedTitle }
        return groups.keys.sorted { lhs, rhs in
            if lhs == ungroupedTitle { return false }
            if rhs == ungroupedTitle { return true }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }.map { key in
            Section(title: key, comics: (groups[key] ?? []).sorted { ($0.title ?? "") < ($1.title ?? "") })
        }
    }

    /// Pseudo-section for "recently added" (tvOS's Novità section in the library grid): its
    /// comics are grouped by date added, not by series, so a shared trailing-number range
    /// across them is coincidence, not an issue range — showing it would be nonsensical.
    static let recentTitle = "Novità"

    /// "TOPOLINO 3594-3687" when the titles end with a number (e.g. periodical issues):
    /// otherwise just the series name.
    static func headerText(title: String, comics: [ComicEntity]) -> String {
        if title == ungroupedTitle {
            return AppLocalization.localizedString("Altri fumetti", comment: "Ungrouped library section").uppercased()
        }
        if title == recentTitle {
            return AppLocalization.localizedString("Novità", comment: "Recently added library section").uppercased()
        }
        let numbers = comics.compactMap { issueNumber(fromTitle: $0.title ?? "") }
        guard let min = numbers.min(), let max = numbers.max(), numbers.count == comics.count else {
            return title.uppercased()
        }
        return min == max ? "\(title.uppercased()) \(min)" : "\(title.uppercased()) \(min)-\(max)"
    }

    /// The title as shown on screen. The section keys ("Altri fumetti", "Novità") are Italian
    /// source strings used for selection and grouping; a plain `Text(String)` would show them
    /// untranslated, so every place that displays a group title goes through here.
    static func displayTitle(_ title: String) -> String {
        if title == ungroupedTitle {
            return AppLocalization.localizedString("Altri fumetti", comment: "Ungrouped library section")
        }
        if title == recentTitle {
            return AppLocalization.localizedString("Novità", comment: "Recently added library section")
        }
        return title
    }

    static func issueNumber(fromTitle title: String) -> Int? {
        let cleaned = titleWithoutTrailingDecorations(title)
        guard let range = cleaned.range(of: #"\d+\s*$"#, options: .regularExpression) else { return nil }
        return Int(cleaned[range].trimmingCharacters(in: .whitespaces))
    }

    /// Strips from the tail of the title what scanned releases append after the issue
    /// number, so the number lands at the end of the string again and is recognizable
    /// once more: parenthesized groups ("Topolino 3652 (Panini 2025-11-19) [c2c CPPT Edition]"),
    /// additions introduced by a "+" ("Topolino 3636 + Cover Abbonati"), and the release's
    /// version number ("… [c2c CPPT Edition] 1.0").
    ///
    /// The version must have at least one dot: that's what distinguishes it from the issue
    /// number, which never has one and must not be touched.
    ///
    /// The loop is needed because decorations are nested — "… [c2c CPPT Edition] 1.1 (corrected
    /// double pages)" has three of them, one inside another.
    static func titleWithoutTrailingDecorations(_ title: String) -> String {
        let patterns = [
            #"\s*\([^()]*\)\s*$"#,
            #"\s*\[[^\[\]]*\]\s*$"#,
            #"\s*\{[^{}]*\}\s*$"#,
            #"\s+\+\s+.*$"#,
            #"\s+v?\d+(?:\.\d+)+\s*$"#,
            #"\s+\d{4}-\d{2}-\d{2}\s*$"#
        ]
        var result = title.trimmingCharacters(in: .whitespaces)
        var keepGoing = true
        while keepGoing {
            keepGoing = false
            for pattern in patterns {
                guard let range = result.range(of: pattern, options: .regularExpression) else { continue }
                result.removeSubrange(range)
                result = result.trimmingCharacters(in: .whitespaces)
                keepGoing = true
            }
        }
        return result
    }
}

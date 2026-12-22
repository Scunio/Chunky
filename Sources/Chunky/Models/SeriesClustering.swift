import Foundation

/// Library-wide series inference for comics whose own file name says nothing about the series
/// (no issue number to cut at): "Title - Xxxx" / "Title - Yyyy", "Team 5 and Xxxx" / "Team 5 and Yyyy".
///
/// A single title can't say where the series name ends, but two titles can: the words they
/// share at the start are the series. The pass is conservative — it only joins comics that
/// share whole words, never single letters, and never on a prefix made only of articles and
/// connectors ("The", "Il", "and").
enum SeriesClustering {
    /// Words that don't identify a series on their own, in the languages the app is translated into.
    private static let connectors: Set<String> = [
        "the", "a", "an", "of", "and", "or", "in", "on", "to",
        "il", "lo", "la", "le", "i", "gli", "un", "una", "di", "e", "ed", "del", "della",
        "el", "los", "las", "de", "y", "en",
        "der", "die", "das", "und", "ein", "eine",
        "les", "et", "du", "des", "d", "l",
        "het", "een", "van", "en",
        "os", "as", "do", "da", "um", "uma",
        "&", "-", "–", "—", ":", ",", "."
    ]

    /// Longest prefix considered. A series shared by everything up to the 12th word is a duplicate, not a series.
    private static let maximumDepth = 12

    struct Token {
        /// What it is compared as: case, accents and width folded.
        let key: String
        /// What it looks like in the title.
        let text: String
    }

    static func tokens(fromTitle title: String) -> [Token] {
        let cleaned = LibraryGrouping.titleWithoutTrailingDecorations(title.replacingOccurrences(of: "_", with: " "))
        return cleaned.split(whereSeparator: \.isWhitespace).map { word in
            let text = String(word)
            return Token(key: LibraryGrouping.seriesKey(text), text: text)
        }
    }

    /// Drops what dangles at the end of a prefix ("Team 5 and" → "Team 5", "Title -" → "Title").
    /// `nil` when nothing identifying is left.
    private static func trimmed(_ prefix: ArraySlice<Token>) -> ArraySlice<Token>? {
        var result = prefix
        while let last = result.last, connectors.contains(last.key) { result = result.dropLast() }
        guard result.contains(where: { token in
            !connectors.contains(token.key) && token.key.contains(where: \.isLetter)
        }) else { return nil }
        guard result.map(\.text).joined(separator: " ").count >= 3 else { return nil }
        return result
    }

    private static func joinedKey(_ tokens: ArraySlice<Token>) -> String {
        tokens.map(\.key).joined(separator: "\u{1}")
    }

    /// The series for each of `titles`, by index; titles that don't belong to any are missing.
    ///
    /// - Parameter existingSeries: series names already in the library. A title that starts with
    ///   one of them (whole words) joins it, so a comic that arrives later still lands in the
    ///   series its older siblings were given.
    static func series(forTitles titles: [String], existingSeries: [String]) -> [Int: String] {
        let all = titles.map(tokens(fromTitle:))
        var result: [Int: String] = [:]

        // 1. Existing series, longest match first.
        let known: [(key: String, name: String, count: Int)] = Set(existingSeries).compactMap { name in
            let parts = tokens(fromTitle: name)
            guard let slice = trimmed(parts[...]), slice.count == parts.count else { return nil }
            return (joinedKey(slice), name, slice.count)
        }.sorted { $0.count > $1.count }
        var unassigned: [Int] = []
        for (index, words) in all.enumerated() {
            var found: String?
            for entry in known where entry.count <= words.count {
                if joinedKey(words[0..<entry.count]) == entry.key { found = entry.name; break }
            }
            if let found { result[index] = found } else { unassigned.append(index) }
        }

        // 2. Words shared by two or more of the rest.
        var counts: [String: Int] = [:]
        for index in unassigned {
            let words = all[index]
            for depth in 1...max(1, min(words.count, maximumDepth)) where depth <= words.count {
                counts[joinedKey(words[0..<depth]), default: 0] += 1
            }
        }
        var spellings: [String: String] = [:]
        for index in unassigned {
            let words = all[index]
            let deepest = min(words.count, maximumDepth)
            guard deepest >= 1 else { continue }
            for depth in stride(from: deepest, through: 1, by: -1) {
                guard counts[joinedKey(words[0..<depth])] ?? 0 >= 2 else { continue }
                guard let prefix = trimmed(words[0..<depth]) else { continue }
                let key = joinedKey(prefix)
                let name = spellings[key] ?? prefix.map(\.text).joined(separator: " ")
                spellings[key] = name
                result[index] = name
                break
            }
        }
        return result
    }
}

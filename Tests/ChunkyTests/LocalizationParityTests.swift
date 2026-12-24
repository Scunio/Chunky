import XCTest

/// The six translations must have the same keys (the Italian text) and ask for the same arguments:
/// a missing key shows Italian, a wrong `%` specifier prints garbage or crashes.
final class LocalizationParityTests: XCTestCase {
    private static let languages = ["en", "de", "es", "fr", "nl", "pt"]

    /// The argument types a format string asks for, in argument order (`%2$@` is the second one).
    /// The space flag is left out on purpose: "50% di" is a percentage, not `% d`.
    private func specifiers(_ text: String) -> [String] {
        let pattern = #"%(?:%|(?:(\d+)\$)?[-+0#]*(?:\d+|\*)?(?:\.(?:\d+|\*))?((?:hh|h|ll|l|q|z|t|j|L)?[@dDiuUxXoOfFeEgGcCsSpaA]))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return ["invalid pattern"] }
        let string = text as NSString
        var found: [(position: Int, type: String)] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: string.length)) {
            guard match.range(at: 2).location != NSNotFound else { continue }  // "%%"
            let explicit = match.range(at: 1).location == NSNotFound ? nil : Int(string.substring(with: match.range(at: 1)))
            found.append((explicit ?? found.count + 1, string.substring(with: match.range(at: 2))))
        }
        return found.sorted { $0.position < $1.position }.map(\.type)
    }

    private func problems(in tables: [String: [String: String]]) -> [String] {
        let allKeys = tables.values.reduce(into: Set<String>()) { $0.formUnion($1.keys) }
        var problems: [String] = []
        for (language, table) in tables {
            for key in allKeys {
                guard let value = table[key] else {
                    problems.append("\(language): missing \"\(key)\"")
                    continue
                }
                if specifiers(value) != specifiers(key) {
                    problems.append("\(language): specifiers of \"\(key)\" are \(specifiers(value)), not \(specifiers(key))")
                }
            }
        }
        return problems.sorted()
    }

    private func loadTables() throws -> [String: [String: String]] {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Chunky/Resources")
        var tables: [String: [String: String]] = [:]
        for language in Self.languages {
            let url = resources.appendingPathComponent("\(language).lproj/Localizable.strings")
            let table = try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String], "unreadable: \(url.path)")
            XCTAssertFalse(table.isEmpty, language)
            tables[language] = table
        }
        return tables
    }

    func testAllLanguagesHaveTheSameKeysAndSpecifiers() throws {
        let found = problems(in: try loadTables())
        XCTAssertTrue(found.isEmpty, found.joined(separator: "\n"))
    }

    func testARemovedKeyIsReported() throws {
        var tables = try loadTables()
        let key = try XCTUnwrap(tables["de"]?.keys.sorted().first)
        tables["de"]?[key] = nil
        XCTAssertEqual(problems(in: tables), ["de: missing \"\(key)\""])
    }

    func testSpecifierComparison() {
        XCTAssertEqual(specifiers("%d di %lld: %@, %.1f, 100%%, il 50% di"), ["d", "lld", "@", "f"])
        XCTAssertEqual(specifiers("%2$lld in %1$@"), ["@", "lld"])
        XCTAssertFalse(problems(in: ["en": ["%d pagine": "%@ pages"]]).isEmpty)
        XCTAssertFalse(problems(in: ["en": ["%d pagine": "pages"]]).isEmpty)
    }
}

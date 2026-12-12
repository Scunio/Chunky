import Foundation
import CoreData
import Testing

@Suite("Raggruppamento della libreria")
struct LibraryGroupingTests {
    /// Real titles from a Topolino library: some clean, others with the decorations that
    /// scanned releases append after the issue number.
    private static let titles = [
        "Topolino 3651",
        "Topolino 3636 + Cover Abbonati",
        "Topolino 3652 (Panini 2025-11-19) [c2c CPPT Edition] 1.0",
        "Topolino 3657 (Panini 2025-12-24) [c2c CPPT Edition] 1.0"
    ]

    private func makeLibrary(in context: NSManagedObjectContext) {
        for title in Self.titles {
            let comic = ComicEntity.create(title: title, relativePath: "\(title).cbz", format: .cbz, in: context)
            comic.seriesName = LibraryViewModel.deriveSeriesName(fromFallbackTitle: title)
        }
    }

    @Test("I titoli decorati finiscono nella stessa sezione di quelli puliti")
    func groupsDecoratedTitlesWithTheRest() throws {
        let context = try TestStore.makeContext()
        makeLibrary(in: context)

        let sections = LibraryGrouping.sections(for: try context.fetch(ComicEntity.fetchRequest()))
        #expect(sections.count == 1)
        #expect(sections.first?.title == "Topolino")
        #expect(sections.first?.comics.count == Self.titles.count)
    }

    @Test("File chiamati \"Titolo 1\", \"Titolo 2\" finiscono nella stessa serie")
    func plainNumberedNamesGroupTogether() throws {
        let context = try TestStore.makeContext()
        for n in 1...3 {
            let title = "Titolo \(n)"
            let comic = ComicEntity.create(title: title, relativePath: "\(title).cbz", format: .cbz, in: context)
            comic.seriesName = LibraryViewModel.deriveSeriesName(fromFallbackTitle: title)
        }
        let sections = LibraryGrouping.sections(for: try context.fetch(ComicEntity.fetchRequest()))
        #expect(sections.map(\.title) == ["Titolo"])
        #expect(sections.first?.comics.count == 3)
    }

    @Test("Nomi di serie che differiscono solo per maiuscole/spazi restano nella stessa sezione")
    func seriesNamesDifferingByCaseShareOneSection() throws {
        let context = try TestStore.makeContext()
        let names = ["Roy Rogers And Trigger", "Roy Rogers and Trigger", "Roy Rogers And  Trigger"]
        for (i, name) in names.enumerated() {
            let comic = ComicEntity.create(title: "RR \(i)", relativePath: "rr\(i).cbz", format: .cbz, in: context)
            comic.seriesName = name
        }
        let all = try context.fetch(ComicEntity.fetchRequest())
        let sections = LibraryGrouping.sections(for: all)
        #expect(sections.count == 1)
        #expect(sections.first?.comics.count == 3)
        let selected = LibrarySources.filter(all, selection: .group(sections[0].title), includeRemoteInAll: true)
        #expect(selected.count == 3)
    }

    @Test("L'header mostra l'intervallo anche con i titoli decorati")
    func headerShowsIssueRange() throws {
        let context = try TestStore.makeContext()
        makeLibrary(in: context)

        let comics = try context.fetch(ComicEntity.fetchRequest())
        #expect(LibraryGrouping.headerText(title: "Topolino", comics: comics) == "TOPOLINO 3636-3657")
    }

    @Test("Il numero dell'albo si legge anche sotto le decorazioni", arguments: [
        ("Topolino 3652 (Panini 2025-11-19) [c2c CPPT Edition] 1.0", 3652),
        ("Topolino 3636 + Cover Abbonati", 3636),
        ("Topolino 3651", 3651),
        ("Topolino 3654 (Panini) 2025-12-03 [c2c CPPT Edition]", 3654)
    ])
    func readsIssueNumber(title: String, expected: Int) {
        #expect(LibraryGrouping.issueNumber(fromTitle: title) == expected)
    }
}

@Suite("Recupero della serie sui fumetti già in libreria")
struct SeriesBackfillTests {
    @Test("Assegna la serie a chi non ce l'ha")
    func fillsMissingSeries() throws {
        let context = try TestStore.makeContext()
        ComicEntity.create(
            title: "Topolino 3652 (Panini 2025-11-19) [c2c CPPT Edition] 1.0",
            relativePath: "topolino-3652.cbz",
            format: .cbz,
            in: context
        )
        try context.save()

        #expect(LibraryViewModel().backfillSeriesNames(in: context) == 1)
        #expect(try context.fetch(ComicEntity.fetchRequest()).first?.seriesName == "Topolino")
    }

    /// A manually chosen group always wins: recalculating it would mean undoing what
    /// the user just fixed.
    @Test("Non tocca una serie già impostata")
    func keepsExistingSeries() throws {
        let context = try TestStore.makeContext()
        ComicEntity.create(
            title: "Topolino 3652 (Panini 2025-11-19) [c2c CPPT Edition] 1.0",
            seriesName: "Le mie preferite",
            relativePath: "topolino-3652.cbz",
            format: .cbz,
            in: context
        )
        try context.save()

        #expect(LibraryViewModel().backfillSeriesNames(in: context) == 0)
        #expect(try context.fetch(ComicEntity.fetchRequest()).first?.seriesName == "Le mie preferite")
    }

    @Test("Lascia stare i titoli da cui non si deduce niente")
    func leavesUnderivableTitlesAlone() throws {
        let context = try TestStore.makeContext()
        ComicEntity.create(title: "Watchmen", relativePath: "watchmen.cbz", format: .cbz, in: context)
        try context.save()

        #expect(LibraryViewModel().backfillSeriesNames(in: context) == 0)
        #expect(try context.fetch(ComicEntity.fetchRequest()).first?.seriesName == nil)
    }

    @Test("Un gruppo è «tutto letto» solo se ha fumetti e li ha finiti tutti")
    func fullyReadGroups() throws {
        let context = try TestStore.makeContext()
        func comic(_ name: String, page: Int32) -> ComicEntity {
            let comic = ComicEntity.create(title: name, relativePath: "\(name).cbz", format: .cbz, in: context)
            comic.pageCount = 10
            comic.lastReadPage = page
            return comic
        }
        #expect(!LibraryGrouping.isFullyRead([]))
        #expect(LibraryGrouping.isFullyRead([comic("A", page: 9), comic("B", page: 9)]))
        #expect(!LibraryGrouping.isFullyRead([comic("C", page: 9), comic("D", page: 4)]))
        #expect(!LibraryGrouping.isFullyRead([comic("E", page: 0)]))
        let section = LibraryGrouping.Section(title: "X", comics: [comic("F", page: 9)])
        #expect(section.isFullyRead)
    }
}

/// File names like "Saga 1 - Chapter One (2012)" and "Title Part 2" (reported by a tester:
/// each comic ended up in a series of its own).
@Suite("Serie da numero, trattino e titolo dell'albo")
struct SeriesDerivationPatternTests {
    @Test("Numero seguito da trattino e titolo dell'albo", arguments: [
        ("Saga 1 - Chapter One (2012)", "Saga"),
        ("Saga 2 - Chapter Two (2013)", "Saga"),
        ("Saga 03 – The Will", "Saga"),
        ("Batman #12 - Hush Part 1", "Batman"),
        ("Star Wars 4: A New Hope", "Star Wars"),
        ("Title Abc Part 1", "Title Abc"),
        ("Title Abc part 2", "Title Abc"),
        ("Asterix Tome 3", "Asterix"),
        ("Akira Vol. 2", "Akira"),
        ("Awesome Isekai Stories v01 (2022)", "Awesome Isekai Stories"),
        ("Awesome Isekai Stories v02 (2023)", "Awesome Isekai Stories"),
        ("Awesome Isekai Stories v10", "Awesome Isekai Stories"),
        ("Akira, Vol 3", "Akira"),
        ("Topolino 3651", "Topolino"),
        ("Roy_Rogers_And_Trigger_096", "Roy Rogers And Trigger")
    ])
    func derivesSeries(title: String, series: String) {
        #expect(LibraryViewModel.deriveSeriesName(fromFallbackTitle: title) == series)
    }

    @Test("Un numero dentro il nome non fa una serie", arguments: [
        "Fantastici 4 contro Doom",
        "Watchmen",
        "Spider-Man - Blue"
    ])
    func leavesNamesWithoutIssueNumberAlone(title: String) {
        #expect(LibraryViewModel.deriveSeriesName(fromFallbackTitle: title) == nil)
    }

    @Test("Le serie dedotte dalla versione precedente vengono ricalcolate una volta")
    func rederivesLegacyAutomaticSeriesOnce() throws {
        let defaults = try #require(UserDefaults(suiteName: "series-rederive-\(UUID().uuidString)"))
        let context = try TestStore.makeContext()
        // What 1.0.17 filed them under: one section per comic.
        for (title, legacy) in [("Title Abc Part 1", "Title Abc Part"), ("Saga 1 - Chapter Part 2", "Saga 1 - Chapter Part")] {
            #expect(LibraryViewModel.legacyDerivedSeriesName(fromFallbackTitle: title) == legacy)
            ComicEntity.create(title: title, seriesName: legacy, relativePath: "\(title).cbz", format: .cbz, in: context)
        }
        // Picked by hand: never touched.
        ComicEntity.create(title: "Title Abc Part 3", seriesName: "Le mie preferite", relativePath: "c.cbz", format: .cbz, in: context)
        try context.save()

        #expect(LibraryViewModel().backfillSeriesNames(in: context, defaults: defaults) == 2)
        let byTitle = Dictionary(uniqueKeysWithValues: try context.fetch(ComicEntity.fetchRequest()).map { ($0.title ?? "", $0.seriesName) })
        #expect(byTitle["Title Abc Part 1"] == "Title Abc")
        #expect(byTitle["Saga 1 - Chapter Part 2"] == "Saga")
        #expect(byTitle["Title Abc Part 3"] == "Le mie preferite")

        // Done once: a series set later to the old-style name is the user's choice.
        let comic = try #require(try context.fetch(ComicEntity.fetchRequest()).first { $0.title == "Title Abc Part 1" })
        comic.seriesName = "Title Abc Part"
        try context.save()
        #expect(LibraryViewModel().backfillSeriesNames(in: context, defaults: defaults) == 0)
    }
}

import Foundation
import CoreData
import Testing

@Suite("Serie dai nomi dei file")
struct SeriesClusteringTests {
    @Test("Schemi di nome con marcatore del capitolo o del volume", arguments: [
        ("Title c01 xyz abc", "Title"),
        ("Title c02 hfggge (2020) xxx yyy", "Title"),
        ("Title 01. Xxxx", "Title"),
        ("Title 02. Yyyy", "Title"),
        ("Title 00A - xxxx", "Title"),
        ("Title 00B - bbbb", "Title"),
        ("Title season 2 v1 abcdf", "Title season 2"),
        ("Title season 2 v2 jdjdkf", "Title season 2"),
        ("Title Chapter 12 The End", "Title")
    ])
    func derivesSeriesFromMarkers(title: String, series: String) {
        #expect(LibraryViewModel.deriveSeriesName(fromFallbackTitle: title) == series)
    }

    @Test("Senza numero da cui tagliare, le parole iniziali in comune fanno la serie")
    func sharedLeadingWordsMakeTheSeries() {
        let titles = ["Title - abcdf", "Title - xyzwd", "Team 5 and xyhdg", "Team 5 and getetnd", "Watchmen"]
        let series = SeriesClustering.series(forTitles: titles, existingSeries: [])
        #expect(series[0] == "Title")
        #expect(series[1] == "Title")
        #expect(series[2] == "Team 5")
        #expect(series[3] == "Team 5")
        #expect(series[4] == nil)
    }

    @Test("Un articolo in comune non fa una serie")
    func articlesAloneDoNotMakeASeries() {
        let series = SeriesClustering.series(forTitles: ["The Watchmen", "The Sandman"], existingSeries: [])
        #expect(series.isEmpty)
    }

    @Test("Un fumetto che arriva dopo entra nella serie già esistente")
    func newComicJoinsExistingSeries() {
        let series = SeriesClustering.series(forTitles: ["Team 5 and brand new"], existingSeries: ["Team 5", "Other"])
        #expect(series[0] == "Team 5")
    }

    @Test("Il riempimento raggruppa tutti e sei gli schemi e non tocca le serie scelte")
    func backfillGroupsCustomerPatterns() throws {
        let context = try TestStore.makeContext()
        let defaults = try #require(UserDefaults(suiteName: "series-cluster-\(UUID().uuidString)"))
        let titles = [
            "Alpha c01 xyz abc", "Alpha c02 hfggge (2020) xxx yyy",
            "Bravo 01. Xxxx", "Bravo 02. Yyyy",
            "Charlie 00A - xxxx", "Charlie 00B - bbbb",
            "Delta - abcdf", "Delta - xyzwd",
            "Echo 5 and xyhdg", "Echo 5 and getetnd",
            "Foxtrot season 2 v1 abcdf", "Foxtrot season 2 v2 jdjdkf"
        ]
        for title in titles {
            ComicEntity.create(title: title, relativePath: "\(title).cbz", format: .cbz, in: context)
        }
        ComicEntity.create(title: "Delta - picked by hand", seriesName: "Le mie preferite", relativePath: "p.cbz", format: .cbz, in: context)
        try context.save()

        #expect(LibraryViewModel().backfillSeriesNames(in: context, defaults: defaults) == titles.count)
        let sections = LibraryGrouping.sections(for: try context.fetch(ComicEntity.fetchRequest()))
        #expect(sections.map(\.title) == ["Alpha", "Bravo", "Charlie", "Delta", "Echo 5", "Foxtrot season 2", "Le mie preferite"])
        #expect(sections.first { $0.title == "Delta" }?.comics.count == 2)
    }
}

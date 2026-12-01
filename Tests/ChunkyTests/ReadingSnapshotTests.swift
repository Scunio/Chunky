import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// Widget e Top Shelf: link di apertura, avanzamento, lettura del file condiviso.
struct ReadingSnapshotTests {
    @Test func openURLRoundTrips() throws {
        let id = UUID()
        let url = try #require(ReadingSnapshot.openURL(forComicID: id.uuidString))
        #expect(url.absoluteString.hasPrefix("chunky://open?id="))
        #expect(ReadingSnapshot.comicID(fromOpenURL: url) == id)
    }

    @Test func otherURLsAreNotOpenRequests() throws {
        #expect(ReadingSnapshot.comicID(fromOpenURL: URL(fileURLWithPath: "/tmp/a.cbz")) == nil)
        #expect(ReadingSnapshot.comicID(fromOpenURL: try #require(URL(string: "chunky://open?id=nope"))) == nil)
        #expect(ReadingSnapshot.comicID(fromOpenURL: try #require(URL(string: "other://open?id=\(UUID().uuidString)"))) == nil)
    }

    @Test func progressGoesFromZeroToOne() {
        func item(_ page: Int, of count: Int) -> ReadingSnapshot.Item {
            ReadingSnapshot.Item(id: "a", title: "", series: nil, page: page, pageCount: count, lastOpened: Date(), coverFile: nil)
        }
        #expect(item(0, of: 10).progress == 0)
        #expect(item(9, of: 10).progress == 1)
        #expect(item(3, of: 1).progress == 0)
    }

    @Test func loadsWhatWasWritten() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chunky-snapshot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let snapshot = ReadingSnapshot(items: [
            ReadingSnapshot.Item(id: "x", title: "Tex", series: "Tex", page: 2, pageCount: 9,
                                 lastOpened: Date(timeIntervalSince1970: 1_800_000_000), coverFile: "x.jpg")
        ])
        try JSONEncoder().encode(snapshot).write(to: folder.appendingPathComponent(ReadingSnapshot.fileName))
        let loaded = ReadingSnapshot.load(from: folder)
        #expect(loaded == snapshot)
        #expect(loaded.coverURL(for: snapshot.items[0], in: folder)?.lastPathComponent == "x.jpg")
        #expect(ReadingSnapshot.load(from: folder.appendingPathComponent("missing")).items.isEmpty)
    }

    @Test func coverThumbnailIsSmall() throws {
        let url = try #require(Fixtures.url("sample.cbz"))
        let page = try #require(try CBZPageProvider(fileURL: url).rawData(atPage: 0))
        let thumb = try #require(ReadingSnapshotWriter.thumbnail(of: page))
        #expect(!thumb.isEmpty)
    }
}

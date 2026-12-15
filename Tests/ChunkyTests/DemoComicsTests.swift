import Foundation
import Testing
@testable import Chunky

/// The empty Apple TV library offers sample comics (App Review has no NAS to connect): they have
/// to be real, readable archives, or the button would lead to a broken reader.
@Suite("Fumetti di esempio")
struct DemoComicsTests {
    @Test("Genera due CBZ leggibili con tutte le pagine")
    func generatesReadableComics() throws {
        let demo = try #require(DemoComics.makeFiles())
        defer { try? FileManager.default.removeItem(at: demo.directory) }

        #expect(demo.files.map { $0.deletingPathExtension().lastPathComponent } == DemoComics.titles)
        for file in demo.files {
            let provider = try CBZPageProvider(fileURL: file)
            #expect(provider.pageCount == DemoComics.pagesPerComic)
            _ = try provider.image(atPage: 0)
            _ = try provider.image(atPage: DemoComics.pagesPerComic - 1)
        }
    }
}

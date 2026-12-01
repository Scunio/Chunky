import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// CB7: `sample.cb7` contiene le stesse pagine rosso/verde/blu di `sample.cbz`, in una
/// sottocartella e salvate fuori ordine, più `ComicInfo.xml`.
@Suite("CB7")
struct SevenZipPageProviderTests {
    private func temporaryCache() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("chunky-cb7-\(UUID().uuidString)")
    }

    @Test func pagesComeOutInOrder() throws {
        let url = try #require(Fixtures.url("sample.cb7"))
        let cache = temporaryCache()
        defer { try? FileManager.default.removeItem(at: cache) }
        let provider = try SevenZipPageProvider(fileURL: url, cacheRoot: cache)
        #expect(provider.pageCount == 3)
        #expect(provider.comicInfoXML != nil)
        let expected: [PixelProbe.RGB] = [.red, .green, .blue]
        for (index, color) in expected.enumerated() {
            let cgImage = try #require(try provider.image(atPage: index).cgImageRepresentation)
            let sampled = try #require(PixelProbe.sample(cgImage, atRelativeX: 0.5, y: 0.5))
            #expect(sampled.isCloseTo(color), "pagina \(index): atteso \(color), ottenuto \(sampled)")
        }
    }

    @Test func reopeningUsesTheUnpackedCopy() throws {
        let url = try #require(Fixtures.url("sample.cb7"))
        let cache = temporaryCache()
        defer { try? FileManager.default.removeItem(at: cache) }
        _ = try SevenZipPageProvider(fileURL: url, cacheRoot: cache)
        let folder = cache.appendingPathComponent(SevenZipPageProvider.fingerprint(of: url))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(".complete").path))
        let again = try SevenZipPageProvider(fileURL: url, cacheRoot: cache)
        #expect(again.pageCount == 3)
    }

    @Test func concurrentOpensShareOneCopy() async throws {
        let url = try #require(Fixtures.url("sample.cb7"))
        let cache = temporaryCache()
        defer { try? FileManager.default.removeItem(at: cache) }
        let counts = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<6 {
                group.addTask { (try? SevenZipPageProvider(fileURL: url, cacheRoot: cache))?.pageCount ?? -1 }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        #expect(counts.allSatisfy { $0 == 3 })
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: cache.path).filter { $0.hasPrefix(".staging") }
        #expect(leftovers.isEmpty)
    }

    @Test func entriesCannotEscapeTheCacheFolder() {
        let folder = URL(fileURLWithPath: "/tmp/cb7")
        #expect(SevenZipPageProvider.safeURL(for: "../evil.png", in: folder) == nil)
        #expect(SevenZipPageProvider.safeURL(for: "a/../../evil.png", in: folder) == nil)
        #expect(SevenZipPageProvider.safeURL(for: "a\\b.png", in: folder)?.path == "/tmp/cb7/a/b.png")
    }

    @Test func notA7zArchiveIsRejected() throws {
        let url = try #require(Fixtures.url("corrupt.cbz"))
        let cache = temporaryCache()
        defer { try? FileManager.default.removeItem(at: cache) }
        #expect(throws: ComicReadError.self) { try SevenZipPageProvider(fileURL: url, cacheRoot: cache) }
    }

    @Test func extensionMapsToTheFormat() {
        #expect(ComicFormat(fileExtension: "CB7") == .cb7)
    }
}

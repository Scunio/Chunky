@testable import Chunky
import Foundation
import Testing

/// Temporary copies of the comics read from a linked folder.
struct FolderReadingCacheTests {
    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chunky-reading-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeComic(_ name: String, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.copyItem(at: try #require(Fixtures.url("sample.cbz")), to: url)
        return url
    }

    @Test("La copia si riusa finché l'originale non cambia")
    func copyIsReusedUntilOriginalChanges() throws {
        let folder = try makeDirectory()
        let root = try makeDirectory()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: root)
        }
        let comic = try makeComic("Uno.cbz", in: folder)
        #expect(FolderReadingCache.cachedCopy(of: comic, root: root) == nil)
        let copy = try #require(FolderReadingCache.store(comic, root: root))
        #expect(try Data(contentsOf: copy) == Data(contentsOf: comic))
        #expect(FolderReadingCache.cachedCopy(of: comic, root: root) == copy)

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: comic.path)
        #expect(FolderReadingCache.cachedCopy(of: comic, root: root) == nil)
    }

    @Test("Restano solo gli ultimi fumetti letti")
    func onlyRecentComicsAreKept() throws {
        let folder = try makeDirectory()
        let root = try makeDirectory()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: root)
        }
        var copies: [URL] = []
        for index in 1...5 {
            let comic = try makeComic("\(index).cbz", in: folder)
            copies.append(try #require(FolderReadingCache.store(comic, root: root)))
        }
        let remaining = copies.filter { FileManager.default.fileExists(atPath: $0.path) }
        #expect(remaining.count == FolderReadingCache.keptComics)
        #expect(remaining.contains(copies[4]))
        #expect(!remaining.contains(copies[0]))
    }

    @Test("Il lettore passa alla copia e continua anche senza l'originale")
    func readerMovesToTheCopy() async throws {
        let folder = try makeDirectory()
        let root = try makeDirectory()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: root)
        }
        let comic = try makeComic("Uno.cbz", in: folder)
        let provider = try ComicPageProviderFactory.makeFolderReadingProvider(for: comic, format: .cbz, cacheRoot: root)
        #expect(provider is SwitchablePageProvider)
        let original = try #require(try provider.rawData(atPage: 0))

        // Up to 30 s: the copy runs at utility priority and a loaded CI runner can starve it for a while.
        for _ in 0..<600 where FolderReadingCache.cachedCopy(of: comic, root: root) == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let copy = try #require(FolderReadingCache.cachedCopy(of: comic, root: root))
        #expect(try provider.rawData(atPage: 0) == original)
        let reopened = try ComicPageProviderFactory.makeFolderReadingProvider(for: comic, format: .cbz, cacheRoot: root)
        #expect(!(reopened is SwitchablePageProvider))
        #expect(FileManager.default.fileExists(atPath: copy.path))
    }

    @Test("Una copia interrotta non lascia niente e non viene letta")
    func cancelledCopyLeavesNothing() throws {
        let folder = try makeDirectory()
        let root = try makeDirectory()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: root)
        }
        let comic = try makeComic("Uno.cbz", in: folder)
        #expect(FolderReadingCache.store(comic, root: root, isCancelled: { true }) == nil)
        #expect(FolderReadingCache.cachedCopy(of: comic, root: root) == nil)
        #expect(FolderReadingCache.store(comic, root: root) != nil)
    }
}

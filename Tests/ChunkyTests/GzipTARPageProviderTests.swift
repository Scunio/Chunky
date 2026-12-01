import Foundation
import SWCompression
import Testing

/// `.tar.gz` / `.tgz` / gzipped `.cbt`: decompressed once into the cache, then read as a TAR.
@Suite("TAR compressi con gzip")
struct GzipTARPageProviderTests {
    private func samplePages() throws -> [Data] {
        guard let url = Fixtures.url("sample.cbz") else { throw Fixtures.FixtureError.missing("sample.cbz") }
        let cbz = try CBZPageProvider(fileURL: url)
        return try (0..<cbz.pageCount).map { try #require(try cbz.rawData(atPage: $0)) }
    }

    private func tarHeader(name: String, size: Int) -> Data {
        var header = Data(count: 512)
        func put(_ string: String, at offset: Int, length: Int) {
            let bytes = Array(string.utf8.prefix(length))
            header.replaceSubrange(offset..<offset + bytes.count, with: bytes)
        }
        put(name, at: 0, length: 100)
        put("0000644", at: 100, length: 8)
        put(String(format: "%011o", size), at: 124, length: 12)
        put(String(format: "%011o", 0), at: 136, length: 12)
        header[156] = UInt8(ascii: "0")
        put("ustar", at: 257, length: 6)
        put("00", at: 263, length: 2)
        put("        ", at: 148, length: 8)
        let sum = header.reduce(0) { $0 + Int($1) }
        put(String(format: "%06o", sum) + "\0 ", at: 148, length: 8)
        return header
    }

    private func tar(_ pages: [Data]) -> Data {
        var out = Data()
        for (index, page) in pages.enumerated() {
            out.append(tarHeader(name: String(format: "%02d.png", index + 1), size: page.count))
            out.append(page)
            out.append(Data(count: (512 - page.count % 512) % 512))
        }
        out.append(Data(count: 1024))
        return out
    }

    private func makeFile(_ name: String, contents: Data) throws -> (URL, URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chunky-gz-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try contents.write(to: url)
        return (folder, url)
    }

    private func expectColors(_ provider: ComicPageProvider) throws {
        let expected: [PixelProbe.RGB] = [.red, .green, .blue]
        #expect(provider.pageCount == 3)
        for (index, color) in expected.enumerated() {
            let cgImage = try #require(try provider.image(atPage: index).cgImageRepresentation)
            let sampled = try #require(PixelProbe.sample(cgImage, atRelativeX: 0.5, y: 0.5))
            #expect(sampled.isCloseTo(color), "pagina \(index): atteso \(color), ottenuto \(sampled)")
        }
    }

    @Test("tar.gz, tgz e cbt compresso: pagine in ordine", arguments: ["Topolino 1.tar.gz", "Topolino 1.tgz", "Topolino 1.cbt"])
    func opensGzippedTAR(name: String) throws {
        let gz = try GzipArchive.archive(data: tar(try samplePages()))
        let (folder, url) = try makeFile(name, contents: gz)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(GzipTARPageProvider.isGzip(url))
        let format = try #require(ComicFormat(fileExtension: url.pathExtension))
        #expect(format == .cbt)
        try expectColors(try ComicPageProviderFactory.makeProvider(for: url, format: format))
    }

    @Test("La seconda apertura riusa il TAR in cache")
    func reusesCache() throws {
        let gz = try GzipArchive.archive(data: tar(try samplePages()))
        let (folder, url) = try makeFile("A.tar.gz", contents: gz)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = folder.appendingPathComponent("cache", isDirectory: true)
        let first = try GzipTARPageProvider.decompressedTAR(for: url, cacheRoot: cache)
        let date = try first.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let second = try GzipTARPageProvider.decompressedTAR(for: url, cacheRoot: cache)
        #expect(first == second)
        #expect(try second.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == date)
    }

    @Test("Gzip che non contiene un TAR, o file non gzip: archivio danneggiato")
    func refusesBadFiles() throws {
        let notTAR = try GzipArchive.archive(data: Data(repeating: 7, count: 4000))
        let (folder, url) = try makeFile("x.tar.gz", contents: notTAR)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: ComicReadError.self) { _ = try ComicPageProviderFactory.makeProvider(for: url, format: .cbt) }

        let garbage = folder.appendingPathComponent("y.gz")
        try Data([0x1f, 0x8b, 1, 2, 3, 4]).write(to: garbage)
        #expect(throws: ComicReadError.self) { _ = try ComicPageProviderFactory.makeProvider(for: garbage, format: .cbt) }
    }

    @Test("Otto aperture contemporanee vedono tutte 3 pagine")
    func concurrentOpens() async throws {
        let gz = try GzipArchive.archive(data: tar(try samplePages()))
        let (folder, url) = try makeFile("C.tgz", contents: gz)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = folder.appendingPathComponent("cache", isDirectory: true)
        let counts = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    guard let tarURL = try? GzipTARPageProvider.decompressedTAR(for: url, cacheRoot: cache),
                          let provider = try? TARPageProvider(fileURL: tarURL) else { return -1 }
                    return provider.pageCount
                }
            }
            return await group.reduce(into: [Int]()) { $0.append($1) }
        }
        #expect(counts == Array(repeating: 3, count: 8))
    }

    @Test("Titolo senza .tar, estensioni riconosciute ovunque")
    func titlesAndExtensions() {
        #expect(ComicFormat.baseTitle("A.tar.gz") == "A")
        #expect(ComicFormat.baseTitle("A.cbz") == "A")
        #expect(ComicFormat.baseTitle("Note.gz") == "Note")
        #expect(ComicFormat.isGenericArchive("gz") && ComicFormat.isGenericArchive("tgz"))
        #expect(remoteComicExtensions.contains("tar") && remoteComicExtensions.contains("gz"))
    }
}

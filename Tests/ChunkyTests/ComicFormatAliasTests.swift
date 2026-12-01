import Foundation
import Testing
import ZIPFoundation

/// Plain archive extensions open as the matching comic format.
struct ComicFormatAliasTests {
    @Test func plainArchiveExtensionsAreComics() {
        #expect(ComicFormat(fileExtension: "zip") == .cbz)
        #expect(ComicFormat(fileExtension: "ZIP") == .cbz)
        #expect(ComicFormat(fileExtension: "rar") == .cbr)
        #expect(ComicFormat(fileExtension: "7z") == .cb7)
        #expect(ComicFormat(fileExtension: "tar") == .cbt)
        #expect(ComicFormat(fileExtension: "gz") == .cbt)
        #expect(ComicFormat(fileExtension: "doc") == nil)
    }

    @Test func onlyGenericExtensionsAreChecked() {
        #expect(ComicFormat.isGenericArchive("zip"))
        #expect(ComicFormat.isGenericArchive("7Z"))
        #expect(!ComicFormat.isGenericArchive("cbz"))
        #expect(!ComicFormat.isGenericArchive("pdf"))
    }

    /// A zip of documents has no pages: the import check refuses it.
    @Test func zipWithoutImagesHasNoPages() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chunky-zip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = folder.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: text)
        let zip = folder.appendingPathComponent("backup.zip")
        let archive = try Archive(url: zip, accessMode: .create)
        try archive.addEntry(with: "notes.txt", relativeTo: folder)
        let provider = try? ComicPageProviderFactory.makeProvider(for: zip, format: .cbz)
        #expect((provider?.pageCount ?? 0) == 0)
    }

    @Test func zipWithImagesOpensAsComic() throws {
        let url = try #require(Fixtures.url("sample.cbz"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chunky-zip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = folder.appendingPathComponent("sample.zip")
        try FileManager.default.copyItem(at: url, to: zip)
        let format = try #require(ComicFormat(fileExtension: zip.pathExtension))
        let provider = try ComicPageProviderFactory.makeProvider(for: zip, format: format)
        #expect(provider.pageCount > 0)
    }
}

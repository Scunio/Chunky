import CoreData
import Foundation
import Testing

/// Linked folders: source links, the bookmark kept on this device, listing and reading in place.
@MainActor
struct FolderSourceTests {
    private func makeFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chunky-folder-\(UUID().uuidString)", isDirectory: true)
        let series = root.appendingPathComponent("Topolino", isDirectory: true)
        try FileManager.default.createDirectory(at: series, withIntermediateDirectories: true)
        let sample = try #require(Fixtures.url("sample.cbz"))
        try FileManager.default.copyItem(at: sample, to: series.appendingPathComponent("Topolino 10.cbz"))
        try FileManager.default.copyItem(at: sample, to: series.appendingPathComponent("Topolino 2.cbz"))
        try Data("x".utf8).write(to: root.appendingPathComponent("note.txt"))
        return root
    }

    @Test func sourceURLRoundTrips() throws {
        let id = UUID()
        let url = FolderSource.sourceURL(accountID: id, path: "Topolino/Topolino 1.cbz")
        #expect(url.scheme == FolderSource.scheme)
        #expect(FolderSource.isFolderSource(url.absoluteString))
        #expect(FolderSource.relativePath(of: url) == "Topolino/Topolino 1.cbz")
        let host = try #require(url.host)
        #expect(UUID(uuidString: host) == id)
        #expect(!FolderSource.isFolderSource("smb://nas/share/a.cbz"))
    }

    @Test func listsFoldersThenComicsAndReadsInPlace() async throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let context = try TestStore.makeContext()
        let account = RemoteAccountEntity.create(kind: .folder, name: "Chiavetta", serverURLString: "", username: nil, password: nil, in: context)
        let id = try #require(account.id)
        account.serverURLString = FolderSource.rootSourceURL(accountID: id).absoluteString
        try FolderSource.saveBookmark(for: root, accountID: id)
        defer { FolderSource.removeBookmark(accountID: id) }

        let client = FolderSource()
        let rootURL = try #require(account.serverURL)
        let top = try await client.listEntries(at: rootURL, account: account)
        #expect(top.map(\.title) == ["Topolino"], "solo la cartella, niente note.txt: \(top.map(\.title))")
        let comics = try await client.listEntries(at: top[0].url, account: account)
        #expect(comics.map(\.title) == ["Topolino 2.cbz", "Topolino 10.cbz"])

        // The source resolves to the very file in the folder: nothing copied.
        let file = try #require(FolderSource.fileURL(forSource: comics[0].url.absoluteString))
        #expect(file.resolvingSymlinksInPath().path == root.appendingPathComponent("Topolino/Topolino 2.cbz").resolvingSymlinksInPath().path)
        let provider = try ComicPageProviderFactory.makeProvider(for: file, format: .cbz)
        #expect(provider.pageCount > 0)
    }

    @Test func missingFolderIsUnavailableNotAnError() throws {
        let root = try makeFolder()
        let id = UUID()
        try FolderSource.saveBookmark(for: root, accountID: id)
        defer { FolderSource.removeBookmark(accountID: id) }
        let source = FolderSource.sourceURL(accountID: id, path: "Topolino/Topolino 2.cbz").absoluteString
        #expect(FolderSource.fileURL(forSource: source) != nil)
        // The drive is unplugged: the comic just isn't reachable.
        try FileManager.default.removeItem(at: root)
        #expect(FolderSource.fileURL(forSource: source) == nil)
    }

    @Test func noBookmarkOnThisDevice() {
        let id = UUID()
        #expect(!FolderSource.hasBookmark(accountID: id))
        #expect(FolderSource.rootURL(accountID: id) == nil)
        #expect(FolderSource.fileURL(forSource: FolderSource.sourceURL(accountID: id, path: "a.cbz").absoluteString) == nil)
    }
}

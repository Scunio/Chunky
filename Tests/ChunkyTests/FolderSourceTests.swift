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
        let context = try TestStore.makeMainQueueContext()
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

/// A linked folder's comics are only links: they go with the account, and with the files.
@MainActor
@Suite("Cartelle collegate: niente link morti", .serialized)
struct FolderSourceCleanupTests {
    private func makeFolder(_ names: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("chunky-folder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let sample = try #require(Fixtures.url("sample.cbz"))
        for name in names { try FileManager.default.copyItem(at: sample, to: root.appendingPathComponent(name)) }
        return root
    }

    private func makeAccount(in context: NSManagedObjectContext) throws -> RemoteAccountEntity {
        let account = RemoteAccountEntity.create(
            kind: .folder, name: "Drive", serverURLString: "", username: nil, password: nil,
            preCacheDetailsEnabled: false, preCacheCoversEnabled: false, in: context
        )
        let id = try #require(account.id)
        account.serverURLString = FolderSource.rootSourceURL(accountID: id).absoluteString
        try context.save()
        return account
    }

    @discardableResult
    private func makeComic(_ name: String, account: RemoteAccountEntity, placeholder: Bool, in context: NSManagedObjectContext) throws -> ComicEntity {
        let id = try #require(account.id)
        let comic = ComicEntity.create(
            title: name, relativePath: name, format: .cbz, isRemotePlaceholder: placeholder,
            sourceAccountID: id, sourceRelativePath: FolderSource.sourceURL(accountID: id, path: name).absoluteString,
            in: context
        )
        try context.save()
        return comic
    }

    private func titles(in context: NSManagedObjectContext) throws -> [String] {
        try context.fetch(ComicEntity.fetchRequest()).compactMap(\.title).sorted()
    }

    @Test("Eliminare l'account toglie anche i fumetti già aperti")
    func deletingAccountRemovesOpenedComicsToo() throws {
        let context = try TestStore.makeMainQueueContext()
        let account = try makeAccount(in: context)
        try makeComic("Aperto.cbz", account: account, placeholder: false, in: context)
        try makeComic("MaiAperto.cbz", account: account, placeholder: true, in: context)
        ComicEntity.create(title: "Locale", relativePath: "Locale.cbz", format: .cbz, in: context)
        try context.save()

        #expect(ComicEntity.deleteOrphanPlaceholders(ofAccountID: account.stableID, in: context) == 2)
        try context.save()
        #expect(try titles(in: context) == ["Locale"])
    }

    @Test("Ricostruisci toglie i fumetti di una cartella il cui account non c'è più")
    func rebuildRemovesFolderComicsOfMissingAccount() throws {
        let context = try TestStore.makeMainQueueContext()
        let account = try makeAccount(in: context)
        try makeComic("Orfano.cbz", account: account, placeholder: false, in: context)
        context.delete(account)
        try context.save()

        #expect(ComicEntity.deletePlaceholdersWithMissingAccount(in: context) == 1)
        try context.save()
        #expect(try titles(in: context).isEmpty)
    }

    @Test("Cambiare cartella toglie i fumetti della vecchia")
    func scanAfterFolderChangeRemovesVanishedComics() async throws {
        let oldRoot = try makeFolder(["Vecchio.cbz", "Comune.cbz"])
        let newRoot = try makeFolder(["Comune.cbz", "Nuovo.cbz"])
        defer {
            try? FileManager.default.removeItem(at: oldRoot)
            try? FileManager.default.removeItem(at: newRoot)
        }
        let context = try TestStore.makeMainQueueContext()
        let account = try makeAccount(in: context)
        let id = try #require(account.id)
        defer { FolderSource.removeBookmark(accountID: id) }

        try FolderSource.saveBookmark(for: oldRoot, accountID: id)
        await RemoteAccountScanner.scan(account: account, context: context)
        #expect(try titles(in: context) == ["Comune", "Vecchio"])

        try FolderSource.saveBookmark(for: newRoot, accountID: id)
        await RemoteAccountScanner.scan(account: account, context: context)
        #expect(try titles(in: context) == ["Comune", "Nuovo"])
    }

    @Test("Una cartella non raggiungibile non perde niente")
    func unreachableFolderKeepsItsComics() async throws {
        let root = try makeFolder(["Uno.cbz"])
        let context = try TestStore.makeMainQueueContext()
        let account = try makeAccount(in: context)
        let id = try #require(account.id)
        defer { FolderSource.removeBookmark(accountID: id) }

        try FolderSource.saveBookmark(for: root, accountID: id)
        await RemoteAccountScanner.scan(account: account, context: context)
        #expect(try titles(in: context) == ["Uno"])

        // Unplugged.
        try FileManager.default.removeItem(at: root)
        await RemoteAccountScanner.scan(account: account, context: context)
        #expect(try titles(in: context) == ["Uno"])
    }

    @Test("La scansione elenca tutto e poi legge copertine e pagine, riprendendo quelle rimaste indietro")
    func scanAnalyzesAfterListingAndResumes() async throws {
        let root = try makeFolder(["Uno.cbz", "Due.cbz"])
        let nested = root.appendingPathComponent("Altra", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: root.appendingPathComponent("Uno.cbz"), to: nested.appendingPathComponent("Uno.cbz"))
        defer { try? FileManager.default.removeItem(at: root) }
        let context = try TestStore.makeMainQueueContext()
        let account = try makeAccount(in: context)
        let id = try #require(account.id)
        defer { FolderSource.removeBookmark(accountID: id) }
        try FolderSource.saveBookmark(for: root, accountID: id)

        // Listed with pre-cache off: the same state a scan interrupted before analyzing leaves.
        await RemoteAccountScanner.scan(account: account, context: context)
        var comics = try context.fetch(ComicEntity.fetchRequest())
        #expect(comics.count == 3)
        #expect(comics.allSatisfy { $0.isRemotePlaceholder })
        #expect(Set(comics.compactMap(\.relativePath)).count == 3)

        account.preCacheCoversEnabled = true
        await RemoteAccountScanner.scan(account: account, context: context)
        comics = try context.fetch(ComicEntity.fetchRequest())
        #expect(comics.count == 3)
        #expect(comics.allSatisfy { !$0.isRemotePlaceholder && $0.pageCount > 0 && $0.coverImageDataInline != nil })
        #expect(!context.hasChanges)
    }
}

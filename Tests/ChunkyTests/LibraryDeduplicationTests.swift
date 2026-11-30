import Foundation
import CoreData
import Testing

@Suite("Deduplica libreria")
struct LibraryDeduplicationTests {
    /// Duplicate records are born with the same `relativePath` (there's only one file on disk):
    /// that, not the title, is the criterion by which they must be recognized.
    @discardableResult
    private func makeComic(
        in context: NSManagedObjectContext,
        path: String,
        title: String = "Topolino 3620",
        id: UUID = UUID(),
        dateAdded: Date = Date(timeIntervalSince1970: 1_000),
        lastReadPage: Int32 = 0,
        cover: Data? = nil,
        favorite: Bool = false,
        dateLastOpened: Date? = nil
    ) -> ComicEntity {
        let comic = ComicEntity.create(title: title, relativePath: path, format: .cbz, in: context)
        comic.id = id
        comic.dateAdded = dateAdded
        comic.lastReadPage = lastReadPage
        comic.pageCount = 100
        comic.coverImageDataInline = cover
        comic.isFavorite = favorite
        comic.dateLastOpened = dateLastOpened
        return comic
    }

    private func comics(in context: NSManagedObjectContext) throws -> [ComicEntity] {
        try context.fetch(ComicEntity.fetchRequest())
    }

    /// Fixed UUIDs, not random ones: the survivor is also chosen based on `id`, so the tests
    /// need to be able to say which of the two records they expect.
    private func uuid(_ string: String) throws -> UUID {
        try #require(UUID(uuidString: string))
    }

    private func validCover() throws -> Data {
        let archive = try #require(Fixtures.url("sample.cbz"))
        return try #require(LibraryViewModel.analyzeComic(at: archive, format: .cbz)?.coverData)
    }

    @Test("I dati binari non immagine non sono considerati una copertina valida")
    func rejectsNonImageCoverData() throws {
        #expect(!CoverThumbnailCache.canDecode(Data([0x01, 0x02, 0x03])))
        #expect(CoverThumbnailCache.canDecode(try validCover()))
    }

    @Test("La copertina CloudKit legacy viene copiata nella cache locale")
    func recoversCoverFromLegacyCloudKitAttribute() throws {
        let context = try TestStore.makeContext()
        let expectedCover = try validCover()
        let comic = makeComic(in: context, path: "Topolino 3620.cbz")
        comic.setValue(expectedCover, forKey: "coverImageData")
        try context.save()

        #expect(comic.coverImageDataInline == nil)
        #expect(comic.safeCoverImageData == expectedCover)
        #expect(comic.coverImageDataInline == expectedCover)

        try context.save()
        context.reset()
        let reloaded = try #require(try comics(in: context).first)
        #expect(reloaded.coverImageDataInline == expectedCover)
    }

    @Test("Il backfill persiste la copertina CloudKit legacy senza riaprire l'archivio")
    func backfillPersistsLegacyCloudKitCover() throws {
        let context = try TestStore.makeContext()
        let expectedCover = try validCover()
        let comic = makeComic(in: context, path: "archivio-non-presente.cbz")
        comic.setValue(expectedCover, forKey: "coverImageData")
        try context.save()

        LibraryViewModel().performBackfillPlaceholderMetadata(in: context)

        #expect(comic.coverImageDataInline == expectedCover)
        try context.save()
        context.reset()
        let reloaded = try #require(try comics(in: context).first)
        #expect(reloaded.coverImageDataInline == expectedCover)
    }

    @Test("Il backfill rigenera dal file una cache esistente ma illeggibile")
    func backfillRegeneratesInvalidInlineCover() throws {
        let context = try TestStore.makeContext()
        let relativePath = "cover-repair-\(UUID().uuidString).cbz"
        let archiveURL = LibraryStorage.fileURL(forRelativePath: relativePath)
        try FileManager.default.createDirectory(
            at: archiveURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        try Fixtures.data("sample.cbz").write(to: archiveURL)

        let comic = makeComic(in: context, path: relativePath, cover: Data([0x01, 0x02, 0x03]))
        try context.save()

        LibraryViewModel().performBackfillPlaceholderMetadata(in: context)

        #expect(CoverThumbnailCache.canDecode(comic.coverImageDataInline ?? Data()))
        #expect(comic.pageCount > 0)
    }

    @Test("Due record per lo stesso file diventano uno")
    func collapsesDuplicates() throws {
        let context = try TestStore.makeContext()
        makeComic(in: context, path: "Topolino 3620.cbz")
        makeComic(in: context, path: "Topolino 3620.cbz")
        try context.save()

        let collapsed = LibraryViewModel().deduplicateComics(in: context)

        #expect(collapsed == 1)
        #expect(try comics(in: context).count == 1)
    }

    @Test("File diversi non vengono toccati")
    func keepsDistinctFiles() throws {
        let context = try TestStore.makeContext()
        makeComic(in: context, path: "Topolino 3620.cbz")
        makeComic(in: context, path: "Topolino 3621.cbz")
        try context.save()

        #expect(LibraryViewModel().deduplicateComics(in: context) == 0)
        #expect(try comics(in: context).count == 2)
    }

    /// Without the merge, deduplicating would eat up the progress made on the other device:
    /// the survivor is not necessarily the one that was read the furthest.
    @Test("Il superstite eredita il progresso più avanzato e la copertina")
    func mergesProgressIntoSurvivor() throws {
        let context = try TestStore.makeContext()
        let opened = Date(timeIntervalSince1970: 90_000)
        makeComic(
            in: context,
            path: "Topolino 3620.cbz",
            id: try uuid("00000000-0000-0000-0000-000000000001"),
            lastReadPage: 3,
            cover: nil
        )
        makeComic(
            in: context,
            path: "Topolino 3620.cbz",
            id: try uuid("FFFFFFFF-0000-0000-0000-000000000002"),
            lastReadPage: 42,
            cover: Data([0x01]),
            favorite: true,
            dateLastOpened: opened
        )
        try context.save()

        LibraryViewModel().deduplicateComics(in: context)

        let survivor = try #require(try comics(in: context).first)
        #expect(survivor.lastReadPage == 42)
        #expect(survivor.safeCoverImageData == Data([0x01]))
        #expect(survivor.isFavorite)
        #expect(survivor.dateLastOpened == opened)
    }

    /// iPad and Mac each deduplicate on their own over the same synced records: if
    /// they picked different survivors, each would delete the one the other kept, and the
    /// comic would disappear from both.
    @Test("Il superstite è lo stesso a prescindere dall'ordine di inserimento")
    func picksDeterministicSurvivor() throws {
        let older = try uuid("00000000-0000-0000-0000-0000000000AA")
        let newer = try uuid("FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")

        func survivorID(insertingNewerFirst: Bool) throws -> UUID? {
            let context = try TestStore.makeContext()
            let ids = insertingNewerFirst ? [newer, older] : [older, newer]
            for id in ids {
                makeComic(in: context, path: "Topolino 3620.cbz", id: id)
            }
            try context.save()
            LibraryViewModel().deduplicateComics(in: context)
            return try comics(in: context).first?.id
        }

        #expect(try survivorID(insertingNewerFirst: false) == older)
        #expect(try survivorID(insertingNewerFirst: true) == older)
    }

    /// Il dedup fonde con last-writer-wins: vince la lettura più fresca anche se è su una pagina
    /// precedente (tornare indietro non deve resuscitare la pagina vecchia). È il tuo caso 115 vs 10.
    @Test("Il dedup tiene il progresso più fresco anche se è più indietro")
    func keepsFreshestProgressEvenWhenBehind() throws {
        let context = try TestStore.makeContext()
        makeComic(in: context, path: "Topolino 3620.cbz", lastReadPage: 115, dateLastOpened: Date().addingTimeInterval(-7200))
        makeComic(in: context, path: "Topolino 3620.cbz", lastReadPage: 10, dateLastOpened: Date())
        try context.save()

        #expect(LibraryViewModel().deduplicateComics(in: context) == 1)
        #expect(try comics(in: context).count == 1)
        #expect(try comics(in: context).first?.lastReadPage == 10)
    }

    @Test("Il dedup fonde i gruppi con attività vecchia (vince il più fresco)")
    func mergesStaleGroups() throws {
        let context = try TestStore.makeContext()
        makeComic(in: context, path: "Topolino 3620.cbz", lastReadPage: 10, dateLastOpened: Date().addingTimeInterval(-3600))
        makeComic(in: context, path: "Topolino 3620.cbz", lastReadPage: 50, dateLastOpened: Date().addingTimeInterval(-7200))
        try context.save()

        #expect(LibraryViewModel().deduplicateComics(in: context) == 1)
        #expect(try comics(in: context).count == 1)
        #expect(try comics(in: context).first?.lastReadPage == 10)
    }

    /// This is the guard that makes `registerComic` idempotent: a file already in the library
    /// shouldn't be registered a second time.
    @Test("Un path già registrato viene riconosciuto")
    func detectsAlreadyRegisteredPath() throws {
        let context = try TestStore.makeContext()
        makeComic(in: context, path: "Topolino 3620.cbz")
        try context.save()

        let viewModel = LibraryViewModel()
        #expect(viewModel.isRegistered(relativePath: "Topolino 3620.cbz", in: context))
        #expect(!viewModel.isRegistered(relativePath: "Topolino 3621.cbz", in: context))
    }

    /// Deleting a duplicate must not take the file with it: it's the same file as its twin's,
    /// which would be left pointing at nothing and would then get removed by the next scan.
    @Test("Il file resta finché un altro record lo referenzia")
    func keepsFileWhileAnotherRecordReferencesIt() throws {
        let context = try TestStore.makeContext()
        let first = makeComic(in: context, path: "Topolino 3620.cbz")
        makeComic(in: context, path: "Topolino 3620.cbz")
        try context.save()

        let viewModel = LibraryViewModel()
        context.delete(first)
        try context.save()
        #expect(!viewModel.shouldRemoveFile(forRelativePath: "Topolino 3620.cbz", in: context))

        context.delete(try #require(try comics(in: context).first))
        try context.save()
        #expect(viewModel.shouldRemoveFile(forRelativePath: "Topolino 3620.cbz", in: context))
    }

    // MARK: - Protected comics

    @Test("Il superstite eredita la protezione del record scartato")
    func winnerInheritsProtection() throws {
        let context = try TestStore.makeContext()
        let viewModel = LibraryViewModel()
        viewModel.protection = ProtectedComics(defaults: LibraryLocationFixtures.freshDefaults())
        // Protected before its twin arrived (e.g. from another device): only the loser carries it.
        let loser = makeComic(in: context, path: "Protetto 1.cbz", id: try uuid("00000000-0000-0000-0000-0000000000B2"), dateAdded: Date(timeIntervalSince1970: 2_000))
        try context.save()
        viewModel.protection.setProtected([loser], true)
        let winner = makeComic(in: context, path: "Protetto 1.cbz", id: try uuid("00000000-0000-0000-0000-0000000000A1"), dateAdded: Date(timeIntervalSince1970: 1_000))
        try context.save()
        #expect(!viewModel.protection.isProtected(winner))

        viewModel.deduplicateComics(in: context)

        let survivor = try #require(try comics(in: context).first)
        #expect(try comics(in: context).count == 1)
        #expect(survivor.objectID == winner.objectID)
        #expect(viewModel.protection.isProtected(survivor))
    }

    @Test("Un superstite senza id ne riceve uno ed eredita la protezione")
    func winnerWithoutIDGetsOneAndInherits() throws {
        let context = try TestStore.makeContext()
        let viewModel = LibraryViewModel()
        viewModel.protection = ProtectedComics(defaults: LibraryLocationFixtures.freshDefaults())
        let loser = makeComic(in: context, path: "Protetto 2.cbz", dateAdded: Date(timeIntervalSince1970: 2_000))
        try context.save()
        viewModel.protection.setProtected([loser], true)
        let winner = makeComic(in: context, path: "Protetto 2.cbz", dateAdded: Date(timeIntervalSince1970: 1_000))
        winner.id = nil
        try context.save()

        viewModel.deduplicateComics(in: context)

        let survivor = try #require(try comics(in: context).first)
        #expect(try comics(in: context).count == 1)
        #expect(survivor.id != nil)
        #expect(viewModel.protection.isProtected(survivor))
    }
}

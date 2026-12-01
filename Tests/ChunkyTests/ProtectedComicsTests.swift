import Combine
import CoreData
import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// Per-device protected comics (`ProtectedComics`): the set, its persistence, the session lock and
/// how it follows the library (twins, deduplication done elsewhere, deletions, orphans).
///
/// On the main actor with a main-queue context: `isUnlocked` is main-thread state, and changing it
/// from a background test thread would land asynchronously, after the expectations.
@Suite("Fumetti protetti")
@MainActor
struct ProtectedComicsTests {
    private func freshDefaults() -> UserDefaults {
        let suite = "ProtectedComicsTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return .standard }
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @discardableResult
    private func makeComic(
        _ title: String,
        path: String? = nil,
        storedOnDevice: Bool = false,
        in context: NSManagedObjectContext
    ) throws -> ComicEntity {
        let comic = ComicEntity.create(
            title: title,
            relativePath: path ?? "\(title).cbz",
            format: .cbz,
            storedOnDevice: storedOnDevice,
            in: context
        )
        try context.save()
        return comic
    }

    private func rows(of comics: [ComicEntity]) -> [ProtectedComics.Row] {
        comics.map {
            ProtectedComics.Row(
                objectID: $0.objectID, id: $0.id, relativePath: $0.relativePath,
                storedOnDevice: $0.isStoredOnDevice, isRemote: $0.sourceAccountID != nil
            )
        }
    }

    private func validCover() throws -> Data {
        let archive = try #require(Fixtures.url("sample.cbz"))
        return try #require(LibraryViewModel.analyzeComic(at: archive, format: .cbz)?.coverData)
    }

    // MARK: - The set

    @Test("La protezione resta dopo il riavvio")
    func persistsAcrossInstances() throws {
        let context = try TestStore.makeMainQueueContext()
        let defaults = freshDefaults()
        let comic = try makeComic("ProtettoPersistente", in: context)

        let original = ProtectedComics(defaults: defaults)
        original.setProtected([comic], true)
        original.flushPersistence()

        let reloaded = ProtectedComics(defaults: defaults)
        #expect(reloaded.isProtected(comic))
        #expect(reloaded.protectedCount == 1)
    }

    /// The 1.0.12 freeze: `reconcile` wrote UserDefaults while holding its lock, the write's
    /// notification waited for SwiftUI's render lock, and the main thread, rendering, waited in
    /// `isProtected` for the first lock. Here the observer of the write waits, like SwiftUI did,
    /// for another thread to read `isProtected`: with the write under the lock it never returns.
    @Test("Scrivere le preferenze non tiene bloccato isProtected")
    nonisolated func persistingDoesNotHoldTheLock() throws {
        let suite = "ProtectedComicsTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let protection = ProtectedComics(defaults: defaults)
        let context = try TestStore.makeContext()
        let id = UUID()
        let objectID = context.performAndWait {
            let comic = ComicEntity.create(title: "Bloccato", relativePath: "Bloccato.cbz", format: .cbz, in: context)
            comic.id = id
            try? context.save()
            return comic.objectID
        }
        let row = ProtectedComics.Row(
            objectID: objectID, id: id, relativePath: "Bloccato.cbz",
            storedOnDevice: false, isRemote: false
        )
        let observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: nil
        ) { _ in
            let read = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                _ = protection.isProtected(id: id)
                read.signal()
            }
            read.wait()
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            protection.reconcile(rows: [row])
            protection.flushPersistence()
            finished.signal()
        }
        #expect(finished.wait(timeout: .now() + 5) == .success)
    }

    @Test("Proteggere un fumetto senza id gliene assegna uno")
    func protectAssignsMissingID() throws {
        let context = try TestStore.makeMainQueueContext()
        let protection = ProtectedComics(defaults: freshDefaults())
        let comic = try makeComic("ProtettoSenzaID", in: context)
        comic.id = nil
        try context.save()

        protection.setProtected([comic], true)

        #expect(comic.id != nil)
        #expect(protection.isProtected(comic))
    }

    @Test("Proteggere un fumetto protegge anche i suoi duplicati, non l'omonimo del dispositivo")
    func protectCoversSameFileTwins() throws {
        let context = try TestStore.makeMainQueueContext()
        let protection = ProtectedComics(defaults: freshDefaults())
        let comic = try makeComic("ProtettoGemello", in: context)
        let twin = try makeComic("ProtettoGemello", in: context)
        let namesake = try makeComic("ProtettoGemello", storedOnDevice: true, in: context)

        protection.setProtected([comic], true)

        #expect(protection.isProtected(comic))
        #expect(protection.isProtected(twin))
        #expect(!protection.isProtected(namesake))
        #expect(protection.protectedCount == 2)
    }

    @Test("Togliere la protezione la toglie anche ai duplicati")
    func unprotectRemoves() throws {
        let context = try TestStore.makeMainQueueContext()
        let protection = ProtectedComics(defaults: freshDefaults())
        let comic = try makeComic("ProtettoDaTogliere", in: context)
        let twin = try makeComic("ProtettoDaTogliere", in: context)
        protection.setProtected([comic], true)

        protection.setProtected([twin], false)

        #expect(!protection.isProtected(comic))
        #expect(!protection.isProtected(twin))
        #expect(protection.protectedCount == 0)
    }

    @Test("Si parte bloccati e ogni blocco viene notificato, anche se già bloccati")
    func startsLockedAndRelocks() {
        let protection = ProtectedComics(defaults: freshDefaults())
        #expect(!protection.isUnlocked)
        var values: [Bool] = []
        let subscription = protection.$isUnlocked.sink { values.append($0) }
        defer { subscription.cancel() }

        protection.markUnlocked()
        protection.lock()
        protection.lock()

        #expect(values == [false, true, false, false])
    }

    // MARK: - Reconcile

    @Test("Un id sparito resta protetto durante l'attesa e cade dopo")
    func reconcileKeepsMissingIDDuringGrace() throws {
        let context = try TestStore.makeMainQueueContext()
        let protection = ProtectedComics(defaults: freshDefaults())
        let comic = try makeComic("ProtettoSparito", in: context)
        let other = try makeComic("AltroFumetto", in: context)
        protection.setProtected([comic], true)
        let id = try #require(comic.id)
        let start = Date()
        let library = rows(of: [other])

        protection.reconcile(rows: library, now: start)
        #expect(protection.isProtected(id: id))
        protection.reconcile(rows: library, now: start.addingTimeInterval(24 * 60 * 60))
        #expect(protection.isProtected(id: id))
        protection.reconcile(rows: library, now: start.addingTimeInterval(8 * 24 * 60 * 60))
        #expect(!protection.isProtected(id: id))
    }

    @Test("Senza righe (fetch fallito) non si tocca niente")
    func reconcileSkipsEmptyRows() throws {
        let context = try TestStore.makeMainQueueContext()
        let protection = ProtectedComics(defaults: freshDefaults())
        let comic = try makeComic("ProtettoSenzaRighe", in: context)
        protection.setProtected([comic], true)
        let start = Date()

        protection.reconcile(rows: [], now: start)
        protection.reconcile(rows: [], now: start.addingTimeInterval(30 * 24 * 60 * 60))

        #expect(protection.isProtected(comic))
    }

    @Test("Un id ricomparso riparte da zero con l'attesa")
    func reconcileReappearedIDResetsGrace() throws {
        let context = try TestStore.makeMainQueueContext()
        let protection = ProtectedComics(defaults: freshDefaults())
        let comic = try makeComic("ProtettoRicomparso", in: context)
        let other = try makeComic("AltroFumettoRicomparso", in: context)
        protection.setProtected([comic], true)
        let id = try #require(comic.id)
        let start = Date()
        let day: TimeInterval = 24 * 60 * 60

        protection.reconcile(rows: rows(of: [other]), now: start)
        protection.reconcile(rows: rows(of: [comic, other]), now: start.addingTimeInterval(6 * day))
        protection.reconcile(rows: rows(of: [other]), now: start.addingTimeInterval(8 * day))
        #expect(protection.isProtected(id: id))
        protection.reconcile(rows: rows(of: [other]), now: start.addingTimeInterval(16 * day))
        #expect(!protection.isProtected(id: id))
    }

    @Test("La protezione passa al duplicato che un altro dispositivo ha tenuto")
    func reconcileTransfersProtectionByHint() throws {
        let context = try TestStore.makeMainQueueContext()
        let protection = ProtectedComics(defaults: freshDefaults())
        let viewModel = LibraryViewModel()
        viewModel.protection = protection
        let protected = try makeComic("ProtettoCollassato", in: context)
        protection.setProtected([protected], true)
        let oldID = try #require(protected.id)
        // Arrived from another device after the protection: one row with an id, one older without.
        let survivor = try makeComic("ProtettoCollassato", in: context)
        let legacy = try makeComic("ProtettoCollassato", in: context)
        legacy.id = nil
        // The other device collapsed the group and kept the others: the deletion arrives here.
        context.delete(protected)
        try context.save()

        viewModel.reconcileProtectedComics(in: context)

        #expect(!protection.isProtected(id: oldID))
        #expect(protection.isProtected(survivor))
        #expect(legacy.id != nil)
        #expect(protection.isProtected(legacy))
    }

    @Test("Dopo uno spostamento il suggerimento segue il nuovo percorso")
    func reconcileRefreshesHintAfterRecreate() throws {
        let context = try TestStore.makeMainQueueContext()
        let defaults = freshDefaults()
        let protection = ProtectedComics(defaults: defaults)
        let comic = try makeComic("ProtettoSpostato", in: context)
        protection.setProtected([comic], true)
        let id = try #require(comic.id)

        let moved = ComicEntity.recreate(comic, storedOnDevice: true, relativePath: "ProtettoSpostato 1.cbz", in: context)
        try context.save()
        protection.reconcile(rows: rows(of: [moved]))
        protection.flushPersistence()

        let hints = defaults.dictionary(forKey: ProtectedComics.hintsKey) as? [String: String]
        #expect(hints?[id.uuidString] == "d|ProtettoSpostato 1.cbz")
        #expect(protection.isProtected(moved))
    }

    @Test("Il filtro Protetti mostra solo i fumetti protetti, da ogni sorgente")
    func protectedFilterListsOnlyProtected() throws {
        let context = try TestStore.makeMainQueueContext()
        let protection = ProtectedComics(defaults: freshDefaults())
        let protected = try makeComic("ProtettoFiltro", in: context)
        let onDevice = try makeComic("ProtettoFiltroDispositivo", storedOnDevice: true, in: context)
        let plain = try makeComic("NonProtettoFiltro", in: context)
        protection.setProtected([protected, onDevice], true)

        let shown = LibrarySources.filter([protected, onDevice, plain], selection: .protected, includeRemoteInAll: false, protection: protection)

        #expect(Set(shown.map(\.objectID)) == [protected.objectID, onDevice.objectID])
    }

    // MARK: - Deletion

    @Test("Eliminare un fumetto protetto lo toglie dall'insieme")
    func deleteForgetsID() throws {
        let context = try TestStore.makeMainQueueContext()
        let protection = ProtectedComics(defaults: freshDefaults())
        let viewModel = LibraryViewModel()
        viewModel.protection = protection
        let comic = try makeComic("ProtettoEliminato", in: context)
        protection.setProtected([comic], true)
        let id = try #require(comic.id)

        viewModel.delete(comic, from: context)

        #expect(!protection.isProtected(id: id))
        #expect(protection.protectedCount == 0)
    }

    @Test("Eliminare una riga tiene la protezione se un'altra ha lo stesso id")
    func deleteKeepsIDStillUsedByAnotherRow() throws {
        let context = try TestStore.makeMainQueueContext()
        let protection = ProtectedComics(defaults: freshDefaults())
        let viewModel = LibraryViewModel()
        viewModel.protection = protection
        let comic = try makeComic("ProtettoDoppio", in: context)
        let twin = try makeComic("ProtettoDoppioMetà", in: context)
        twin.id = comic.id
        try context.save()
        protection.setProtected([comic], true)
        let id = try #require(comic.id)

        viewModel.delete(comic, from: context)

        #expect(protection.isProtected(id: id))
        #expect(protection.isProtected(twin))
    }

    // MARK: - Covers

    @Test("Da bloccato la copertina di un fumetto protetto non viene nemmeno letta")
    func lockedProtectedCoverIsNeverRead() throws {
        let context = try TestStore.makeMainQueueContext()
        let protection = ProtectedComics(defaults: freshDefaults())
        let comic = try makeComic("ProtettoCopertina", in: context)
        // Only in the legacy attribute: reading it through `safeCoverImageData` would copy it
        // into `coverImageDataInline`, so a still-empty inline cover proves it was never read.
        comic.setValue(try validCover(), forKey: "coverImageData")
        try context.save()
        protection.setProtected([comic], true)

        #expect(CoverThumbnailCache.image(for: comic, protection: protection) == nil)
        #expect(comic.coverImageDataInline == nil)
    }

    @Test("Da sbloccato la copertina di un fumetto protetto torna normale")
    func unlockedProtectedCoverDecodes() throws {
        let context = try TestStore.makeMainQueueContext()
        let protection = ProtectedComics(defaults: freshDefaults())
        let comic = try makeComic("ProtettoCopertinaSbloccata", in: context)
        comic.coverImageDataInline = try validCover()
        try context.save()
        protection.setProtected([comic], true)

        protection.markUnlocked()

        #expect(!protection.hidesContent(of: comic))
        #expect(CoverThumbnailCache.image(for: comic, protection: protection) != nil)
    }
}

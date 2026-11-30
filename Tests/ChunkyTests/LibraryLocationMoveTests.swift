import CoreData
import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// Moving the whole library between iCloud Drive and this device (Settings → Posizione dei fumetti).
/// A plain folder stands in for the iCloud container and `moveItem` for `setUbiquitous`.
@Suite("Spostare la libreria tra iCloud Drive e il dispositivo", .serialized)
struct LibraryLocationMoveTests {
    @Test("Spostare su questo dispositivo porta file e progresso fuori da iCloud")
    func moveToDevice() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.makeRoots(sharedIsCloud: true, importsToDevice: true)
        let comic = try LibraryLocationFixtures.makeComic("LocationDaSpostare", in: context)
        comic.lastReadPage = 7
        comic.dateLastOpened = Date(timeIntervalSince1970: 1_700_000_000)
        comic.isFavorite = true
        let id = comic.id
        try context.save()
        try LibraryLocationFixtures.writeFile(named: "LocationDaSpostare.cbz", in: roots.shared)
        // A file with the same name already on the device: the moved one gets a free name.
        try LibraryLocationFixtures.writeFile(named: "LocationDaSpostare.cbz", in: roots.device)
        let journal = LibraryLocationFixtures.freshDefaults()

        let result = LibraryViewModel().performLocationMove(
            .toDevice, in: context, roots: roots, transfer: LibraryLocationFixtures.plainMove, download: LibraryLocationFixtures.noDownload, journal: journal
        )

        #expect(result.moved == 1)
        #expect(result.failed == 0)
        let moved = try #require(try LibraryLocationFixtures.comics(in: context).first)
        #expect(try LibraryLocationFixtures.comics(in: context).count == 1)
        #expect(moved.isStoredOnDevice)
        #expect(LibraryLocationFixtures.isInLocalStore(moved))
        #expect(moved.relativePath == "LocationDaSpostare 1.cbz")
        #expect(moved.lastReadPage == 7)
        #expect(moved.dateLastOpened == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(moved.isFavorite)
        #expect(moved.id == id)
        #expect(!FileManager.default.fileExists(atPath: roots.shared.appendingPathComponent("LocationDaSpostare.cbz").path))
        #expect(FileManager.default.fileExists(atPath: roots.device.appendingPathComponent("LocationDaSpostare 1.cbz").path))
        #expect(journal.dictionary(forKey: "libraryLocationMoveJournal") == nil)
    }

    @Test("Spostare su iCloud Drive riporta il fumetto nella libreria sincronizzata")
    func moveToICloud() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.makeRoots(sharedIsCloud: true, importsToDevice: false)
        let comic = try LibraryLocationFixtures.makeComic("LocationVersoICloud", storedOnDevice: true, in: context)
        comic.lastReadPage = 3
        try context.save()
        try LibraryLocationFixtures.writeFile(named: "LocationVersoICloud.cbz", in: roots.device)

        let result = LibraryViewModel().performLocationMove(
            .toICloud, in: context, roots: roots, transfer: LibraryLocationFixtures.plainMove, download: LibraryLocationFixtures.noDownload, journal: LibraryLocationFixtures.freshDefaults()
        )

        #expect(result.moved == 1)
        let moved = try #require(try LibraryLocationFixtures.comics(in: context).first)
        #expect(!moved.isStoredOnDevice)
        #expect(moved.storedOnDevice == nil)
        #expect(!LibraryLocationFixtures.isInLocalStore(moved))
        #expect(moved.lastReadPage == 3)
        #expect(FileManager.default.fileExists(atPath: roots.shared.appendingPathComponent("LocationVersoICloud.cbz").path))
    }

    @Test("I duplicati dello stesso file si spostano una volta sola e si fondono")
    func moveCollapsesDuplicates() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.makeRoots(sharedIsCloud: true, importsToDevice: true)
        let first = try LibraryLocationFixtures.makeComic("LocationDuplicato", addedDaysAgo: 5, in: context)
        let second = try LibraryLocationFixtures.makeComic("LocationDuplicato", addedDaysAgo: 2, in: context)
        second.lastReadPage = 9
        second.dateLastOpened = Date()
        first.lastReadPage = 1
        first.dateLastOpened = Date().addingTimeInterval(-3600)
        try context.save()
        try LibraryLocationFixtures.writeFile(named: "LocationDuplicato.cbz", in: roots.shared)

        let result = LibraryViewModel().performLocationMove(
            .toDevice, in: context, roots: roots, transfer: LibraryLocationFixtures.plainMove, download: LibraryLocationFixtures.noDownload, journal: LibraryLocationFixtures.freshDefaults()
        )

        #expect(result.moved == 1)
        let all = try LibraryLocationFixtures.comics(in: context)
        #expect(all.count == 1)
        #expect(all.first?.isStoredOnDevice == true)
        #expect(all.first?.lastReadPage == 9)
    }

    @Test("Senza iCloud Drive non si sposta niente")
    func moveNeedsICloud() throws {
        let context = try TestStore.makeContext()
        try LibraryLocationFixtures.makeComic("LocationFermo", in: context)
        let roots = LibraryLocationFixtures.noICloudRoots()

        let result = LibraryViewModel().performLocationMove(
            .toDevice, in: context, roots: roots, transfer: LibraryLocationFixtures.plainMove, download: LibraryLocationFixtures.noDownload, journal: LibraryLocationFixtures.freshDefaults()
        )

        #expect(result.moved == 0)
        #expect(LibraryViewModel().makeLocationMovePlan(.toDevice, in: context, roots: roots) == nil)
    }

    @Test("Il piano conta fumetti e byte da spostare")
    func movePlanCountsFiles() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.makeRoots(sharedIsCloud: true, importsToDevice: false)
        try LibraryLocationFixtures.makeComic("LocationPianoA", in: context)
        try LibraryLocationFixtures.makeComic("LocationPianoB", in: context)
        try LibraryLocationFixtures.makeComic("LocationPianoC", storedOnDevice: true, in: context)
        try LibraryLocationFixtures.writeFile(named: "LocationPianoA.cbz", in: roots.shared, bytes: 100)
        try LibraryLocationFixtures.writeFile(named: "LocationPianoB.cbz", in: roots.shared, bytes: 50)

        let plan = try #require(LibraryViewModel().makeLocationMovePlan(.toDevice, in: context, roots: roots))

        #expect(plan.comicCount == 2)
        #expect(plan.totalBytes == 150)
        #expect(plan.bytesToDownload == 0)
    }

    @Test("Annullato prima di cominciare non sposta niente")
    func cancelledMoveMovesNothing() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.makeRoots(sharedIsCloud: true, importsToDevice: true)
        try LibraryLocationFixtures.makeComic("LocationAnnullato", in: context)
        try LibraryLocationFixtures.writeFile(named: "LocationAnnullato.cbz", in: roots.shared)

        let result = LibraryViewModel().performLocationMove(
            .toDevice, in: context, roots: roots, transfer: LibraryLocationFixtures.plainMove, download: LibraryLocationFixtures.noDownload,
            journal: LibraryLocationFixtures.freshDefaults(), isCancelled: { true }
        )

        #expect(result.cancelled)
        #expect(result.moved == 0)
        #expect(try LibraryLocationFixtures.comics(in: context).first?.isStoredOnDevice == false)
    }

    @Test("Un errore su un file non ferma gli altri")
    func failedFileDoesNotStopTheMove() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.makeRoots(sharedIsCloud: true, importsToDevice: true)
        try LibraryLocationFixtures.makeComic("LocationErroreA", in: context)
        try LibraryLocationFixtures.makeComic("LocationErroreB", in: context)
        try LibraryLocationFixtures.writeFile(named: "LocationErroreA.cbz", in: roots.shared)
        try LibraryLocationFixtures.writeFile(named: "LocationErroreB.cbz", in: roots.shared)
        let journal = LibraryLocationFixtures.freshDefaults()
        let failingA: LibraryViewModel.LocationTransfer = { source, destination, _ in
            if source.lastPathComponent == "LocationErroreA.cbz" { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.moveItem(at: source, to: destination)
        }

        let result = LibraryViewModel().performLocationMove(
            .toDevice, in: context, roots: roots, transfer: failingA, download: LibraryLocationFixtures.noDownload, journal: journal
        )

        #expect(result.moved == 1)
        #expect(result.failed == 1)
        let byTitle = Dictionary(uniqueKeysWithValues: try LibraryLocationFixtures.comics(in: context).map { ($0.title ?? "", $0.isStoredOnDevice) })
        #expect(byTitle["LocationErroreA"] == false)
        #expect(byTitle["LocationErroreB"] == true)
        #expect(journal.dictionary(forKey: "libraryLocationMoveJournal") == nil)
    }

    @Test("Un trasferimento interrotto a metà si completa al lancio successivo")
    func interruptedMoveIsFinished() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.makeRoots(sharedIsCloud: true, importsToDevice: true)
        let comic = try LibraryLocationFixtures.makeComic("LocationInterrotto", in: context)
        comic.lastReadPage = 4
        try context.save()
        // The app died after moving the file and before recreating the row.
        try LibraryLocationFixtures.writeFile(named: "LocationInterrotto.cbz", in: roots.device)
        let journal = LibraryLocationFixtures.freshDefaults()
        journal.set([
            "comic": comic.objectID.uriRepresentation().absoluteString,
            "path": "LocationInterrotto.cbz",
            "toDevice": true
        ], forKey: "libraryLocationMoveJournal")

        LibraryViewModel().performFinishInterruptedLocationMove(in: context, roots: roots, journal: journal)

        let finished = try #require(try LibraryLocationFixtures.comics(in: context).first)
        #expect(try LibraryLocationFixtures.comics(in: context).count == 1)
        #expect(finished.isStoredOnDevice)
        #expect(finished.lastReadPage == 4)
        #expect(journal.dictionary(forKey: "libraryLocationMoveJournal") == nil)
    }

    @Test("Un trasferimento mai partito lascia il fumetto dov'era")
    func interruptedBeforeMovingLeavesComic() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.makeRoots(sharedIsCloud: true, importsToDevice: true)
        let comic = try LibraryLocationFixtures.makeComic("LocationMaiPartito", in: context)
        let journal = LibraryLocationFixtures.freshDefaults()
        journal.set([
            "comic": comic.objectID.uriRepresentation().absoluteString,
            "path": "LocationMaiPartito.cbz",
            "toDevice": true
        ], forKey: "libraryLocationMoveJournal")

        LibraryViewModel().performFinishInterruptedLocationMove(in: context, roots: roots, journal: journal)

        #expect(try LibraryLocationFixtures.comics(in: context).first?.isStoredOnDevice == false)
        #expect(journal.dictionary(forKey: "libraryLocationMoveJournal") == nil)
    }

    @Test("Spostando un fumetto il superstite eredita la protezione del duplicato")
    func moveTwinProtectionIsInherited() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.makeRoots(sharedIsCloud: true, importsToDevice: true)
        let viewModel = LibraryViewModel()
        viewModel.protection = ProtectedComics(defaults: LibraryLocationFixtures.freshDefaults())
        // Only the duplicate that is absorbed, not the one that moves, is protected.
        let twin = try LibraryLocationFixtures.makeComic("LocationGemelloProtetto", addedDaysAgo: 2, in: context)
        viewModel.protection.setProtected([twin], true)
        let mover = try LibraryLocationFixtures.makeComic("LocationGemelloProtetto", addedDaysAgo: 5, in: context)
        #expect(!viewModel.protection.isProtected(mover))
        try LibraryLocationFixtures.writeFile(named: "LocationGemelloProtetto.cbz", in: roots.shared)

        let result = viewModel.performLocationMove(
            .toDevice, in: context, roots: roots, transfer: LibraryLocationFixtures.plainMove, download: LibraryLocationFixtures.noDownload, journal: LibraryLocationFixtures.freshDefaults()
        )

        #expect(result.moved == 1)
        let all = try LibraryLocationFixtures.comics(in: context)
        #expect(all.count == 1)
        let moved = try #require(all.first)
        #expect(moved.isStoredOnDevice)
        #expect(viewModel.protection.isProtected(moved))
    }
}

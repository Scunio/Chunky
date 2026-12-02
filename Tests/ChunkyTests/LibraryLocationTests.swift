import CoreData
import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// "Libreria su questo dispositivo": comics kept in the device's own folder, never mirrored, and
/// the fix it brought for devices without iCloud Drive (tvOS, iCloud Drive off) — whose rebuild
/// used to delete the other devices' iCloud comics, deletion that CloudKit carried back to them.
@Suite("Libreria su iCloud Drive o sul dispositivo", .serialized)
struct LibraryLocationTests {
    // MARK: - Model

    @Test("Un fumetto iCloud lascia il flag a nil, così CloudKit non lo esporta mai")
    func sharedComicLeavesFlagNil() throws {
        let context = try TestStore.makeContext()
        let shared = try LibraryLocationFixtures.makeComic("LocationCondiviso", in: context)
        let onDevice = try LibraryLocationFixtures.makeComic("LocationSulDispositivo", storedOnDevice: true, in: context)

        #expect(shared.storedOnDevice == nil)
        #expect(!shared.isStoredOnDevice)
        #expect(!LibraryLocationFixtures.isInLocalStore(shared))
        #expect(onDevice.isStoredOnDevice)
        #expect(LibraryLocationFixtures.isInLocalStore(onDevice))
    }

    @Test("Il file di un fumetto sul dispositivo sta nella cartella del dispositivo")
    func deviceComicFileURL() {
        let url = LibraryStorage.fileURL(forRelativePath: "Batman 1.cbz", storedOnDevice: true)
        #expect(url == LibraryStorage.deviceRootURL.appendingPathComponent("Batman 1.cbz"))
    }

    // MARK: - Devices without iCloud Drive (the tvOS bug)

    @Test("Senza iCloud Drive i fumetti iCloud degli altri dispositivi non vengono mai cancellati")
    func unreachableSharedComicsAreNeverDeleted() throws {
        let context = try TestStore.makeContext()
        try LibraryLocationFixtures.makeComic("LocationDiUnAltroDispositivo", in: context)
        let viewModel = LibraryViewModel()
        let defaults = LibraryLocationFixtures.freshDefaults()
        let roots = LibraryLocationFixtures.noICloudRoots()
        let start = Date()

        viewModel.performRebuildLibrary(in: context, cloudKnownPaths: [], now: start, graceDefaults: defaults, roots: roots)
        let later = start.addingTimeInterval(MissingFileGrace.missingWindow + 60)
        viewModel.performRebuildLibrary(in: context, cloudKnownPaths: [], now: later, graceDefaults: defaults, roots: roots)
        // Not even "Ricostruisci libreria" by hand.
        viewModel.performRebuildLibrary(in: context, cloudKnownPaths: [], bypassMissingGrace: true, graceDefaults: defaults, roots: roots)

        #expect(try LibraryLocationFixtures.comics(in: context).map(\.title) == ["LocationDiUnAltroDispositivo"])
    }

    @Test("Ricostruisci libreria toglie subito i fumetti del dispositivo il cui file non esiste più")
    func manualRebuildRemovesMissingDeviceComics() throws {
        let context = try TestStore.makeContext()
        try LibraryLocationFixtures.makeComic("LocationCancellato", storedOnDevice: true, in: context)
        let viewModel = LibraryViewModel()

        viewModel.performRebuildLibrary(
            in: context, cloudKnownPaths: [], bypassMissingGrace: true,
            graceDefaults: LibraryLocationFixtures.freshDefaults(), roots: LibraryLocationFixtures.noICloudRoots()
        )

        #expect(try LibraryLocationFixtures.comics(in: context).isEmpty)
    }

    @Test("Ricostruisci libreria toglie anche un fumetto del dispositivo importato da poco se il file non c'è più")
    func manualRebuildRemovesRecentlyAddedMissingDeviceComics() throws {
        let context = try TestStore.makeContext()
        try LibraryLocationFixtures.makeComic("LocationAppenaAggiunto", storedOnDevice: true, addedDaysAgo: 0, in: context)
        // A shared comic added just now stays protected: its file may still be on its way.
        let viewModel = LibraryViewModel()

        viewModel.performRebuildLibrary(
            in: context, cloudKnownPaths: [], bypassMissingGrace: true,
            graceDefaults: LibraryLocationFixtures.freshDefaults(), roots: LibraryLocationFixtures.noICloudRoots()
        )

        #expect(try LibraryLocationFixtures.comics(in: context).isEmpty)
    }

    @Test("Senza iCloud Drive i fumetti iCloud non raggiungibili sono nascosti, gli altri no")
    func unreachableSharedComicsAreHidden() throws {
        let context = try TestStore.makeContext()
        let shared = try LibraryLocationFixtures.makeComic("LocationNascosto", in: context)
        let onDevice = try LibraryLocationFixtures.makeComic("LocationVisibile", storedOnDevice: true, in: context)
        let remote = ComicEntity.create(
            title: "LocationRemoto", relativePath: "LocationRemoto.cbz", format: .cbz,
            isRemotePlaceholder: true, sourceAccountID: UUID(), sourceRelativePath: "smb://nas/LocationRemoto.cbz",
            in: context
        )

        #expect(!LibraryVisibility.isVisible(shared, hidesSharedComics: true))
        #expect(LibraryVisibility.isVisible(onDevice, hidesSharedComics: true))
        #expect(LibraryVisibility.isVisible(remote, hidesSharedComics: true))
        #expect(LibraryVisibility.isVisible(shared, hidesSharedComics: false))
    }

    @Test("Senza iCloud Drive i fumetti salvati qui prima dell'aggiornamento escono da CloudKit")
    func legacyLocalComicsBecomeDeviceComics() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.noICloudRoots()
        let legacy = try LibraryLocationFixtures.makeComic("LocationLegacy", in: context)
        legacy.lastReadPage = 12
        legacy.isFavorite = true
        let id = legacy.id
        try context.save()
        try LibraryLocationFixtures.writeFile(named: "LocationLegacy.cbz", in: roots.device)

        LibraryViewModel().performRebuildLibrary(in: context, cloudKnownPaths: [], graceDefaults: LibraryLocationFixtures.freshDefaults(), roots: roots)

        let all = try LibraryLocationFixtures.comics(in: context)
        #expect(all.count == 1)
        let converted = try #require(all.first)
        #expect(converted.isStoredOnDevice)
        #expect(LibraryLocationFixtures.isInLocalStore(converted))
        #expect(converted.lastReadPage == 12)
        #expect(converted.isFavorite)
        #expect(converted.id == id)
    }

    @Test("Senza iCloud Drive un file nuovo nella cartella diventa un fumetto del dispositivo")
    func newFileWithoutICloudIsDeviceComic() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.noICloudRoots()
        try LibraryLocationFixtures.writeFile(named: "LocationNuovo.cbz", in: roots.device)

        LibraryViewModel().performRebuildLibrary(in: context, cloudKnownPaths: [], graceDefaults: LibraryLocationFixtures.freshDefaults(), roots: roots)

        let comic = try #require(try LibraryLocationFixtures.comics(in: context).first)
        #expect(comic.relativePath == "LocationNuovo.cbz")
        #expect(comic.isStoredOnDevice)
        #expect(LibraryLocationFixtures.isInLocalStore(comic))
    }

    @Test("Senza iCloud Drive un fumetto iCloud omonimo di uno del dispositivo non viene mai toccato")
    func namesakeOfDeviceComicSurvives() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.noICloudRoots()
        // tvOS: a web upload "X" here, and the iPhone's own iCloud "X" arriving through CloudKit.
        try LibraryLocationFixtures.makeComic("LocationOmonimoTV", storedOnDevice: true, in: context)
        try LibraryLocationFixtures.makeComic("LocationOmonimoTV", in: context)
        try LibraryLocationFixtures.writeFile(named: "LocationOmonimoTV.cbz", in: roots.device)
        let viewModel = LibraryViewModel()
        let defaults = LibraryLocationFixtures.freshDefaults()

        viewModel.performRebuildLibrary(in: context, cloudKnownPaths: [], graceDefaults: defaults, roots: roots)
        viewModel.performRebuildLibrary(in: context, cloudKnownPaths: [], bypassMissingGrace: true, graceDefaults: defaults, roots: roots)

        let all = try LibraryLocationFixtures.comics(in: context)
        #expect(all.count == 2)
        #expect(all.filter { !$0.isStoredOnDevice }.count == 1)
    }

    @Test("Senza iCloud Drive un fumetto iCloud omonimo di un download remoto non viene convertito")
    func namesakeOfRemoteDownloadSurvives() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.noICloudRoots()
        // tvOS keeps remote downloads in the same folder as its own comics. A live account: an
        // orphan's row would be cleaned up by the rebuild for reasons unrelated to this test.
        let account = RemoteAccountEntity.create(
            kind: .smb, name: "LocationNAS", serverURLString: "smb://nas", username: nil, password: nil,
            autoScanEnabled: false, in: context
        )
        let remote = ComicEntity.create(
            title: "LocationNAS", relativePath: "LocationNAS.cbz", format: .cbz,
            sourceAccountID: account.id, sourceRelativePath: "smb://nas/LocationNAS.cbz", in: context
        )
        remote.dateAdded = Date().addingTimeInterval(-3 * 24 * 60 * 60)
        try LibraryLocationFixtures.makeComic("LocationNAS", in: context)
        try LibraryLocationFixtures.writeFile(named: "LocationNAS.cbz", in: roots.device)
        let viewModel = LibraryViewModel()
        let defaults = LibraryLocationFixtures.freshDefaults()

        viewModel.performRebuildLibrary(in: context, cloudKnownPaths: [], graceDefaults: defaults, roots: roots)
        viewModel.performRebuildLibrary(in: context, cloudKnownPaths: [], graceDefaults: defaults, roots: roots)

        let all = try LibraryLocationFixtures.comics(in: context)
        #expect(all.count == 2)
        let anyOnDevice = all.contains { $0.isStoredOnDevice }
        #expect(!anyOnDevice)
        #expect(all.filter { $0.sourceAccountID == nil }.count == 1)
    }

    @Test("La conversione dei fumetti legacy avviene una volta sola")
    func legacyConversionRunsOnce() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.noICloudRoots()
        let viewModel = LibraryViewModel()
        let defaults = LibraryLocationFixtures.freshDefaults()
        viewModel.performRebuildLibrary(in: context, cloudKnownPaths: [], graceDefaults: defaults, roots: roots)

        // A mirrored row arriving later whose name happens to match a file here belongs to
        // another device: after the first pass nothing legacy can appear any more.
        try LibraryLocationFixtures.makeComic("LocationArrivatoDopo", in: context)
        try LibraryLocationFixtures.writeFile(named: "LocationArrivatoDopo.cbz", in: roots.device)
        viewModel.performRebuildLibrary(in: context, cloudKnownPaths: [], graceDefaults: defaults, roots: roots)

        let shared = try LibraryLocationFixtures.comics(in: context).filter { !$0.isStoredOnDevice }
        #expect(shared.map(\.title) == ["LocationArrivatoDopo"])
    }

    @Test("In modalità dispositivo un vecchio download remoto in Documents non diventa un fumetto del dispositivo")
    func legacyRemoteDownloadIsNotRegisteredAsDeviceComic() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.makeRoots(sharedIsCloud: true, importsToDevice: true)
        let remote = ComicEntity.create(
            title: "LocationVecchioDownload", relativePath: "LocationVecchioDownload.cbz", format: .cbz,
            sourceAccountID: UUID(), sourceRelativePath: "smb://nas/LocationVecchioDownload.cbz", in: context
        )
        remote.dateAdded = Date().addingTimeInterval(-3 * 24 * 60 * 60)
        try context.save()
        try LibraryLocationFixtures.writeFile(named: "LocationVecchioDownload.cbz", in: roots.device)

        LibraryViewModel().performRebuildLibrary(in: context, cloudKnownPaths: [], graceDefaults: LibraryLocationFixtures.freshDefaults(), roots: roots)

        let all = try LibraryLocationFixtures.comics(in: context)
        let anyOnDevice = all.contains { $0.isStoredOnDevice }
        #expect(!anyOnDevice)
    }

    // MARK: - Rebuild with both folders

    @Test("Un fumetto del dispositivo senza file si rimuove dopo l'attesa, anche con stato iCloud sconosciuto")
    func missingDeviceComicIsRemovedAfterGrace() throws {
        let context = try TestStore.makeContext()
        try LibraryLocationFixtures.makeComic("LocationSparito", storedOnDevice: true, in: context)
        let viewModel = LibraryViewModel()
        let roots = LibraryLocationFixtures.makeRoots(sharedIsCloud: true, importsToDevice: true)

        // Unknown iCloud state (nil): the shared comics wait, the device's own folder doesn't.
        viewModel.performRebuildLibrary(in: context, cloudKnownPaths: nil, bypassMissingGrace: true, graceDefaults: LibraryLocationFixtures.freshDefaults(), roots: roots)

        #expect(try LibraryLocationFixtures.comics(in: context).isEmpty)
    }

    @Test("Un fumetto del dispositivo col file al suo posto resta")
    func presentDeviceComicStays() throws {
        let context = try TestStore.makeContext()
        try LibraryLocationFixtures.makeComic("LocationPresente", storedOnDevice: true, in: context)
        let roots = LibraryLocationFixtures.makeRoots(sharedIsCloud: true, importsToDevice: false)
        try LibraryLocationFixtures.writeFile(named: "LocationPresente.cbz", in: roots.device)

        LibraryViewModel().performRebuildLibrary(in: context, cloudKnownPaths: [], bypassMissingGrace: true, graceDefaults: LibraryLocationFixtures.freshDefaults(), roots: roots)

        #expect(try LibraryLocationFixtures.comics(in: context).map(\.title) == ["LocationPresente"])
    }

    @Test("In modalità iCloud la cartella del dispositivo non viene registrata dal rebuild")
    func iCloudModeLeavesDeviceFolderToAdoption() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.makeRoots(sharedIsCloud: true, importsToDevice: false)
        try LibraryLocationFixtures.writeFile(named: "LocationInbox.cbz", in: roots.device)

        LibraryViewModel().performRebuildLibrary(in: context, cloudKnownPaths: [], graceDefaults: LibraryLocationFixtures.freshDefaults(), roots: roots)

        #expect(try LibraryLocationFixtures.comics(in: context).isEmpty)
    }

    @Test("Lo stesso nome su iCloud e sul dispositivo sono due fumetti")
    func sameNameInBothFoldersAreTwoComics() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.makeRoots(sharedIsCloud: true, importsToDevice: true)
        try LibraryLocationFixtures.writeFile(named: "LocationOmonimo.cbz", in: roots.shared)
        try LibraryLocationFixtures.writeFile(named: "LocationOmonimo.cbz", in: roots.device)
        let viewModel = LibraryViewModel()

        viewModel.performRebuildLibrary(in: context, cloudKnownPaths: ["LocationOmonimo.cbz"], graceDefaults: LibraryLocationFixtures.freshDefaults(), roots: roots)
        viewModel.deduplicateComics(in: context)

        let all = try LibraryLocationFixtures.comics(in: context)
        #expect(all.count == 2)
        #expect(Set(all.map(\.isStoredOnDevice)) == [true, false])
        #expect(viewModel.isRegistered(relativePath: "LocationOmonimo.cbz", storedOnDevice: true, in: context))
        #expect(viewModel.isRegistered(relativePath: "LocationOmonimo.cbz", storedOnDevice: false, in: context))
    }

    @Test("Eliminare il fumetto del dispositivo non tiene in vita il suo file per via dell'omonimo iCloud")
    func deletingDeviceComicIgnoresICloudNamesake() throws {
        let context = try TestStore.makeContext()
        try LibraryLocationFixtures.makeComic("LocationDoppio", in: context)
        try LibraryLocationFixtures.makeComic("LocationDoppio", storedOnDevice: true, in: context)
        let viewModel = LibraryViewModel()

        #expect(!viewModel.shouldRemoveFile(forRelativePath: "LocationDoppio.cbz", storedOnDevice: true, in: context))
        let device = try #require(try LibraryLocationFixtures.comics(in: context).first { $0.isStoredOnDevice })
        context.delete(device)
        try context.save()
        #expect(viewModel.shouldRemoveFile(forRelativePath: "LocationDoppio.cbz", storedOnDevice: true, in: context))
        #expect(!viewModel.shouldRemoveFile(forRelativePath: "LocationDoppio.cbz", storedOnDevice: false, in: context))
    }

    @MainActor
    @Test("Il progresso di un fumetto del dispositivo non viaggia con la chiave della libreria iCloud")
    func deviceComicHasNoProgressSnapshot() throws {
        let context = try TestStore.makeMainQueueContext()
        let device = ComicEntity.create(title: "LocationNoSync", relativePath: "LocationNoSync.cbz", format: .cbz, storedOnDevice: true, in: context)
        let shared = ComicEntity.create(title: "LocationSync", relativePath: "LocationSync.cbz", format: .cbz, in: context)
        try context.save()

        #expect(RemoteProgressSync.snapshots(of: device).isEmpty)
        #expect(RemoteProgressSync.snapshots(of: shared).count == 1)
    }

    // MARK: - Protected comics

    @Test("La protezione sopravvive al passaggio tra iCloud Drive e dispositivo")
    func protectionSurvivesRecreate() throws {
        let context = try TestStore.makeContext()
        let protection = ProtectedComics(defaults: LibraryLocationFixtures.freshDefaults())
        let comic = try LibraryLocationFixtures.makeComic("LocationProtetto", in: context)
        protection.setProtected([comic], true)

        let moved = ComicEntity.recreate(comic, storedOnDevice: true, relativePath: "LocationProtetto.cbz", in: context)
        try context.save()

        #expect(protection.isProtected(moved))
    }

    @Test("Senza iCloud Drive la conversione legacy eredita la protezione dal duplicato assorbito")
    func legacyConversionAbsorbsProtectedDuplicate() throws {
        let context = try TestStore.makeContext()
        let roots = LibraryLocationFixtures.noICloudRoots()
        let protection = ProtectedComics(defaults: LibraryLocationFixtures.freshDefaults())
        // The duplicate dedup would discard is the only protected row.
        let loser = try LibraryLocationFixtures.makeComic("LocationLegacyProtetto", addedDaysAgo: 1, in: context)
        protection.setProtected([loser], true)
        let survivor = try LibraryLocationFixtures.makeComic("LocationLegacyProtetto", addedDaysAgo: 5, in: context)
        #expect(!protection.isProtected(survivor))
        try LibraryLocationFixtures.writeFile(named: "LocationLegacyProtetto.cbz", in: roots.device)

        ComicEntity.convertLegacySharedComicsToDevice(in: context, deviceRoot: roots.device, protection: protection)
        try context.save()

        let all = try LibraryLocationFixtures.comics(in: context)
        #expect(all.count == 1)
        let converted = try #require(all.first)
        #expect(converted.isStoredOnDevice)
        #expect(protection.isProtected(converted))
    }
}

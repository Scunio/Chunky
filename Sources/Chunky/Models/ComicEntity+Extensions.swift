import Foundation
import CoreData

enum ReadingDirection: String, CaseIterable, Identifiable {
    case leftToRight
    case rightToLeft

    var id: String { rawValue }

    var label: String {
        switch self {
        case .leftToRight: AppLocalization.localizedString("Occidentale (sinistra → destra)", comment: "Reading direction")
        case .rightToLeft: AppLocalization.localizedString("Manga (destra → sinistra)", comment: "Reading direction")
        }
    }

    /// "Direzione predefinita" from Settings: the direction every newly added comic starts with.
    static func userDefault(_ defaults: UserDefaults = .standard) -> ReadingDirection {
        ReadingDirection(rawValue: defaults.string(forKey: "defaultReadingDirection") ?? "") ?? .leftToRight
    }

    /// Comics in the library that read the other way. Filtered in memory, not with a predicate:
    /// older rows may have no stored direction, which reads as left-to-right.
    func comicsReadingOtherwise(in context: NSManagedObjectContext) -> [ComicEntity] {
        let request = NSFetchRequest<ComicEntity>(entityName: "ComicEntity")
        return ((try? context.fetch(request)) ?? []).filter { $0.readingDirection != self }
    }

    /// Changing the default only affects comics added afterwards: this is the explicit "apply
    /// to the whole library" the user can choose right after changing it. Returns how many changed.
    @discardableResult
    func applyToAllComics(in context: NSManagedObjectContext) -> Int {
        let comics = comicsReadingOtherwise(in: context)
        comics.forEach { $0.readingDirection = self }
        if context.hasChanges { try? context.save() }
        return comics.count
    }
}

enum ComicFormat: String {
    case cbz
    case cbr
    case pdf
    /// TAR archive of images (`.cbt`, or a plain `.tar`).
    case cbt
    /// EPUB: a comic of one image per page, or a text book (see `TextEPUBBook`).
    case epub
    /// 7-Zip archive of images.
    case cb7

    init?(fileExtension: String) {
        switch fileExtension.lowercased() {
        // Plain archive extensions too: plenty of comics are shared as `.zip`, `.rar` or `.7z`.
        case "cbz", "zip": self = .cbz
        case "cbr", "rar": self = .cbr
        case "pdf": self = .pdf
        // Gzipped TARs too: decompressed once into the cache (see `GzipTARPageProvider`).
        case "cbt", "tar", "gz", "tgz": self = .cbt
        case "epub": self = .epub
        case "cb7", "7z": self = .cb7
        default: return nil
        }
    }

    /// A generic archive extension (`.zip`, `.rar`, `.7z`, `.tar`), not a comic one: such a
    /// file might hold anything, so an import checks it has pages first.
    static func isGenericArchive(_ fileExtension: String) -> Bool {
        ["zip", "rar", "7z", "tar", "gz", "tgz"].contains(fileExtension.lowercased())
    }

    /// Every file extension recognized as a comic, aliases included.
    static let supportedExtensions: [String] = ["cbz", "cbr", "cbt", "cb7", "pdf", "epub", "zip", "rar", "7z", "tar", "gz", "tgz"]

    /// A file's title from its name: without the extension, and without the `.tar` of a
    /// `.tar.gz` ("Tex 1.tar.gz" → "Tex 1").
    static func baseTitle(_ name: String) -> String {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "gz", (base as NSString).pathExtension.lowercased() == "tar" {
            return (base as NSString).deletingPathExtension
        }
        return base
    }
}

extension ComicEntity {
    /// The comic's file on disk: the library root for local/iCloud comics, this device's folder
    /// for comics kept on the device, the per-account remote cache for remote-account ones (see
    /// `LibraryStorage.fileURL(forRelativePath:sourceAccountID:storedOnDevice:)`).
    /// Read on the object's own context queue, like any other attribute.
    var fileURL: URL {
        // A comic in a linked folder is read where it is (see `FolderSource`).
        if let source = sourceRelativePath, FolderSource.isFolderSource(source),
           let inPlace = FolderSource.fileURL(forSource: source) {
            return inPlace
        }
        return LibraryStorage.fileURL(forRelativePath: relativePath ?? "", sourceAccountID: sourceAccountID, storedOnDevice: isStoredOnDevice)
    }

    /// The comic's file is in this device's own folder, not in the iCloud Drive container, and its
    /// record lives in the never-mirrored "Local" store (see `storedOnDevice` in the model).
    var isStoredOnDevice: Bool {
        storedOnDevice?.boolValue == true
    }

    /// Matches comics kept on this device. `storedOnDevice` is nil (never NO) everywhere else.
    static let storedOnDevicePredicate = NSPredicate(format: "storedOnDevice == YES")
    /// Matches every other comic: the shared iCloud library and remote-account ones.
    static let notStoredOnDevicePredicate = NSPredicate(format: "storedOnDevice == nil OR storedOnDevice == NO")

    /// Predicate for the comics of the same kind (device vs shared): `relativePath` is unique only
    /// within its own folder, so a device comic and an iCloud one may share it and be different files.
    static func kindPredicate(storedOnDevice: Bool) -> NSPredicate {
        storedOnDevice ? storedOnDevicePredicate : notStoredOnDevicePredicate
    }

    var format: ComicFormat {
        ComicFormat(rawValue: formatRawValue ?? "") ?? .cbz
    }

    var readingDirection: ReadingDirection {
        get { ReadingDirection(rawValue: readingDirectionRawValue ?? "") ?? .leftToRight }
        set { readingDirectionRawValue = newValue.rawValue }
    }

    var progress: Double {
        guard pageCount > 0 else { return 0 }
        return Double(lastReadPage) / Double(pageCount)
    }

    /// What the progress bars show: the page on screen out of the total, so "Pagina 2 di 3"
    /// reads as two thirds everywhere (`progress` counts pages already turned, for sorting).
    var readingProgress: Double {
        guard pageCount > 0, lastReadPage > 0 else { return 0 }
        return min(Double(lastReadPage + 1) / Double(pageCount), 1)
    }

    var isFinished: Bool {
        pageCount > 0 && lastReadPage >= pageCount - 1
    }

    /// Deterministic survivor ordering, shared by deduplication, progress sync and the
    /// pre-migration cleanup: `dateAdded` and `id` are synced attributes, so every device
    /// (and the offline cleanup below) picks the same survivor. If devices picked different
    /// records, each would delete the one the other keeps and the comic would vanish from both.
    static func precedesAsSurvivor(_ lhs: ComicEntity, _ rhs: ComicEntity) -> Bool {
        let leftDate = lhs.dateAdded ?? .distantFuture
        let rightDate = rhs.dateAdded ?? .distantFuture
        if leftDate != rightDate { return leftDate < rightDate }
        return (lhs.id?.uuidString ?? "") < (rhs.id?.uuidString ?? "")
    }

    /// The survivor of a same-file group, or nil when empty.
    static func survivor(of comics: [ComicEntity]) -> ComicEntity? {
        comics.sorted(by: precedesAsSurvivor).first
    }

    /// Absorbs a same-file duplicate with last-writer-wins on `dateLastOpened`: the freshest read
    /// wins even on an earlier page (going back must not resurrect old pages). On equal clocks the
    /// most advanced page wins, so skewed clocks still converge. Count, cover, favorite, series
    /// and title keep union semantics. Callers delete the loser afterwards.
    ///
    /// Single implementation for the live dedup pass and the progress sync's survivor pick:
    /// both must resolve the same way, or two devices collapse the same group differently.
    func absorbLoser(_ loser: ComicEntity, protection: ProtectedComics = .shared) {
        let loserDate = loser.dateLastOpened ?? .distantPast
        let ownDate = dateLastOpened ?? .distantPast
        if loserDate > ownDate {
            lastReadPage = loser.lastReadPage
            dateLastOpened = loser.dateLastOpened
        } else if loserDate == ownDate {
            lastReadPage = max(lastReadPage, loser.lastReadPage)
        }
        if pageCount <= 0 { pageCount = loser.pageCount }
        // Safe accessors: a direct `coverImageData` read on a row whose external
        // sidecar file is missing raises an uncatchable NSException (see
        // `ComicEntity.safeCoverImageData`) instead of returning nil.
        if safeCoverImageData == nil {
            CoverThumbnailCache.invalidate(for: self)
            coverImageDataInline = loser.safeCoverImageData
        }
        if loser.isFavorite { isFavorite = true }
        // Same union rule as favorites, kept per device (see `ProtectedComics`): a protected
        // comic must not become visible just because its duplicate row survived instead.
        protection.inherit(from: loser, into: self)
        if (seriesName ?? "").isEmpty { seriesName = loser.seriesName }
        if (title ?? "").isEmpty { title = loser.title }
    }

    @discardableResult
    static func create(
        title: String,
        seriesName: String? = nil,
        relativePath: String,
        format: ComicFormat,
        readingDirection: ReadingDirection = .leftToRight,
        isRemotePlaceholder: Bool = false,
        sourceAccountID: UUID? = nil,
        sourceRelativePath: String? = nil,
        storedOnDevice: Bool = false,
        in context: NSManagedObjectContext
    ) -> ComicEntity {
        // `insertNewObject(forEntityName:into:)` invece di `ComicEntity(context:)`: risolve l'entity
        // nel modello del context, non nel registro globale delle classi — con due versioni del
        // modello caricate (migrazione v2→v3, test) la risoluzione globale è ambigua
        // ("Failed to find a unique match") e può legare l'oggetto all'entity sbagliata.
        guard let comic = NSEntityDescription.insertNewObject(forEntityName: "ComicEntity", into: context) as? ComicEntity else {
            fatalError("ComicEntity non trovata nel modello del context")
        }
        comic.id = UUID()
        comic.title = title
        comic.seriesName = seriesName
        comic.relativePath = relativePath
        comic.formatRawValue = format.rawValue
        comic.pageCount = 0
        comic.lastReadPage = 0
        comic.readingDirectionRawValue = readingDirection.rawValue
        comic.dateAdded = Date()
        comic.isRemotePlaceholder = isRemotePlaceholder
        comic.sourceAccountID = sourceAccountID
        comic.sourceRelativePath = sourceRelativePath
        // nil, never NO, for every other comic: a value would be exported to CloudKit.
        comic.storedOnDevice = storedOnDevice ? NSNumber(value: true) : nil

        // `ComicEntity` is reachable from two stores once a second one is attached (see
        // `PersistenceController`): the default one (CloudKit-mirrored) and "Local" (never
        // synced). With more than one store able to hold this entity, every instance must be
        // explicitly assigned or Core Data can't tell which store to save it to. A comic that
        // came from a remote-account scan — placeholder or already downloaded, the flag flips
        // but the object never moves stores afterwards — goes to "Local"; everything else keeps
        // going to the default store, exactly as before this second store existed.
        // A comic kept on this device goes to "Local" too: mirrored, its record would reach
        // devices that can never get its file, and their rebuild would delete it everywhere.
        let isLocalOnly = isRemotePlaceholder || sourceAccountID != nil || storedOnDevice
        if let store = Self.targetStore(isLocalOnly: isLocalOnly, in: context) {
            context.assign(comic, to: store)
        }
        return comic
    }

    /// Rimuove i segnaposto mai scaricati di un account eliminato: senza più
    /// l'account non potrebbero mai scaricarsi. I fumetti già scaricati restano
    /// in libreria. Ritorna quanti ne ha rimossi, per il log.
    ///
    /// A linked folder's comics go too, opened or not: they're read in place, never copied, so
    /// without the account they're only dead links (see `FolderSource`).
    @discardableResult
    static func deleteOrphanPlaceholders(ofAccountID accountID: UUID, in context: NSManagedObjectContext) -> Int {
        let request = ComicEntity.fetchRequest()
        request.predicate = NSPredicate(
            format: "sourceAccountID == %@ AND (isRemotePlaceholder == YES OR sourceRelativePath BEGINSWITH %@)",
            accountID as CVarArg, FolderSource.scheme + "://"
        )
        guard let orphans = try? context.fetch(request), !orphans.isEmpty else { return 0 }
        for orphan in orphans { context.delete(orphan) }
        AppLog.log("Pulizia orfani: rimossi \(orphans.count) segnaposto mai scaricati")
        return orphans.count
    }

    /// Come sopra ma senza sapere quale account è sparito (usato da Ricostruisci
    /// libreria): elimina i segnaposto il cui account non esiste più, tiene quelli
    /// degli account esistenti e tutti i fumetti scaricati.
    @discardableResult
    static func deletePlaceholdersWithMissingAccount(in context: NSManagedObjectContext) -> Int {
        let request = ComicEntity.fetchRequest()
        // Linked-folder comics as well, opened or not: nothing of theirs is in the library.
        request.predicate = NSPredicate(
            format: "sourceAccountID != nil AND (isRemotePlaceholder == YES OR sourceRelativePath BEGINSWITH %@)",
            FolderSource.scheme + "://"
        )
        guard let placeholders = try? context.fetch(request), !placeholders.isEmpty else { return 0 }
        let accountRequest = RemoteAccountEntity.fetchRequest()
        let existingIDs = Set((try? context.fetch(accountRequest))?.compactMap(\RemoteAccountEntity.id) ?? [])
        let orphans = placeholders.filter { ph in
            guard let id = ph.sourceAccountID else { return false }
            return !existingIDs.contains(id)
        }
        for orphan in orphans { context.delete(orphan) }
        if !orphans.isEmpty {
            AppLog.log("Ricostruisci: rimossi \(orphans.count) segnaposto di account eliminati")
        }
        return orphans.count
    }

    private static func targetStore(isLocalOnly: Bool, in context: NSManagedObjectContext) -> NSPersistentStore? {
        guard let stores = context.persistentStoreCoordinator?.persistentStores, stores.count > 1 else {
            // A single store is unambiguous (the tests' in-memory stack, by design) — but it can
            // also mean the "Local" store failed to load in production (see
            // `PersistenceController.loadStores`) and every remote-account comic is about to
            // silently fall back to the CloudKit-mirrored store instead, which is exactly the
            // cross-device placeholder leak that store exists to prevent. Only the second case is
            // worth surfacing.
            if isLocalOnly {
                DiagnosticLog.log("ComicEntity.create: no second persistent store attached, a local-only comic may sync via CloudKit")
            }
            return nil
        }
        return stores.first { ($0.configurationName == PersistenceController.localOnlyConfigurationName) == isLocalOnly }
    }
}

extension ComicEntity {
    /// Rows the library fetch loads at a time. Without it, ordering by title makes SQLite carry
    /// every whole row — including the inline cover, tens of KB each — through a temporary file:
    /// measured, 300 comics wrote ~15 MB to disk on every fetch, which on iOS ran for every page
    /// turn. With batches the rows are only read.
    static let libraryFetchBatchSize = 50

    /// Title order the way a person counts: "Chapter 4", "Chapter 5", … "Chapter 40". A plain
    /// sort on the string put 40 right after 4, and the reader opened it as the next comic.
    static var naturalTitleOrder: NSSortDescriptor {
        NSSortDescriptor(
            key: #keyPath(ComicEntity.title), ascending: true,
            selector: #selector(NSString.localizedStandardCompare(_:))
        )
    }
}

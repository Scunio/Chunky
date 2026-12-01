import Combine
import CoreData
import Foundation

/// Comics hidden behind the passcode: a per-device set of `ComicEntity.id`s.
///
/// In UserDefaults, never in Core Data: any attribute with a value is exported to CloudKit (even
/// one marked non-syncable, the `storedOnDevice` trap), and a "protected" flag reaching a device
/// without a passcode would be either a comic nobody can open or a protection that protects
/// nothing. The passcode itself is per device too (`ParentalLock`).
///
/// Keyed by `id`, not by path or `objectID`: `ComicEntity.recreate` keeps the `id` when a comic
/// moves between iCloud Drive and this device, while the `objectID` changes right there and the
/// path changes on a name collision.
///
/// Not `@MainActor`: `absorbLoser` and the rebuild call it on the scan context's queue. The sets
/// are guarded by `stateLock`; `isUnlocked` is main-thread only (it drives the UI).
final class ProtectedComics: ObservableObject {
    static let shared = ProtectedComics()

    static let idsKey = "protectedComics.ids"
    /// `uuid -> "d|path"` (kept on this device) / `"s|path"` (shared iCloud library): where the
    /// protected comic's file is, to find it again after another device collapsed its row into a
    /// duplicate with a different `id` (the deletion reaches here through CloudKit).
    static let hintsKey = "protectedComics.hints"
    /// `uuid -> first time it was missing`: see `pruneGrace`.
    static let missingSinceKey = "protectedComics.missingSince"
    /// A protected id that no row carries any more is dropped only after this long: during a
    /// CloudKit import or an iCloud reconciliation a row can be briefly missing, and dropping it
    /// right away would make the comic visible again when it comes back.
    static let pruneGrace: TimeInterval = 7 * 24 * 60 * 60

    /// False at every launch: a cold start always asks for the passcode again.
    @Published private(set) var isUnlocked = false

    private let defaults: UserDefaults
    private let stateLock = NSLock()
    /// Serial: the UserDefaults writes, outside `stateLock` (see `persistLocked`).
    private let persistQueue = DispatchQueue(label: "Chunky.ProtectedComics.persist")
    private var ids: Set<String>
    private var hints: [String: String]
    private var missingSince: [String: Double]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        ids = Set(defaults.stringArray(forKey: Self.idsKey) ?? [])
        hints = defaults.dictionary(forKey: Self.hintsKey) as? [String: String] ?? [:]
        missingSince = defaults.dictionary(forKey: Self.missingSinceKey) as? [String: Double] ?? [:]
    }

    var protectedCount: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return ids.count
    }

    func isProtected(id: UUID?) -> Bool {
        guard let id else { return false }
        stateLock.lock()
        defer { stateLock.unlock() }
        return ids.contains(id.uuidString)
    }

    /// Reads `comic.id`: call it on the comic's context queue, like any other attribute.
    func isProtected(_ comic: ComicEntity) -> Bool {
        isProtected(id: comic.id)
    }

    /// The cover must not be shown (nor decoded): protected and the session is still locked.
    func hidesContent(of comic: ComicEntity) -> Bool {
        !isUnlocked && isProtected(comic)
    }

    /// Protects (or unprotects) `comics` together with their same-file twins — the duplicate rows
    /// for the same `relativePath` and kind that deduplication hasn't collapsed yet. Otherwise,
    /// if another device's dedup kept an unprotected twin, the comic would come back visible.
    /// A row without an `id` (older records) gets one first: the field already exists in the
    /// CloudKit Production schema, so writing it is safe. The caller saves.
    func setProtected(_ comics: [ComicEntity], _ protected: Bool) {
        var rows: [ComicEntity] = []
        for comic in comics {
            rows.append(comic)
            rows += Self.twins(of: comic)
        }
        stateLock.lock()
        for row in rows {
            if protected {
                if row.id == nil { row.id = UUID() }
                guard let key = row.id?.uuidString else { continue }
                ids.insert(key)
                hints[key] = Self.hint(path: row.relativePath, storedOnDevice: row.isStoredOnDevice, isRemote: row.sourceAccountID != nil)
                missingSince[key] = nil
            } else if let key = row.id?.uuidString {
                ids.remove(key)
                hints[key] = nil
                missingSince[key] = nil
            }
        }
        persistLocked()
        stateLock.unlock()
        notifyChange()
    }

    /// Deduplication: the surviving row of a protected loser stays protected. It gets an `id`
    /// first if it has none. The loser's id stays in the set until `reconcile` drops it.
    func inherit(from loser: ComicEntity, into winner: ComicEntity) {
        guard isProtected(loser) else { return }
        if winner.id == nil { winner.id = UUID() }
        guard let key = winner.id?.uuidString else { return }
        stateLock.lock()
        ids.insert(key)
        hints[key] = Self.hint(path: winner.relativePath, storedOnDevice: winner.isStoredOnDevice, isRemote: winner.sourceAccountID != nil)
        missingSince[key] = nil
        persistLocked()
        stateLock.unlock()
        notifyChange()
    }

    /// The comic was deleted from the library: it has nothing left to protect.
    func forget(id: UUID) {
        let key = id.uuidString
        stateLock.lock()
        let changed = ids.remove(key) != nil
        hints[key] = nil
        missingSince[key] = nil
        persistLocked()
        stateLock.unlock()
        if changed { notifyChange() }
    }

    /// The passcode is gone: a protected comic without a passcode could never be opened again.
    func removeAll() {
        stateLock.lock()
        ids.removeAll()
        hints.removeAll()
        missingSince.removeAll()
        persistLocked()
        stateLock.unlock()
        notifyChange()
        lock()
    }

    /// Always assigns, even when already locked: subscribers to `$isUnlocked` (an open reader
    /// that must go back to its gate) rely on hearing every lock.
    func lock() {
        if Thread.isMainThread {
            isUnlocked = false
        } else {
            DispatchQueue.main.async { self.isUnlocked = false }
        }
    }

    /// Called only by `ParentalLock`, after it verified the passcode or biometrics.
    func markUnlocked() {
        if Thread.isMainThread {
            isUnlocked = true
        } else {
            DispatchQueue.main.async { self.isUnlocked = true }
        }
    }

    // MARK: - Reconciling with the library

    /// The minimum of a library row `reconcile` needs: fetched as a dictionary by the caller, so
    /// a pass over the whole library never materializes objects (or their covers).
    struct Row {
        let objectID: NSManagedObjectID
        let id: UUID?
        let relativePath: String?
        let storedOnDevice: Bool
        let isRemote: Bool
    }

    /// Brings the set in line with the rows actually in the library:
    /// - a protected id still present gets its hint refreshed (path changes on a move) and its
    ///   missing countdown cleared;
    /// - a vanished id whose hint matches a surviving row (another device collapsed the duplicate
    ///   group and kept a different row) moves its protection onto that row;
    /// - otherwise the id is dropped once missing for longer than `pruneGrace`.
    ///
    /// Returns the matching rows that have no `id` yet: the caller assigns one, saves and calls
    /// `setProtected`. Never runs on an empty row list — a failed or partial fetch must not look
    /// like "every protected comic is gone".
    @discardableResult
    func reconcile(rows: [Row], now: Date = Date()) -> [NSManagedObjectID] {
        guard !rows.isEmpty else { return [] }
        var rowsByID: [String: Row] = [:]
        var rowsByHint: [String: [Row]] = [:]
        for row in rows {
            if let key = row.id?.uuidString, rowsByID[key] == nil { rowsByID[key] = row }
            if let hint = Self.hint(path: row.relativePath, storedOnDevice: row.storedOnDevice, isRemote: row.isRemote) {
                rowsByHint[hint, default: []].append(row)
            }
        }

        var needingIDs: [NSManagedObjectID] = []
        stateLock.lock()
        let before = ids
        for key in ids.sorted() {
            if let row = rowsByID[key] {
                hints[key] = Self.hint(path: row.relativePath, storedOnDevice: row.storedOnDevice, isRemote: row.isRemote)
                missingSince[key] = nil
                continue
            }
            if let hint = hints[key], let survivors = rowsByHint[hint], !survivors.isEmpty {
                for survivor in survivors {
                    if let survivorKey = survivor.id?.uuidString {
                        ids.insert(survivorKey)
                        hints[survivorKey] = hint
                        missingSince[survivorKey] = nil
                    } else {
                        needingIDs.append(survivor.objectID)
                    }
                }
                ids.remove(key)
                hints[key] = nil
                missingSince[key] = nil
                continue
            }
            let since = missingSince[key] ?? now.timeIntervalSince1970
            missingSince[key] = since
            if now.timeIntervalSince1970 - since > Self.pruneGrace {
                ids.remove(key)
                hints[key] = nil
                missingSince[key] = nil
            }
        }
        persistLocked()
        let changed = ids != before
        stateLock.unlock()
        if changed { notifyChange() }
        return needingIDs
    }

    // MARK: - Private

    /// Remote-account rows get no hint: they live in the never-mirrored "Local" store, so no other
    /// device can collapse them, and their path is only unique within the account.
    private static func hint(path: String?, storedOnDevice: Bool, isRemote: Bool) -> String? {
        guard !isRemote, let path, !path.isEmpty else { return nil }
        return (storedOnDevice ? "d|" : "s|") + path
    }

    /// Same file, same kind (device vs shared), never remote-account rows: the same grouping as
    /// deduplication (`deduplicateComics`).
    private static func twins(of comic: ComicEntity) -> [ComicEntity] {
        guard comic.sourceAccountID == nil,
              let path = comic.relativePath, !path.isEmpty,
              let context = comic.managedObjectContext else { return [] }
        let request = ComicEntity.fetchRequest()
        request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "relativePath == %@ AND sourceAccountID == nil", path),
            ComicEntity.kindPredicate(storedOnDevice: comic.isStoredOnDevice)
        ])
        return ((try? context.fetch(request)) ?? []).filter { $0 !== comic && !$0.isDeleted }
    }

    /// Call with `stateLock` held: takes a snapshot and hands the write to `persistQueue`.
    ///
    /// Never `defaults.set` with `stateLock` held. The write posts
    /// `UserDefaults.didChangeNotification` synchronously, and SwiftUI's `@AppStorage` observer
    /// then waits for the render lock. Meanwhile the main thread, rendering the library under
    /// that lock, calls `isProtected` and waits for `stateLock`. That deadlock froze the app at
    /// every launch with a protected comic (`reconcile` runs at launch, on the scan queue), until
    /// a reinstall cleared the set. Enqueued while still holding the lock, so snapshots are
    /// written in the order they were taken.
    private func persistLocked() {
        let idsSnapshot = ids.sorted()
        let hintsSnapshot = hints
        let missingSnapshot = missingSince
        let defaults = defaults
        persistQueue.async {
            defaults.set(idsSnapshot, forKey: Self.idsKey)
            defaults.set(hintsSnapshot, forKey: Self.hintsKey)
            defaults.set(missingSnapshot, forKey: Self.missingSinceKey)
        }
    }

    /// Waits for the pending writes to UserDefaults (tests that read the defaults back).
    func flushPersistence() {
        persistQueue.sync {}
    }

    private func notifyChange() {
        if Thread.isMainThread {
            objectWillChange.send()
        } else {
            DispatchQueue.main.async { self.objectWillChange.send() }
        }
    }
}

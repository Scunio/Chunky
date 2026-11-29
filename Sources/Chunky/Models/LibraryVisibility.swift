import Foundation

/// Which comics the library lists can show at all.
///
/// On a device without iCloud Drive (tvOS always, iPhone/iPad/Mac with iCloud Drive off for the
/// app) the records of the shared iCloud library still arrive through CloudKit, but their files are
/// in other devices' iCloud containers and can never be opened here. They used to be deleted by the
/// rebuild after the grace period — and the deletion travelled back through CloudKit, removing them
/// from the devices that have the files. Now they are kept (see `performRebuildLibrary`) and hidden.
///
/// The flag is resolved off the main thread (it needs the library root, which may wait on the
/// ubiquity daemon) and cached; lists re-filter when it changes (`didChangeNotification`).
enum LibraryVisibility {
    static let didChangeNotification = Notification.Name("LibraryVisibilityDidChange")

    nonisolated(unsafe) private static var cachedHidesShared = defaultHidesShared
    private static let lock = NSLock()

    private static var defaultHidesShared: Bool {
        #if os(tvOS)
        // tvOS never has an iCloud Drive container — except under UI tests, whose fixtures are
        // device comics anyway; no reason to special-case them.
        return true
        #else
        return false
        #endif
    }

    /// Shared iCloud comics are unreachable on this device and must not be listed.
    static var hidesSharedComics: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cachedHidesShared
    }

    /// Records the current answer; called whenever the library root is (re)resolved.
    static func update(sharedRootIsCloud: Bool) {
        let hides = !sharedRootIsCloud
        lock.lock()
        let changed = cachedHidesShared != hides
        cachedHidesShared = hides
        lock.unlock()
        guard changed else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }

    /// Whether `comic` belongs in the library lists. Remote-account comics and comics kept on this
    /// device always do; shared iCloud ones only where iCloud Drive is reachable.
    static func isVisible(_ comic: ComicEntity) -> Bool {
        isVisible(comic, hidesSharedComics: hidesSharedComics)
    }

    static func isVisible(_ comic: ComicEntity, hidesSharedComics: Bool) -> Bool {
        guard hidesSharedComics else { return true }
        return comic.sourceAccountID != nil || comic.isStoredOnDevice
    }
}

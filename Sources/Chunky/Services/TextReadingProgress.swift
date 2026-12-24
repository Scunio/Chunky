import CoreData
import Foundation

/// What reading a text book records: the same attributes a comic does, with positions for pages.
@MainActor
final class TextReadingProgress {
    static let saveInterval: TimeInterval = 5

    /// Where a recorded position goes besides the library. A test replaces it: CloudKit and the
    /// servers aren't there to talk to.
    struct Outlets {
        var push: @MainActor (ComicEntity) -> Void = TextReadingProgress.push
        var finished: @MainActor (ComicEntity) -> Void = TextReadingProgress.notifyTrackers
    }

    let comic: ComicEntity
    let count: Int
    let policy: ProgressRecordingPolicy
    private let context: NSManagedObjectContext
    private let outlets: Outlets
    /// The progress this reader recorded itself, to tell it from another device's.
    private(set) var local: (position: Int32, date: Date)?
    private var pendingSave: DispatchWorkItem?
    private var lastSave = Date.distantPast

    init(comic: ComicEntity, count: Int, policy: ProgressRecordingPolicy, context: NSManagedObjectContext,
         outlets: Outlets = Outlets()) {
        self.outlets = outlets
        self.comic = comic
        self.count = count
        self.policy = policy
        self.context = context
    }

    /// The position to resume from. Also puts the book's size in the library, which a row
    /// registered before the file was here, or as a comic of illustrations, has wrong.
    func open() -> Int {
        let saved = min(max(Int(comic.lastReadPage), 0), count - 1)
        if comic.pageCount != Int32(count) {
            comic.pageCount = Int32(count)
            try? context.save()
        }
        if let opened = comic.dateLastOpened { local = (comic.lastReadPage, opened) }
        return saved
    }

    /// The reader turned to `position`. Nothing in incognito: the row must stay untouched.
    func record(_ position: Int, at date: Date = Date()) {
        guard policy.savesProgress, !comic.isDeleted, comic.managedObjectContext != nil else { return }
        let wasFinished = comic.isFinished
        comic.lastReadPage = Int32(min(max(position, 0), count - 1))
        comic.dateLastOpened = date
        local = (comic.lastReadPage, date)
        if !wasFinished, comic.isFinished, policy.updatesTrackers { outlets.finished(comic) }
        scheduleSave()
        if policy.pushesProgress { outlets.push(comic) }
    }

    /// The position another device reached, to offer; nil for this reader's own progress coming
    /// back (which, when stale, is undone: see `ReaderContentView.handleRemotePageChange`).
    func remoteChange(to remote: Int, showing position: Int) -> Int? {
        guard policy.followsRemoteProgress, !comic.isDeleted, comic.managedObjectContext != nil else { return nil }
        if let local, let incoming = comic.dateLastOpened, incoming <= local.date, Int32(remote) != local.position {
            comic.lastReadPage = local.position
            comic.dateLastOpened = local.date
            scheduleSave()
            return nil
        }
        let target = min(max(remote, 0), count - 1)
        return target == position ? nil : target
    }

    private static func notifyTrackers(_ comic: ComicEntity) {
        let finished = TrackedComic(comic)
        Task { @MainActor in TrackerSync.shared.comicsFinished([finished]) }
    }

    private static func push(_ comic: ComicEntity) {
        RemoteProgressSync.requestPush(comic)
        // Komga counts an EPUB's progress its own way: it only hears that the book is finished.
        if comic.isFinished { KomgaProgressPush.requestPush(comic) }
        KavitaProgressPush.requestPush(comic, isTextBook: true)
        JellyfinProgressPush.requestPush(comic)
    }

    private func scheduleSave() {
        if Date().timeIntervalSince(lastSave) >= Self.saveInterval {
            lastSave = Date()
            try? context.save()
            return
        }
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.flush() }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveInterval, execute: work)
    }

    /// Writes what is still pending: on exit and on going to the background.
    func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        if context.hasChanges {
            lastSave = Date()
            try? context.save()
        }
        #if os(iOS)
        RemoteProgressSync.flushPushInBackgroundTask()
        #else
        RemoteProgressSync.flushPush()
        #endif
    }

    /// The row was deleted: nothing pending may be written to it.
    func abandon() {
        pendingSave?.cancel()
        pendingSave = nil
    }
}

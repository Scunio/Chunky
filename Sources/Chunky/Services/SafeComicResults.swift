import CoreData
import Combine
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Live main-context results fetched inside an Objective-C exception boundary.
/// SwiftUI's `@FetchRequest` uses an `NSFetchedResultsController` that cannot catch
/// `NSException` raised while Core Data materializes rows from a damaged store.
@MainActor
final class SafeManagedObjectResults<Object: NSManagedObject>: ObservableObject {
    @Published private(set) var items: [Object] = []
    @Published private(set) var error: Error?
    /// False until the first fetch has finished: the library shows nothing (not "empty") until then.
    @Published private(set) var hasLoaded = false

    private weak var context: NSManagedObjectContext?
    private var notificationToken: NSObjectProtocol?
    private var visibilityToken: NSObjectProtocol?
    private var refreshTask: Task<Void, Never>?
    private let request: NSFetchRequest<NSFetchRequestResult>
    /// See `ProgressChangePolicy`.
    private let progressChangePolicy: ProgressChangePolicy
    private var progressRefreshWorkItem: DispatchWorkItem?

    /// How a change that touches *only* reading progress (`lastReadPage`/`dateLastOpened`, what
    /// the reader writes in memory on every page turn) is handled. Refetching the whole library
    /// — in every open window — and republishing it on each turn made every library and reader
    /// window re-render mid-animation.
    enum ProgressChangePolicy {
        /// Coalesced: a few seconds after the last progress change observers are told to
        /// re-render (no refetch: the rows and their title order can't have changed), so views
        /// that derive from progress (status filters, "Now Reading") still catch up.
        case coalesce
        /// Ignored entirely: for consumers that never depend on progress (the reader window's
        /// "next comic" list, ordered by title).
        case ignore
    }

    private nonisolated static var progressOnlyKeys: Set<String> { ["lastReadPage", "dateLastOpened"] }
    private nonisolated static var progressRefreshDelay: TimeInterval { 3 }

    init(request: NSFetchRequest<NSFetchRequestResult>, progressChangePolicy: ProgressChangePolicy = .coalesce) {
        self.request = request
        self.progressChangePolicy = progressChangePolicy
        request.resultType = .managedObjectResultType
    }

    func start(in context: NSManagedObjectContext) {
        if self.context !== context {
            stop()
            self.context = context
            notificationToken = NotificationCenter.default.addObserver(
                forName: .NSManagedObjectContextObjectsDidChange,
                object: context,
                queue: .main
            ) { [weak self, entityName = request.entityName] notification in
                // Only changes to rows of this kind can change these results: an account
                // stamping its scan date every few minutes, or anything else saved in the
                // context, otherwise republished the whole library and re-rendered every view
                // on it — rebuilding an open menu under the user's finger (flicker, lost taps).
                guard Self.touchesEntity(notification, named: entityName) else { return }
                // Evaluated here, synchronously on the main queue (where the view context
                // posts it): `changedValuesForCurrentEvent()` is only meaningful during the
                // notification itself.
                let progressOnly = Self.isProgressOnlyChange(notification)
                Task { @MainActor in
                    if progressOnly {
                        self?.handleProgressOnlyChange()
                    } else {
                        self?.scheduleRefresh()
                    }
                }
            }
            // iCloud Drive appeared or went away: shared comics become (un)reachable here.
            visibilityToken = NotificationCenter.default.addObserver(
                forName: LibraryVisibility.didChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.scheduleRefresh() }
            }
        }
        refresh()
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        progressRefreshWorkItem?.cancel()
        progressRefreshWorkItem = nil
        if let notificationToken {
            NotificationCenter.default.removeObserver(notificationToken)
            self.notificationToken = nil
        }
        if let visibilityToken {
            NotificationCenter.default.removeObserver(visibilityToken)
            self.visibilityToken = nil
        }
        context = nil
    }

    func retry() {
        refresh()
    }

    private nonisolated static func isProgressOnlyChange(_ notification: Notification) -> Bool {
        let info = notification.userInfo ?? [:]
        for key in [NSInsertedObjectsKey, NSDeletedObjectsKey, NSRefreshedObjectsKey, NSInvalidatedObjectsKey] {
            if let objects = info[key] as? Set<NSManagedObject>, !objects.isEmpty { return false }
        }
        if info[NSInvalidatedAllObjectsKey] != nil { return false }
        guard let updated = info[NSUpdatedObjectsKey] as? Set<NSManagedObject>, !updated.isEmpty else { return false }
        return updated.allSatisfy { object in
            guard object is ComicEntity else { return false }
            let changed = Set(object.changedValuesForCurrentEvent().keys)
            return !changed.isEmpty && changed.isSubset(of: progressOnlyKeys)
        }
    }

    private func handleProgressOnlyChange() {
        switch progressChangePolicy {
        case .ignore:
            return
        case .coalesce:
            progressRefreshWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.progressRefreshWorkItem = nil
                self?.objectWillChange.send()
            }
            progressRefreshWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.progressRefreshDelay, execute: work)
        }
    }

    /// Whether a context change involves objects of `entityName` (or invalidates everything).
    nonisolated static func touchesEntity(_ notification: Notification, named entityName: String?) -> Bool {
        guard let entityName else { return true }
        let info = notification.userInfo ?? [:]
        if info[NSInvalidatedAllObjectsKey] != nil { return true }
        for key in [NSInsertedObjectsKey, NSUpdatedObjectsKey, NSDeletedObjectsKey, NSRefreshedObjectsKey, NSInvalidatedObjectsKey] {
            guard let objects = info[key] as? Set<NSManagedObject> else { continue }
            if objects.contains(where: { $0.entity.name == entityName }) { return true }
        }
        return false
    }

    /// Shortest time between two refetches caused by library changes.
    private nonisolated static var minimumRefreshInterval: TimeInterval { 0.4 }
    private var lastScheduledRefresh: Date?

    /// The first change is picked up at once; the ones that follow closely (an import, a scan, a
    /// sync) share one refetch, instead of one for each of hundreds of comics.
    private func scheduleRefresh() {
        progressRefreshWorkItem?.cancel()
        progressRefreshWorkItem = nil
        guard refreshTask == nil else { return }
        let wait = lastScheduledRefresh.map { Self.minimumRefreshInterval - Date().timeIntervalSince($0) } ?? 0
        refreshTask = Task { @MainActor [weak self] in
            if wait > 0 {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            } else {
                await Task.yield()
            }
            guard !Task.isCancelled else { return }
            self?.refreshTask = nil
            self?.lastScheduledRefresh = Date()
            self?.refresh()
        }
    }

    private func refresh() {
        guard let context else { return }
        var fetchError: NSError?
        guard let objects = ObjCExceptionCatcher.safeFetchRequest(
            request,
            in: context,
            failure: &fetchError
        ) as? [Object], fetchError == nil else {
            let error = fetchError ?? NSError(
                domain: "com.scunio.chunky.coredata-fetch",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: AppLocalization.localizedString(
                    "Core Data non ha restituito i dati richiesti.",
                    comment: "Library fetch returned nothing"
                )]
            )
            self.error = error
            DiagnosticLog.log("Fetch Core Data intercettata: \((error as NSError).localizedDescription) \((error as NSError).userInfo)")
            return
        }
        error = nil
        // Every comic list goes through here: shared iCloud comics that can't be opened on this
        // device (no iCloud Drive) are left out of all of them alike (see `LibraryVisibility`).
        let visible = objects.filter { object in
            guard let comic = object as? ComicEntity else { return true }
            return LibraryVisibility.isVisible(comic)
        }
        // A handful of rows leaving or arriving (a delete, one import, a sync) is animated:
        // the cover shrinks away and the grid closes the gap instead of jumping. Not the first
        // load, a bulk import or a rebuild — animating hundreds of cells would only stutter.
        // Never in the first moments after launch: the library fills in batches (iCloud, the
        // rebuild scan) and animating each batch made the covers slide sideways and settle.
        // What the user sees at launch is a single fade of the whole content (see `LibraryView`).
        if hasSettled, Self.shouldAnimateChange(from: items, to: visible) {
            withAnimation(Self.changeAnimation) { items = visible }
        } else {
            items = visible
        }
        if !hasLoaded {
            hasLoaded = true
            loadedAt = Date()
        }
    }

    private var loadedAt: Date?

    /// How long after the first fetch changes stop being treated as part of the launch.
    private nonisolated static var settleDelay: TimeInterval { 6 }

    private var hasSettled: Bool {
        guard let loadedAt else { return false }
        return Date().timeIntervalSince(loadedAt) > Self.settleDelay
    }

    /// Most rows that may come or go in one refresh and still be animated.
    nonisolated static var animatedChangeLimit: Int { 40 }

    /// `nil` (no animation) when the user asked for reduced motion: the transition then
    /// degrades to an instant change.
    static var changeAnimation: Animation? {
        isReduceMotionEnabled ? .easeInOut(duration: 0.2) : .snappy(duration: 0.35)
    }

    nonisolated static func shouldAnimateChange(from old: [Object], to new: [Object]) -> Bool {
        guard !old.isEmpty, old.count != new.count || old.map(\.objectID) != new.map(\.objectID) else { return false }
        let oldIDs = Set(old.map(\.objectID))
        let newIDs = Set(new.map(\.objectID))
        let changed = oldIDs.symmetricDifference(newIDs).count
        return changed > 0 && changed <= animatedChangeLimit
    }

    static var isReduceMotionOn: Bool { isReduceMotionEnabled }

    private static var isReduceMotionEnabled: Bool {
        #if canImport(UIKit)
        UIAccessibility.isReduceMotionEnabled
        #else
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #endif
    }
}

typealias SafeComicResults = SafeManagedObjectResults<ComicEntity>

extension SafeManagedObjectResults where Object == ComicEntity {
    convenience init() {
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "ComicEntity")
        request.sortDescriptors = [ComicEntity.naturalTitleOrder]
        request.fetchBatchSize = ComicEntity.libraryFetchBatchSize
        self.init(request: request)
    }

    convenience init(progressChangePolicy: ProgressChangePolicy) {
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "ComicEntity")
        request.sortDescriptors = [ComicEntity.naturalTitleOrder]
        request.fetchBatchSize = ComicEntity.libraryFetchBatchSize
        self.init(request: request, progressChangePolicy: progressChangePolicy)
    }

    var comics: [ComicEntity] { items }
}

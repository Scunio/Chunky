import Combine
import CoreData
import Foundation
import SwiftUI
#if canImport(CoreSpotlight) && !os(tvOS)
import CoreSpotlight
import UniformTypeIdentifiers
#endif

/// Makes the library searchable from the system search (Spotlight on iPhone, iPad and Mac):
/// title, series and cover, and a tap opens the comic in Chunky.
///
/// Privacy rules, because Spotlight shows its results outside the app:
/// - protected comics are never indexed;
/// - with the app lock on ("Codice e protezione"), nothing is indexed at all and the index is
///   cleared — the titles would otherwise be readable from the Home Screen without the code.
///
/// The index is rebuilt as a whole only when what it would contain changes (`signature`), so
/// the frequent library refreshes cost a string comparison, not a reindex.
enum SpotlightIndexer {
    static let domain = "com.scunio.Chunky.comics"
    private static let signatureKey = "spotlightIndexSignature"

    /// One entry per comic that may appear in Spotlight.
    struct Entry: Equatable {
        let id: String
        let title: String
        let series: String?
        let pageCount: Int
    }

    /// The comics allowed in Spotlight: never protected ones, none at all with the app lock on.
    static func entries(for comics: [ComicEntity], appLockEnabled: Bool, isProtected: (ComicEntity) -> Bool) -> [Entry] {
        guard !appLockEnabled else { return [] }
        return comics.compactMap { comic in
            guard let id = comic.id?.uuidString, !isProtected(comic) else { return nil }
            return Entry(id: id, title: comic.title ?? "", series: comic.seriesName, pageCount: Int(comic.pageCount))
        }
    }

    /// Cheap fingerprint of the entries, to skip reindexing when nothing visible changed.
    static func signature(of entries: [Entry]) -> String {
        entries
            .map { "\($0.id)|\($0.title)|\($0.series ?? "")|\($0.pageCount)" }
            .sorted()
            .joined(separator: "\n")
    }

    /// Brings the index in line with the library. Call it whenever the library changes.
    @MainActor
    static func sync(_ comics: [ComicEntity], defaults: UserDefaults = .standard) {
        #if canImport(CoreSpotlight) && !os(tvOS)
        // UI tests must not leave entries in the simulator's Spotlight.
        guard !CommandLine.arguments.contains("--uitesting"), CSSearchableIndex.isIndexingAvailable() else { return }
        let protection = ProtectedComics.shared
        let entries = entries(for: comics, appLockEnabled: ParentalLock.shared.isEnabled) { protection.isProtected($0) }
        let newSignature = signature(of: entries)
        guard defaults.string(forKey: signatureKey) != newSignature else { return }

        let covers = Dictionary(uniqueKeysWithValues: comics.compactMap { comic -> (String, Data)? in
            guard let id = comic.id?.uuidString, let data = comic.safeCoverImageData else { return nil }
            return (id, data)
        })
        let items = entries.map { entry -> CSSearchableItem in
            let attributes = CSSearchableItemAttributeSet(contentType: .content)
            attributes.title = entry.title
            attributes.displayName = entry.title
            if let series = entry.series, !series.isEmpty {
                attributes.contentDescription = series
                attributes.keywords = [series]
            }
            if entry.pageCount > 0 {
                attributes.pageCount = NSNumber(value: entry.pageCount)
            }
            attributes.thumbnailData = covers[entry.id]
            return CSSearchableItem(uniqueIdentifier: entry.id, domainIdentifier: domain, attributeSet: attributes)
        }
        let index = CSSearchableIndex.default()
        index.deleteSearchableItems(withDomainIdentifiers: [domain]) { _ in
            guard !items.isEmpty else {
                Task { @MainActor in defaults.set(newSignature, forKey: signatureKey) }
                return
            }
            index.indexSearchableItems(items) { error in
                guard error == nil else { return }
                Task { @MainActor in defaults.set(newSignature, forKey: signatureKey) }
            }
        }
        #endif
    }

    /// The comic id carried by a Spotlight result tapped by the user, if this activity is one.
    static func comicID(from activity: NSUserActivity) -> UUID? {
        #if canImport(CoreSpotlight) && !os(tvOS)
        guard activity.activityType == CSSearchableItemActionType,
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String
        else { return nil }
        return UUID(uuidString: identifier)
        #else
        return nil
        #endif
    }
}

/// Carries a comic picked in Spotlight from the app's entry point to the library, which
/// opens it the same way a tap on its cover does (protection gate included).
@MainActor
final class SpotlightOpenRequest: ObservableObject {
    static let shared = SpotlightOpenRequest()
    @Published var comicID: UUID?
}

extension SpotlightIndexer {
    /// `NSUserActivity` type of a tapped Spotlight result (`CSSearchableItemActionType`).
    static let openActivityType = "com.apple.corespotlightitem"
}

/// Keeps the Spotlight index in step with the library and opens the comic a Spotlight result
/// points to. Lives on the library view, which owns both the comics and the way to open one.
struct SpotlightLibrarySync: ViewModifier {
    let comics: [ComicEntity]
    let open: (ComicEntity) -> Void
    @ObservedObject private var request = SpotlightOpenRequest.shared
    @ObservedObject private var pro = ProStore.shared

    func body(content: Content) -> some View {
        content
            .task(id: comics.count) { syncAll() }
            // Bought, refunded or first checked: the widgets follow. `onChange` runs after the new
            // value is in place, unlike a publisher of `status`.
            .onChange(of: pro.isPro) { _, _ in syncAll() }
            // Renames, series changes, progress, protection and the app lock don't change the
            // count: re-check after any save or settings change, debounced (cheap when nothing
            // moved).
            .onReceive(
                NotificationCenter.default.publisher(for: .NSManagedObjectContextDidSave)
                    .merge(with: NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification))
                    .debounce(for: .seconds(2), scheduler: RunLoop.main)
            ) { _ in syncAll() }
            // A comic tapped in Spotlight, a widget or the Top Shelf.
            .onChange(of: request.comicID) { _, _ in openRequested() }
            .onChange(of: comics.count) { _, _ in openRequested() }
            .onAppear { openRequested() }
    }

    /// Spotlight (not on tvOS), and the widgets / Top Shelf snapshot.
    private func syncAll() {
        #if !os(tvOS)
        SpotlightIndexer.sync(comics)
        #endif
        ReadingSnapshotWriter.sync(comics)
    }

    /// Waits for the comic to be in the library (at launch from Spotlight it may not be loaded yet).
    private func openRequested() {
        guard let id = request.comicID, let comic = comics.first(where: { $0.id == id }) else { return }
        request.comicID = nil
        open(comic)
    }
}

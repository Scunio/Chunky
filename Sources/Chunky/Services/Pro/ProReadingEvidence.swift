import Combine
import CoreData
import Foundation

/// Whether this Apple Account had already read something with Chunky before `readBefore`.
enum ProReadingEvidence: Equatable {
    case found
    case none
    /// The library isn't there yet (the store didn't open, or iCloud hasn't delivered it): not
    /// the same as never having read.
    case notLoaded

    /// Reading dated before this day, local time, counts for the early-user status.
    static let readBefore: Date = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(from: DateComponents(year: 2027, month: 1, day: 10)) ?? .distantPast
    }()

    /// A day of the statistics, this device's or another's, with something actually read.
    /// The days are keyed with the user's own calendar, so the limit is too.
    static func statsShowReading(_ stats: ReadingStatsData, before limit: Date = readBefore,
                                 calendar: Calendar = .current) -> Bool {
        let limitKey = ReadingStatsData.key(for: limit, calendar: calendar)
        return stats.days.contains { key, day in key < limitKey && (day.pages > 0 || day.finished > 0) }
    }

    /// A comic of the library last opened before the limit. The sample comics don't count.
    /// `lastReadPage` alone says nothing about when, so it isn't looked at.
    static func libraryShowsReading(in context: NSManagedObjectContext, before limit: Date = readBefore) -> Bool {
        let request = ComicEntity.fetchRequest()
        request.predicate = NSPredicate(
            format: "dateLastOpened != nil AND dateLastOpened < %@"
                + " AND (sourceAccountID != nil OR title == nil OR NOT (title IN %@))",
            limit as NSDate, DemoComics.titles
        )
        request.fetchLimit = 1
        return ((try? context.count(for: request)) ?? 0) > 0
    }
}

/// Where `ProStore` learns what was read.
@MainActor
protocol ProEvidenceSource {
    func readingEvidence() -> ProReadingEvidence
    /// Fires when history may have arrived or changed.
    var changes: AnyPublisher<Void, Never> { get }
}

/// No history at all: the default for tests and previews.
struct NoProEvidence: ProEvidenceSource {
    func readingEvidence() -> ProReadingEvidence { .none }
    var changes: AnyPublisher<Void, Never> { Empty().eraseToAnyPublisher() }
}

/// The part of iCloud's key-value store that the early-user memory uses.
protocol ProCloudFlags: AnyObject {
    func bool(forKey key: String) -> Bool
    func set(_ value: Bool, forKey key: String)
}

extension NSUbiquitousKeyValueStore: ProCloudFlags {}

/// The two facts kept for good, here and in iCloud, so that deleting comics (or `dateLastOpened`
/// being overwritten by a later reading) never takes anything away.
struct ProEarlyUserMemory {
    /// Reading before the limit was seen, whether or not StoreKit had answered.
    static let readingSeenKey = "proReadingSeen"
    /// Early-user status was established.
    static let grantedKey = "proEarlyUser"

    let defaults: UserDefaults
    let cloud: ProCloudFlags?

    var hasSeenReading: Bool { flag(Self.readingSeenKey) }
    var isGranted: Bool { flag(Self.grantedKey) }

    func rememberReading() { set(Self.readingSeenKey) }
    func grant() { set(Self.grantedKey) }

    private func flag(_ key: String) -> Bool {
        defaults.bool(forKey: key) || cloud?.bool(forKey: key) == true
    }

    private func set(_ key: String) {
        if !defaults.bool(forKey: key) { defaults.set(true, forKey: key) }
        if cloud?.bool(forKey: key) == false { cloud?.set(true, forKey: key) }
    }
}

/// The app's history: the statistics (this device and the others, through iCloud) and the
/// library (mirrored through CloudKit).
@MainActor
final class AppReadingEvidence: ProEvidenceSource {
    /// A CloudKit import finished since launch: an empty library is then really empty.
    private var hasImported = false
    private var importObserver: AnyCancellable?

    init() {
        importObserver = NotificationCenter.default
            .publisher(for: NSPersistentCloudKitContainer.eventChangedNotification)
            .compactMap {
                $0.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                    as? NSPersistentCloudKitContainer.Event
            }
            .filter { $0.type == .import && $0.endDate != nil && $0.succeeded }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.hasImported = true }
    }

    func readingEvidence() -> ProReadingEvidence {
        if ProReadingEvidence.statsShowReading(ReadingStats.shared.data) { return .found }
        let persistence = PersistenceController.shared
        guard persistence.loadError == nil else { return .notLoaded }
        let context = persistence.container.viewContext
        if ProReadingEvidence.libraryShowsReading(in: context) { return .found }
        // A reinstall or a new device: the library is empty until iCloud delivers it.
        #if os(tvOS)
        // No iCloud Drive there to ask about: the library itself still comes from CloudKit.
        let expectsCloudLibrary = true
        #else
        let expectsCloudLibrary = FileManager.default.ubiquityIdentityToken != nil
        #endif
        if expectsCloudLibrary, !hasImported,
           (try? context.count(for: ComicEntity.fetchRequest())) == 0 {
            return .notLoaded
        }
        return .none
    }

    var changes: AnyPublisher<Void, Never> {
        let center = NotificationCenter.default
        return ReadingStats.shared.$data.map { _ in () }
            .merge(with:
                center.publisher(for: NSUbiquitousKeyValueStore.didChangeExternallyNotification).map { _ in () },
                center.publisher(for: .NSPersistentStoreRemoteChange).map { _ in () },
                center.publisher(for: NSPersistentCloudKitContainer.eventChangedNotification).map { _ in () })
            // Also lets the values settle: `$data` fires before the property changes.
            .debounce(for: .seconds(1), scheduler: DispatchQueue.main)
            .eraseToAnyPublisher()
    }
}

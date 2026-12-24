import Foundation

/// An online reading list Chunky can update.
enum TrackerID: String, Codable {
    case anilist

    /// The Keychain item of its token (`KeychainStore` is keyed by UUID).
    var keychainID: UUID {
        switch self {
        case .anilist: UUID(uuid: (0x7A, 0x1C, 0x0E, 0x4B, 0x6A, 0x2F, 0x4E, 0x0B,
                                   0x9D, 0x6A, 0x41, 0x4E, 0x49, 0x4C, 0x53, 0x54))
        }
    }
}

/// What a series' progress is counted in.
enum TrackerUnit: String, Codable, CaseIterable, Identifiable {
    case chapters, volumes

    var id: Self { self }
}

/// An entry of the service's catalogue, as the user picks it.
struct TrackerMedia: Identifiable, Equatable {
    let id: Int
    let title: String
    var alternativeTitle: String?
    /// The service's own word: "MANGA", "NOVEL", "ONE_SHOT".
    var format: String?
    var year: Int?
    var chapters: Int?
    var volumes: Int?
    var coverURL: URL?
}

enum TrackerListStatus: String, Codable {
    case current = "CURRENT"
    case planning = "PLANNING"
    case completed = "COMPLETED"
    case dropped = "DROPPED"
    case paused = "PAUSED"
    case repeating = "REPEATING"
}

/// Where the user's list stands for one entry.
struct TrackerEntryState: Equatable {
    var progress = 0
    var progressVolumes = 0
    /// nil: not on the list yet.
    var status: TrackerListStatus?
    /// Totals of the work, unknown while it is still being published.
    var chapters: Int?
    var volumes: Int?

    func total(_ unit: TrackerUnit) -> Int? { unit == .chapters ? chapters : volumes }
}

struct TrackerUpdate: Equatable {
    let unit: TrackerUnit
    let number: Int
    /// nil leaves the status on the list as it is.
    let status: TrackerListStatus?
}

/// Progress only moves forward, and never past the known total.
enum TrackerProgressPolicy {
    static func update(for state: TrackerEntryState, unit: TrackerUnit, number: Int) -> TrackerUpdate? {
        let current = unit == .chapters ? state.progress : state.progressVolumes
        let total = state.total(unit)
        guard number > current else { return nil }
        // Past the total means a wrong match or a misread title: sending the total instead
        // would mark the series completed.
        if let total, number > total { return nil }
        // A re-read stays a re-read.
        let status: TrackerListStatus? = if state.status == .repeating {
            nil
        } else if number == total {
            .completed
        } else if state.status == nil || state.status == .planning {
            .current
        } else {
            nil
        }
        return TrackerUpdate(unit: unit, number: number, status: status)
    }
}

enum TrackerError: Error, Equatable {
    case notSignedIn
    /// The token no longer works: sign in again.
    case expired
    case rateLimited(retryAfter: TimeInterval)
    /// Worth retrying later: no network, service down.
    case temporary
    /// The request will never work (unknown entry, refused value).
    case rejected(String)
}

protocol ReadingTracker: AnyObject {
    func search(_ text: String) async throws -> [TrackerMedia]
    func entryState(mediaID: Int) async throws -> TrackerEntryState
    func save(_ update: TrackerUpdate, mediaID: Int) async throws
}

/// Spaces a service's requests out: one every `interval` at most, and none while it asked to wait.
actor RequestPacer {
    private let interval: TimeInterval
    private let now: () -> Date
    private let sleep: (TimeInterval) async throws -> Void
    private var nextSlot = Date.distantPast

    init(interval: TimeInterval,
         now: @escaping () -> Date = { Date() },
         sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.interval = interval
        self.now = now
        self.sleep = sleep
    }

    /// Returns when the caller may send its request. The slot is taken before waiting, so that
    /// two callers never get the same one.
    func wait() async throws {
        let current = now()
        let slot = max(current, nextSlot)
        nextSlot = slot.addingTimeInterval(interval)
        let delay = slot.timeIntervalSince(current)
        if delay > 0 { try await sleep(delay) }
    }

    /// The service answered `Retry-After`.
    func block(for seconds: TimeInterval) {
        nextSlot = max(nextSlot, now().addingTimeInterval(seconds))
    }
}

import Combine
import Foundation

/// "Lettura in incognito": comics opened while it's on leave no trace of the reading (saved
/// page, "Continua a leggere", statistics, sync, widgets). App-wide and never persisted, so it is
/// off again at the next launch.
@MainActor
final class IncognitoReading: ObservableObject {
    static let shared = IncognitoReading()

    @Published var isOn = false
}

/// What an open reader records about the reading, decided by the incognito value it captured when
/// the comic was opened. Explicit actions (bookmarks, favorites, reading direction) always save,
/// and so does filling in a comic's missing page count: neither is asked here.
struct ProgressRecordingPolicy: Equatable {
    let isIncognito: Bool

    /// Saved page and last-opened date, including the hand-over to a dedup survivor.
    var savesProgress: Bool { !isIncognito }
    /// iCloud, Komga, Kavita and Jellyfin.
    var pushesProgress: Bool { !isIncognito }
    /// Online reading lists (AniList).
    var updatesTrackers: Bool { !isIncognito }
    /// The "page on another device" banner, and undoing stale mirrored rows.
    var followsRemoteProgress: Bool { !isIncognito }
    /// Statistics, both recorded and shown on the end-of-comic card.
    var recordsStats: Bool { !isIncognito }
    /// Reopening this comic at the next launch.
    var remembersOpenComic: Bool { !isIncognito }
    /// The rating prompt after finishing a comic.
    var asksForReview: Bool { !isIncognito }
}

/// What the open reader tells `ReadingStats`: nothing at all in incognito, not even the start of
/// a session (ending one rewrites the file and publishes it).
@MainActor
struct ReadingStatsSession {
    let stats: ReadingStats
    let policy: ProgressRecordingPolicy

    func started(at date: Date = Date()) {
        if policy.recordsStats { stats.sessionStarted(at: date) }
    }

    func pageRead(at date: Date = Date()) {
        if policy.recordsStats { stats.pageRead(at: date) }
    }

    func ended(at date: Date = Date()) {
        if policy.recordsStats { stats.sessionEnded(at: date) }
    }

    func comicFinished(at date: Date = Date()) {
        if policy.recordsStats { stats.comicFinished(at: date) }
    }
}

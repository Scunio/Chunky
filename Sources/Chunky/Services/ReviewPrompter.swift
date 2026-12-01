import Foundation

/// Decides when to ask for an App Store rating. Only after a positive moment (a comic just read
/// to the end), never on the first one, at most once every 120 days and once per app version,
/// and never if the user turned it off in Settings. Everything stays in local `UserDefaults`:
/// nothing leaves the device, and the system's own rate limit still applies on top.
struct ReviewPrompter {
    static let enabledKey = "askForReviews"
    static let finishedCountKey = "reviewPrompt.finishedCount"
    static let lastRequestDateKey = "reviewPrompt.lastRequestDate"
    static let lastRequestVersionKey = "reviewPrompt.lastRequestVersion"

    static let minimumFinishedComics = 2
    static let minimumInterval: TimeInterval = 120 * 24 * 60 * 60

    /// App Store page with the "write a review" sheet open (iOS and macOS).
    static let writeReviewURL = URL(string: "https://apps.apple.com/app/id6800867682?action=write-review")!

    var defaults: UserDefaults = .standard
    var now: () -> Date = Date.init
    var appVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    /// UI tests drive the reader to the last page all the time: a system rating sheet popping
    /// over them would break the run.
    var isSuppressed: Bool = CommandLine.arguments.contains("--uitesting")

    var isEnabled: Bool {
        defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    /// Call when a comic that wasn't finished when opened has just been read to the end.
    /// Returns whether to show the rating request now (and records it if so).
    mutating func comicFinished() -> Bool {
        let finished = defaults.integer(forKey: Self.finishedCountKey) + 1
        defaults.set(finished, forKey: Self.finishedCountKey)

        guard isEnabled, !isSuppressed, finished >= Self.minimumFinishedComics else { return false }
        if let last = defaults.object(forKey: Self.lastRequestDateKey) as? Date,
           now().timeIntervalSince(last) < Self.minimumInterval {
            return false
        }
        if !appVersion.isEmpty, defaults.string(forKey: Self.lastRequestVersionKey) == appVersion {
            return false
        }
        defaults.set(now(), forKey: Self.lastRequestDateKey)
        defaults.set(appVersion, forKey: Self.lastRequestVersionKey)
        return true
    }
}

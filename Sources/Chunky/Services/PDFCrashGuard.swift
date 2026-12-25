import Foundation

/// Counts the attempts to open a file with CoreGraphics that never came back. A file that took
/// the app down twice is refused, so it can't crash it at every library scan. Twice, because
/// being force quit while opening looks the same; per app version, so an update tries again.
enum PDFCrashGuard {
    static let defaultsKey = "pdfOpeningAttempts"
    private static let limit = 2
    private static let lock = NSLock()

    static func entry(for url: URL) -> String? {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return PDFPasswords.account(for: url).map { "\(build) \($0.uuidString)" }
    }

    /// `nil` when the previous attempts on this file never came back.
    static func run<T>(_ url: URL, defaults: UserDefaults = .standard, _ open: () -> T) -> T? {
        guard let entry = entry(for: url) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        var attempts = defaults.dictionary(forKey: defaultsKey) as? [String: Int] ?? [:]
        let before = attempts[entry] ?? 0
        guard before < limit else { return nil }
        attempts[entry] = before + 1
        defaults.set(attempts, forKey: defaultsKey)
        let result = open()
        attempts[entry] = nil
        defaults.set(attempts, forKey: defaultsKey)
        return result
    }
}

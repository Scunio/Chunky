import Foundation

/// Who can read a text EPUB: Chunky Pro on iPhone, iPad and Mac. Apple TV has no WebKit.
enum TextBookAccess: Equatable {
    case allowed, needsPro, unsupported

    static func resolve(platform: ProPlatform, isPro: Bool) -> TextBookAccess {
        if platform == .tvOS { return .unsupported }
        return isPro ? .allowed : .needsPro
    }

    @MainActor static var current: TextBookAccess {
        resolve(platform: .current, isPro: ProStore.shared.isPro)
    }

    /// Why a book can't be downloaded or opened here; nil when it can.
    var error: ComicReadError? {
        switch self {
        case .allowed: nil
        case .needsPro: .textBookNeedsPro
        case .unsupported: .textBookNotOnTV
        }
    }
}

/// Remote files known to be books before being downloaded (Kavita says so: its library type), so
/// that nobody downloads one they can't open. Device-local, like the placeholders they name.
enum TextBookSources {
    static let key = "textBookSources"

    static func insert(_ sourcePath: String, defaults: UserDefaults = .standard) {
        var paths = Set(defaults.stringArray(forKey: key) ?? [])
        if paths.insert(sourcePath).inserted { defaults.set(Array(paths), forKey: key) }
    }

    static func contains(_ sourcePath: String?, defaults: UserDefaults = .standard) -> Bool {
        guard let sourcePath else { return false }
        return defaults.stringArray(forKey: key)?.contains(sourcePath) == true
    }
}

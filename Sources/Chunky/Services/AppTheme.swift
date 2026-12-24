import SwiftUI
#if os(iOS) || os(tvOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Light/dark mode for the whole app (library + reader). "Automatic" follows the system
/// setting; the other two force it regardless of the system.
enum AppColorSchemeMode: String, CaseIterable, Identifiable {
    case automatic
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: AppLocalization.localizedString("Automatica", comment: "Color appearance mode")
        case .light: AppLocalization.localizedString("Chiara", comment: "Color appearance mode")
        case .dark: AppLocalization.localizedString("Scura", comment: "Color appearance mode")
        }
    }

    /// Value to pass to `.preferredColorScheme`: nil lets the system decide.
    var colorScheme: ColorScheme? {
        switch self {
        case .automatic: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// Customizable library colors, persisted as hex strings. A nil/unset value
/// falls back to system colors (automatic Dark/Light Mode).
final class AppTheme: ObservableObject {
    static let shared = AppTheme()

    // `@Published`, not `@AppStorage`: with a dot in the key, `@AppStorage` inside an
    // `ObservableObject` announces a change on every write to `UserDefaults`, whatever the key.
    // The whole library then redrew every couple of seconds, and an open menu jumped back to
    // the top. The keys stay as they are: they hold the colors people already chose.
    @Published var backgroundHex: String = UserDefaults.standard.string(forKey: "theme.backgroundHex") ?? "" {
        didSet { UserDefaults.standard.set(backgroundHex, forKey: "theme.backgroundHex") }
    }
    @Published var textHex: String = UserDefaults.standard.string(forKey: "theme.textHex") ?? "" {
        didSet { UserDefaults.standard.set(textHex, forKey: "theme.textHex") }
    }
    @Published var accentHex: String = UserDefaults.standard.string(forKey: "theme.accentHex") ?? "" {
        didSet { UserDefaults.standard.set(accentHex, forKey: "theme.accentHex") }
    }
    @Published var pageTintHex: String = UserDefaults.standard.string(forKey: "theme.pageTintHex") ?? "" {
        didSet { UserDefaults.standard.set(pageTintHex, forKey: "theme.pageTintHex") }
    }
    @Published var pageTintOpacity: Double = UserDefaults.standard.object(forKey: "theme.pageTintOpacity") as? Double ?? 0.25 {
        didSet { UserDefaults.standard.set(pageTintOpacity, forKey: "theme.pageTintOpacity") }
    }
    @Published var colorSchemeModeRawValue: String = UserDefaults.standard.string(forKey: "theme.colorSchemeMode")
        ?? AppColorSchemeMode.automatic.rawValue {
        didSet { UserDefaults.standard.set(colorSchemeModeRawValue, forKey: "theme.colorSchemeMode") }
    }

    var background: Color? { Color(hex: backgroundHex) }
    var text: Color? { Color(hex: textHex) }
    var accent: Color? { Color(hex: accentHex) }
    var pageTint: Color? { Color(hex: pageTintHex) }

    /// A dimmer variant of `text`, for secondary/metadata labels (row counts, subtitles) —
    /// use this instead of the system `.secondary` wherever `text` is also in play. `.secondary`
    /// is computed from `colorSchemeMode`, not from this custom palette, so a light custom
    /// `background`/`text` combined with `colorSchemeMode = .dark` (a real, reachable
    /// combination — confirmed live) makes `.secondary` render near-invisible: a light gray
    /// meant for a dark background, sitting on the light custom one instead. Falls back to nil
    /// (inherit the system `.secondary`) when there's no custom text color to dim in the first
    /// place, so the automatic/system-palette case is unaffected.
    var secondaryText: Color? { text?.opacity(0.6) }

    var colorSchemeMode: AppColorSchemeMode {
        get { AppColorSchemeMode(rawValue: colorSchemeModeRawValue) ?? .automatic }
        set { colorSchemeModeRawValue = newValue.rawValue }
    }

    func reset() {
        backgroundHex = ""
        textHex = ""
        accentHex = ""
    }
}

extension Color {
    init?(hex: String) {
        var trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("#") { trimmed.removeFirst() }
        guard trimmed.count == 6, let value = UInt64(trimmed, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255
        let g = Double((value >> 8) & 0xFF) / 255
        let b = Double(value & 0xFF) / 255
        self = Color(red: r, green: g, blue: b)
    }

    /// Approximate hex representation, used to save the color chosen from a ColorPicker.
    var hexString: String {
        #if os(iOS) || os(tvOS)
        let components = UIColor(self).cgColor.components ?? [0, 0, 0]
        #elseif os(macOS)
        let components = NSColor(self).usingColorSpace(.deviceRGB)?.cgColor.components ?? [0, 0, 0]
        #endif
        let r = Int((components.isEmpty ? 0 : components[0]) * 255)
        let g = Int((components.count > 1 ? components[1] : 0) * 255)
        let b = Int((components.count > 2 ? components[2] : 0) * 255)
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}

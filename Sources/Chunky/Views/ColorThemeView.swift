import SwiftUI
#if os(iOS) || os(tvOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

enum PageBackground: String, CaseIterable, Identifiable {
    case automatic
    /// Pure #000: on OLED screens the area around the page is switched off.
    case black
    /// Softer than pure black for reading in a lit room.
    case darkGray
    case sepia
    case white

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: AppLocalization.localizedString("Automatico", comment: "Page background mode")
        case .black: AppLocalization.localizedString("Nero", comment: "Page background mode")
        case .darkGray: AppLocalization.localizedString("Grigio scuro", comment: "Page background mode")
        case .sepia: AppLocalization.localizedString("Seppia", comment: "Page background mode")
        case .white: AppLocalization.localizedString("Bianco", comment: "Page background mode")
        }
    }

    /// The color behind the pages; `systemIsDark` resolves "Automatico".
    func color(systemIsDark: Bool) -> Color {
        switch self {
        case .black: .black
        case .darkGray: Color(red: 0x2C / 255, green: 0x2C / 255, blue: 0x2E / 255)
        case .sepia: Color(red: 0xF4 / 255, green: 0xEC / 255, blue: 0xD8 / 255)
        case .white: .white
        case .automatic: systemIsDark ? .black : .white
        }
    }

    /// Whether the reader chrome over this background needs light text and icons.
    func isDark(systemIsDark: Bool) -> Bool {
        switch self {
        case .black, .darkGray: true
        case .sepia, .white: false
        case .automatic: systemIsDark
        }
    }
}

struct ColorThemeView: View {
    @ObservedObject private var theme = AppTheme.shared
    @AppStorage("pageBackground") private var pageBackgroundRawValue = PageBackground.black.rawValue

    private var pageBackground: Binding<PageBackground> {
        Binding(
            get: { PageBackground(rawValue: pageBackgroundRawValue) ?? .black },
            set: { pageBackgroundRawValue = $0.rawValue }
        )
    }

    var body: some View {
        #if os(tvOS)
        // `.navigationTitle` on tvOS renders as an overlay pinned to a fixed screen position,
        // not a sticky header that pushes content down — a `Form` this long scrolls its
        // sections right through it. `TVPanel` puts the title in the layout instead, so it
        // never overlaps.
        TVPanel(title: "Aspetto") {
            EmptyView()
        } content: {
            formContent
        }
        #else
        formContent
            .navigationTitle("Colori")
            #if os(macOS)
            .formStyle(.grouped)
            #endif
        #endif
    }

    private var tintSectionTitle: LocalizedStringKey {
        #if os(tvOS)
        "Tinta pagina (lettore)"
        #else
        "Tint pagina (lettore)"
        #endif
    }

    private var formContent: some View {
        Form {
            Section(
                header: Text("Modalità"),
                footer: Text("\"Automatica\" segue la modalità chiara/scura del sistema. Chiara/Scura la forzano in tutta l'app, libreria inclusa, indipendentemente dal sistema.")
            ) {
                Picker("Modalità", selection: Binding(
                    get: { theme.colorSchemeMode },
                    set: { theme.colorSchemeMode = $0 }
                )) {
                    ForEach(AppColorSchemeMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            // `ColorPicker`/`Slider` don't exist on tvOS — free-form colors there are a fixed
            // list of presets instead (selectable with the remote), continuous pickers stay
            // iOS/macOS only.
            #if os(tvOS)
            Section(footer: Text("Personalizza i colori della libreria. \"Predefinito\" segue la modalità chiara/scura di sistema.")) {
                themePresetButton(name: "Predefinito", backgroundHex: "", textHex: "", accentHex: "")
                themePresetButton(name: "Seppia", backgroundHex: "#F4ECD8", textHex: "#3B2F1E", accentHex: "#8B5E34")
                themePresetButton(name: "Notte", backgroundHex: "#0A1A2F", textHex: "#E8EEF7", accentHex: "#4C8DFF")
            }
            #else
            Section(footer: Text("Personalizza i colori della libreria. La freccia accanto a un colore lo riporta a quello di sistema, che segue la modalità chiara/scura.")) {
                // Each row has a different fallback color when it hasn't been customized yet
                // (empty hex = "Automatic"): showing them all as .primary made them identical
                // and black, indistinguishable from one another despite representing different things.
                colorRow(title: "Sfondo", hex: $theme.backgroundHex, defaultColor: systemBackgroundColor)
                colorRow(title: "Testo", hex: $theme.textHex, defaultColor: .primary)
                colorRow(title: "Colore evidenziazione", hex: $theme.accentHex, defaultColor: .accentColor)
            }
            #endif

            #if os(tvOS)
            TVOptionPickerSection(
                title: Text("Sfondo pagina"),
                footer: Text("Lo sfondo dietro le pagine nel lettore. \"Automatico\" segue la modalità chiara/scura di sistema."),
                selection: pageBackground,
                options: Array(PageBackground.allCases)
            ) { Text($0.label) }
            #else
            Section(
                header: Text("Lettura"),
                footer: Text("Lo sfondo dietro le pagine nel lettore. \"Nero\" è nero puro: sugli schermi OLED la zona intorno alla pagina resta spenta. \"Automatico\" segue la modalità chiara/scura di sistema.")
            ) {
                Picker("Sfondo pagina", selection: pageBackground) {
                    ForEach(PageBackground.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
            }
            #endif

            Section(
                header: Text(tintSectionTitle),
                footer: Text("Sovrappone una leggera tinta alle pagine mentre leggi: utile per correggere pagine ingiallite o per una modalità notte più riposante.")
            ) {
                #if !os(tvOS)
                colorRow(title: "Colore", hex: $theme.pageTintHex, defaultColor: .white)
                if !theme.pageTintHex.isEmpty {
                    HStack {
                        Text("Intensità")
                        Slider(value: $theme.pageTintOpacity, in: 0...0.6)
                    }
                }
                #endif
                HStack(spacing: tvOSTintButtonSpacing) {
                    tintPresetButton(name: "Nessuno", hex: "")
                    tintPresetButton(name: "Seppia", hex: "#704214", opacity: 0.18)
                    tintPresetButton(name: "Notte", hex: "#0A1A2F", opacity: 0.35)
                }
                #if os(tvOS)
                // With 3 buttons packed into one Form row, the List's own default row
                // background (sized to the whole row) sat behind each button's own
                // `.buttonStyle(.card)` fill — visible as two overlapping rounded shapes on
                // whichever button had focus (confirmed live from a screenshot, same nested-
                // shape family already documented for the reader header, different root cause:
                // a row-level default background instead of a background we added ourselves).
                // Every other `.card` row in this screen is one button per row, where the row
                // and the button coincide, so this doesn't show there.
                .listRowBackground(Color.clear)
                #endif
            }

            Section {
                Button("Ripristina automatico", action: theme.reset)
            }
        }
    }

    #if os(tvOS)
    private func themePresetButton(name: LocalizedStringKey, backgroundHex: String, textHex: String, accentHex: String) -> some View {
        let isActive = theme.backgroundHex.caseInsensitiveCompare(backgroundHex) == .orderedSame
            && theme.textHex.caseInsensitiveCompare(textHex) == .orderedSame
            && theme.accentHex.caseInsensitiveCompare(accentHex) == .orderedSame
        return Button(action: {
            theme.backgroundHex = backgroundHex
            theme.textHex = textHex
            theme.accentHex = accentHex
        }) {
            // Which preset is applied was only visible by inference (the screen's colors): a
            // checkmark says it outright, like a system single-choice list.
            HStack {
                Text(name)
                Spacer()
                if isActive {
                    // Hidden from accessibility: the `.isSelected` trait carries the state, and
                    // the symbol's name would otherwise be folded into the button's label.
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
    #endif

    /// tvOS's focus halo is sized by the system, not by this button's own padding/background —
    /// with `PlainButtonStyle()` it still draws a halo that ignores this row's tight spacing and
    /// overlaps the neighboring buttons. `.card` sizes its focus effect from the button's real
    /// bounds instead, so the row needs the matching wider gap `.card` expects between buttons.
    private var tvOSTintButtonSpacing: CGFloat {
        #if os(tvOS)
        40
        #else
        12
        #endif
    }

    private func tintPresetButton(name: LocalizedStringKey, hex: String, opacity: Double = 0.25) -> some View {
        Button(action: {
            theme.pageTintHex = hex
            theme.pageTintOpacity = opacity
        }) {
            #if os(tvOS)
            // Caption-sized pills were hard to read and hit from the couch, and nothing said
            // which tint was on: body text, real padding, and a checkmark on the active one.
            HStack(spacing: 10) {
                if theme.pageTintHex.caseInsensitiveCompare(hex) == .orderedSame {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .accessibilityHidden(true)
                }
                Text(name)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
            #else
            Text(name)
                .font(.caption)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.secondary.opacity(0.15))
                .cornerRadius(8)
            #endif
        }
        #if os(tvOS)
        .accessibilityAddTraits(theme.pageTintHex.caseInsensitiveCompare(hex) == .orderedSame ? .isSelected : [])
        #endif
        #if os(tvOS)
        .buttonStyle(.card)
        #else
        .buttonStyle(PlainButtonStyle())
        #endif
    }

    #if !os(tvOS)
    private func colorRow(title: LocalizedStringKey, hex: Binding<String>, defaultColor: Color) -> some View {
        let binding = Binding<Color>(
            get: { Color(hex: hex.wrappedValue) ?? defaultColor },
            set: { hex.wrappedValue = $0.hexString }
        )
        return HStack {
            ColorPicker(title, selection: binding)
            if !hex.wrappedValue.isEmpty {
                Button(action: { hex.wrappedValue = "" }) {
                    Image(systemName: "arrow.uturn.backward.circle")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
    }

    /// System color for the background, as a fallback when "Background" hasn't been customized yet
    /// (empty hex = "Automatic"). It's not the same `.primary` used for "Text": showing the
    /// same value for rows that represent different things is what made them indistinguishable.
    private var systemBackgroundColor: Color {
        #if os(iOS)
        Color(UIColor.systemBackground)
        #else
        Color(NSColor.windowBackgroundColor)
        #endif
    }
    #endif
}

#Preview {
    ColorThemeView()
}

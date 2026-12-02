import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// "Aspetto": only what changes the open page right away (brightness, background, zoom), one
/// tap from the reader (like "Aa" in Books). Set-once choices like the edge taps live in
/// Settings › Controlli. A real list with navigation — not a dropdown Menu, which on this target fails
/// to push the NavigationLinks inside it. Everything else is in "Tutte le impostazioni".
struct ToolsPanelView: View {
    /// The open comic: its own layout choices (`ComicReaderOverrides`) are shown and reset here.
    var comicID: UUID?
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var overrides = ComicReaderOverrides.shared
    @AppStorage("doublePageCoverAlone") private var defaultCoverAlone = true
    @State private var brightness: Double = ToolsPanelView.currentBrightness()
    @AppStorage("pageBackground") private var pageBackgroundRawValue = PageBackground.black.rawValue
    @AppStorage("singlePageZoomMode") private var singlePageZoomMode = PageZoomMode.fitPage
    @AppStorage(ZoomLock.enabledKey) private var isZoomLockEnabled = false
    @AppStorage(EdgeTapBehavior.sharedActionKey) private var isTapToPanEnabled = false
    @AppStorage(EdgeTapBehavior.goesBackKey) private var tapEdgesGoBack = false

    private var pageBackground: Binding<PageBackground> {
        Binding(
            get: { PageBackground(rawValue: pageBackgroundRawValue) ?? .black },
            set: { pageBackgroundRawValue = $0.rawValue }
        )
    }

    private func coverAloneChoice(_ comicID: UUID) -> Binding<Bool?> {
        Binding(
            get: { overrides.override(for: comicID).coverAlone },
            set: { value in overrides.update(comicID) { $0.coverAlone = value } }  // nil = follows Settings
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                #if os(iOS)
                Section("Luminosità") {
                    HStack {
                        Image(systemName: "sun.min")
                            .foregroundColor(.secondary)
                        Slider(value: $brightness, in: 0...1)
                            .onChange(of: brightness) { UIScreen.current?.brightness = CGFloat(brightness) }
                        Image(systemName: "sun.max.fill")
                            .foregroundColor(.secondary)
                    }
                }
                #endif

                Section("Pagina") {
                    Picker("Sfondo", selection: pageBackground) {
                        ForEach(PageBackground.allCases) { Text($0.label).tag($0) }
                    }
                }

                #if os(iOS)
                // How the page is fitted: chosen while reading, like the zoom lock next to it.
                Section("Zoom") {
                    Picker("Pagine singole", selection: $singlePageZoomMode) {
                        ForEach(PageZoomMode.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Mantieni lo zoom", isOn: $isZoomLockEnabled)
                }

                // Within reach while reading (switching hands, one-handed): the same choice as
                // Settings › Controlli.
                Section("Navigazione") {
                    Picker("Tocco sui bordi", selection: EdgeTapBehavior.binding(sharedAction: $isTapToPanEnabled, goesBack: $tapEdgesGoBack)) {
                        ForEach(EdgeTapBehavior.allCases) { Text($0.label).tag($0) }
                    }
                }
                #endif

                if let comicID {
                    Section {
                        Picker("Copertina", selection: coverAloneChoice(comicID)) {
                            // Text(cond ? "a" : "b") would be a String and skip localization: two distinct Texts.
                            (defaultCoverAlone ? Text("Predefinita (da sola)") : Text("Predefinita (affiancata)")).tag(Bool?.none)
                            Text("Da sola").tag(Bool?.some(true))
                            Text("Affiancata alla pagina 2").tag(Bool?.some(false))
                        }
                        #if os(iOS)
                        .pickerStyle(.menu)
                        #endif
                        if !overrides.override(for: comicID).isEmpty {
                            Button("Usa le impostazioni predefinite") { overrides.reset(comicID) }
                        }
                    } header: {
                        Text("Questo fumetto")
                    } footer: {
                        Text("Layout, modalità e copertina scelti nel lettore valgono solo per questo fumetto.")
                    }
                }

                Section {
                    // Straight to the reading settings: what someone here is looking for.
                    NavigationLink(destination: SettingsView(page: .reading)) {
                        Label("Impostazioni di lettura", systemImage: "gearshape")
                    }
                }
            }
            .navigationTitle("Aspetto")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #elseif os(macOS)
            // Come Impostazioni: senza stile esplicito un Form su macOS resta piatto,
            // diverso dal grouped della pagina Impostazioni.
            .formStyle(.grouped)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    SheetCloseButton { dismiss() }
                }
            }
        }
        // Half height on iPhone: the page stays visible above, so a change is seen at once.
        #if os(iOS)
        .presentationDetents([.medium, .large])
        // A solid enough backdrop to read over a bright page, which stays visible above.
        .presentationBackground(.regularMaterial)
        #endif
        .sheetSized()
    }

    /// Shared with Settings and the Mac Help menu (`ChunkyCommands`).
    static func sendFeedbackEmail() {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = "support@scunio.com"
        components.queryItems = [URLQueryItem(name: "subject", value: "Chunky – Feedback")]
        guard let url = components.url else { return }
        #if os(iOS)
        UIApplication.shared.open(url)
        #elseif os(macOS)
        NSWorkspace.shared.open(url)
        #endif
    }

    private static func currentBrightness() -> Double {
        #if os(iOS)
        Double(UIScreen.current?.brightness ?? 1)
        #else
        1
        #endif
    }
}

#Preview {
    ToolsPanelView()
}

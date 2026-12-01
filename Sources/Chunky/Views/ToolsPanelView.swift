import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// "Aspetto": how the page looks and behaves while reading, one tap from the reader (like
/// "Aa" in Books). A real list with navigation — not a dropdown Menu, which on this target fails
/// to push the NavigationLinks inside it. Everything else is in "Tutte le impostazioni".
struct ToolsPanelView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var brightness: Double = ToolsPanelView.currentBrightness()
    @AppStorage(EdgeTapBehavior.sharedActionKey) private var isTapToPanEnabled = false
    @AppStorage(EdgeTapBehavior.goesBackKey) private var tapEdgesGoBack = false
    @AppStorage("pageBackground") private var pageBackgroundRawValue = PageBackground.black.rawValue
    @AppStorage(ZoomLock.enabledKey) private var isZoomLockEnabled = false

    private var pageBackground: Binding<PageBackground> {
        Binding(
            get: { PageBackground(rawValue: pageBackgroundRawValue) ?? .black },
            set: { pageBackgroundRawValue = $0.rawValue }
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
                    #if os(iOS)
                    Toggle("Mantieni lo zoom", isOn: $isZoomLockEnabled)
                    #endif
                }

                #if os(iOS)
                // Here as well as in Settings: how the edges should turn depends on how the
                // phone is held right now.
                Section(footer: Text("Avanti e indietro seguono il verso di lettura, anche nei manga.")) {
                    Picker("Tocco sui bordi", selection: EdgeTapBehavior.binding(sharedAction: $isTapToPanEnabled, goesBack: $tapEdgesGoBack)) {
                        ForEach(EdgeTapBehavior.allCases) { Text($0.label).tag($0) }
                    }
                }
                #endif

                Section {
                    NavigationLink(destination: SettingsView()) {
                        Label("Tutte le impostazioni", systemImage: "gearshape")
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
                    Button("Fatto") { dismiss() }
                        #if !os(tvOS)
                        .keyboardShortcut(.cancelAction)
                        #endif
                }
            }
        }
        // Half height on iPhone: the page stays visible above, so a change is seen at once.
        #if os(iOS)
        .presentationDetents([.medium, .large])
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

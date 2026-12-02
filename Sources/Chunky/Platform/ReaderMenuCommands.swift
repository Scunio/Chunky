#if os(macOS)
import SwiftUI

/// "Lettura" menu: the open comic's layout, direction and cover, plus the page background and
/// zoom defaults. Greyed out unless a reader window has focus (same as "Libreria").
struct ReaderMenuCommands: Commands {
    @FocusedValue(\.readerAppearance) private var appearance: ReaderAppearanceActions?
    @FocusedValue(\.readerActions) private var readerActions: ReaderCommandActions?
    @AppStorage("pageBackground") private var pageBackgroundRawValue = PageBackground.black.rawValue
    @AppStorage("singlePageZoomMode") private var singlePageZoomMode = PageZoomMode.fitPage
    @AppStorage("doublePageZoomMode") private var doublePageZoomMode = PageZoomMode.fitPage

    private var pageBackground: Binding<PageBackground> {
        Binding(
            get: { PageBackground(rawValue: pageBackgroundRawValue) ?? .black },
            set: { pageBackgroundRawValue = $0.rawValue }
        )
    }

    var body: some Commands {
        CommandMenu("Lettura") {
            // The reader's toolbar actions also live here: with a customizable toolbar they can be
            // hidden, and a menu item (with its shortcut) is what's always there.
            Group {
                Button("Info fumetto") { readerActions?.showInfo() }
                    .keyboardShortcut("i", modifiers: .command)
                Button(readerActions?.isBookmarked == true ? "Rimuovi segnalibro" : "Aggiungi segnalibro") {
                    readerActions?.toggleBookmark()
                }
                .keyboardShortcut("d", modifiers: .command)
                Button("Ritaglia e condividi") { readerActions?.cropAndShare() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                Button("Traduci pagina") { readerActions?.translate() }
                    .disabled(readerActions?.canTranslate != true)
            }
            .disabled(readerActions == nil)

            // Always present, greyed out without a reader window (like "Libreria").
            let actions = appearance ?? .placeholder
            Group {
                Picker("Pagine", selection: actions.layout) {
                    ForEach(PageLayoutChoice.allCases) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
                .pickerStyle(.inline)
                .disabled(appearance == nil)
                Toggle("Lettura manga", isOn: actions.isRightToLeft)
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                Button("Cambia layout pagine") { actions.cycleLayout() }
                    .keyboardShortcut("d", modifiers: [.command, .option])
            }
            .disabled(appearance == nil)

            Divider()

            Picker("Sfondo pagina", selection: pageBackground) {
                ForEach(PageBackground.allCases) { Text($0.label).tag($0) }
            }
            Menu("Zoom") {
                Picker("Pagine singole", selection: $singlePageZoomMode) {
                    ForEach(PageZoomMode.allCases) { Text($0.label).tag($0) }
                }
                Picker("Pagine doppie", selection: $doublePageZoomMode) {
                    ForEach(PageZoomMode.allCases) { Text($0.label).tag($0) }
                }
            }

            Divider()

            Group {
                ReaderCoverPicker(actions: actions)
                    .disabled(appearance == nil)
                if actions.hasOverrides {
                    Button("Usa le impostazioni predefinite", action: actions.resetOverrides)
                }
            }
            .disabled(appearance == nil)
        }
    }
}
#endif

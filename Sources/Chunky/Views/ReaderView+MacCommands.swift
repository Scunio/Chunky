import SwiftUI

#if os(macOS)
extension ReaderContentView {
    /// What the "Lettura" menu and the "Aspetto" popover drive, built from the reader's live
    /// state on every pass (a stored binding could go stale inside a focused value).
    var macReaderAppearanceActions: ReaderAppearanceActions {
        ReaderAppearanceActions(
            layout: pageLayoutChoice,
            isDoublePageAllowed: isDoublePageAllowed,
            isRightToLeft: Binding(
                get: { comic.readingDirection == .rightToLeft },
                set: { newValue in
                    if newValue != (comic.readingDirection == .rightToLeft) { toggleReadingDirection() }
                }
            ),
            coverAlone: coverAloneChoice,
            defaultCoverAlone: defaultCoverAlone,
            hasOverrides: !readerOverrides.override(for: comic.id).isEmpty,
            resetOverrides: { readerOverrides.reset(comic.id) },
            cycleLayout: { cyclePageLayoutMode() }
        )
    }
}

/// The choices shared by the "Lettura" menu and the popover: a layout picker that disables
/// "Doppia pagina" when the window is too narrow for it.
struct ReaderLayoutPicker: View {
    let actions: ReaderAppearanceActions
    var title: LocalizedStringKey = "Pagine"

    var body: some View {
        Picker(title, selection: actions.layout) {
            ForEach(PageLayoutChoice.allCases) { choice in
                Text(choice.label)
                    .tag(choice)
                    .selectionDisabled(choice == .double && !actions.isDoublePageAllowed)
            }
        }
    }
}

struct ReaderCoverPicker: View {
    let actions: ReaderAppearanceActions

    var body: some View {
        Picker("Copertina", selection: actions.coverAlone) {
            (actions.defaultCoverAlone ? Text("Predefinita (da sola)") : Text("Predefinita (affiancata)")).tag(Bool?.none)
            Text("Da sola").tag(Bool?.some(true))
            Text("Affiancata alla pagina 2").tag(Bool?.some(false))
        }
    }
}

/// "Aspetto" popover in the reader's toolbar: the same choices as the "Lettura" menu.
struct MacReaderAppearancePopover: View {
    let actions: ReaderAppearanceActions
    @Environment(\.openWindow) private var openWindow
    @AppStorage("pageBackground") private var pageBackgroundRawValue = PageBackground.black.rawValue
    @AppStorage("singlePageZoomMode") private var singlePageZoomMode = PageZoomMode.fitPage
    @AppStorage("doublePageZoomMode") private var doublePageZoomMode = PageZoomMode.fitPage

    private var pageBackground: Binding<PageBackground> {
        Binding(
            get: { PageBackground(rawValue: pageBackgroundRawValue) ?? .black },
            set: { pageBackgroundRawValue = $0.rawValue }
        )
    }

    var body: some View {
        Form {
            Section("Pagina") {
                ReaderLayoutPicker(actions: actions)
                Picker("Sfondo", selection: pageBackground) {
                    ForEach(PageBackground.allCases) { Text($0.label).tag($0) }
                }
            }
            Section("Zoom") {
                Picker("Pagine singole", selection: $singlePageZoomMode) {
                    ForEach(PageZoomMode.allCases) { Text($0.label).tag($0) }
                }
                Picker("Pagine doppie", selection: $doublePageZoomMode) {
                    ForEach(PageZoomMode.allCases) { Text($0.label).tag($0) }
                }
            }
            Section("Direzione") {
                Toggle("Lettura manga", isOn: actions.isRightToLeft)
            }
            Section {
                ReaderCoverPicker(actions: actions)
                if actions.hasOverrides {
                    Button("Usa le impostazioni predefinite", action: actions.resetOverrides)
                }
            } header: {
                Text("Questo fumetto")
            } footer: {
                Text("Layout, modalità e copertina scelti nel lettore valgono solo per questo fumetto.")
            }
            Section {
                Button("Impostazioni di lettura") { openWindow(id: "settings") }
            }
        }
        .formStyle(.grouped)
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
    }
}
#endif

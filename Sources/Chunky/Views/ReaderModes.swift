import SwiftUI

#if os(iOS)
/// How the comic is read: page by page, one panel at a time, or as one vertical strip.
/// One choice instead of two switches that excluded each other without saying so.
enum ReaderMode: String, CaseIterable, Identifiable {
    case pages
    case panels
    case vertical

    var id: Self { self }

    var label: LocalizedStringKey {
        switch self {
        case .pages: "Pagine"
        case .panels: "Vignette"
        case .vertical: "Verticale"
        }
    }

    var systemImage: String {
        switch self {
        case .pages: "book.pages"
        case .panels: "rectangle.split.2x2"
        case .vertical: "arrow.up.and.down.text.horizontal"
        }
    }
}

extension ReaderContentView {
    /// Panels is for this reading session; vertical scrolling is remembered (as before).
    var readerMode: Binding<ReaderMode> {
        Binding(
            get: {
                if isPanelReadingEnabled { return .panels }
                return isVerticalScrollEnabled ? .vertical : .pages
            },
            set: { mode in
                isPanelReadingEnabled = mode == .panels
                if mode != .panels { isVerticalScrollEnabled = mode == .vertical }
            }
        )
    }

    /// A submenu in the ⋯ menu, an icon menu in the iPad header.
    var readerModePicker: some View {
        Picker(selection: readerMode) {
            ForEach(ReaderMode.allCases) { mode in
                Label(mode.label, systemImage: mode.systemImage).tag(mode)
            }
        } label: {
            Label("Modalità", systemImage: readerMode.wrappedValue.systemImage)
        }
        .pickerStyle(.menu)
    }

    var readerModeMenuButton: some View {
        Menu {
            Picker("Modalità", selection: readerMode) {
                ForEach(ReaderMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.inline)
            // As in the iPhone ⋯ menu: on iPad it was reachable only from the Info sheet.
            Toggle(isOn: mangaReadingBinding) {
                Label("Lettura manga", systemImage: "arrow.left")
            }
        } label: {
            Image(systemName: readerMode.wrappedValue.systemImage)
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel(Text("Modalità"))
    }

    /// The bookmark on the page, next to ⋯ on iPhone (as in Books); the list stays in ⋯.
    var bookmarkToggleButton: some View {
        Button(action: toggleBookmark) {
            Image(systemName: isCurrentPageBookmarked ? "bookmark.fill" : "bookmark")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(isCurrentPageBookmarked ? "Rimuovi segnalibro" : "Aggiungi segnalibro"))
    }

    var appearanceButtonLabel: some View {
        Label("Aspetto", systemImage: "circle.lefthalf.filled")
    }
}
#endif

#if os(iOS)
/// The arrows at the page edges showing which way a tap turns: a hint, not permanent chrome.
/// Shown the first few times the controls appear, and again after the edge setting changes;
/// after that they'd only clutter the page.
struct EdgeTapHint: View {
    let behavior: EdgeTapBehavior
    let sharedMovesLeft: Bool
    let color: Color

    static let showings = 3
    @AppStorage("edgeHintRemaining") private var remaining = EdgeTapHint.showings
    @AppStorage("edgeHintBehavior") private var hintedBehavior = ""
    @State private var isShown = false

    var body: some View {
        HStack {
            Image(systemName: behavior.sharedAction && !sharedMovesLeft ? "arrowtriangle.right" : "arrowtriangle.left")
            Spacer()
            Image(systemName: behavior.sharedAction && sharedMovesLeft ? "arrowtriangle.left" : "arrowtriangle.right")
        }
        .font(.title2)
        .foregroundColor(color.opacity(0.35))
        .padding(.horizontal, 14)
        .opacity(isShown ? 1 : 0)
        .allowsHitTesting(false)
        .onAppear {
            if hintedBehavior != behavior.rawValue {
                hintedBehavior = behavior.rawValue
                remaining = Self.showings
            }
            isShown = remaining > 0
        }
        .onDisappear {
            if isShown { remaining = max(remaining - 1, 0) }
        }
        .onChange(of: behavior) { _, newValue in
            // Changed from the Aspetto panel while reading: show the new arrows right away.
            hintedBehavior = newValue.rawValue
            remaining = Self.showings
            isShown = true
        }
    }
}
#endif

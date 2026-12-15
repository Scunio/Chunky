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
        Menu {
            readerModeButtons
        } label: {
            Label("Modalità", systemImage: readerMode.wrappedValue.systemImage)
        }
    }

    private var readerModeButtons: some View {
        ReaderModeMenuButtons(
            panelReading: panelReading,
            overrides: readerOverrides,
            current: { readerMode.wrappedValue },
            select: { readerMode.wrappedValue = $0 }
        )
    }

    var readerModeMenuButton: some View {
        Menu {
            readerModeButtons
            Divider()
            // As in the iPhone ⋯ menu: on iPad it was reachable only from the Info sheet.
            readerDirectionButton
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
/// The arrows at the page edges showing which way a tap turns. Shown with the controls, every time
/// (they fade in and out with them), on a small material disc so they read on light, dark and sepia pages.
/// Not `glassEffect`: a glass disc here made the reader's root keep the previous orientation's size after
/// the first rotation (iPad, iOS 26+), leaving it cut off with the library showing through.
struct EdgeTapHint: View {
    let behavior: EdgeTapBehavior
    let sharedMovesLeft: Bool
    let rightToLeft: Bool
    let color: Color
    let isDarkChrome: Bool

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            // Same widths as the real zones (`PageTapZoneGeometry`), so each arrow sits inside its zone.
            let leftZone = behavior.sharedAction ? PageTapZoneGeometry.unifiedSideWidth(for: width)
                : (rightToLeft ? PageTapZoneGeometry.forwardSideWidth(for: width) : PageTapZoneGeometry.backSideWidth(for: width))
            let rightZone = behavior.sharedAction ? PageTapZoneGeometry.unifiedSideWidth(for: width)
                : (rightToLeft ? PageTapZoneGeometry.backSideWidth(for: width) : PageTapZoneGeometry.forwardSideWidth(for: width))
            HStack(spacing: 0) {
                arrow(behavior.sharedAction && !sharedMovesLeft ? "chevron.right" : "chevron.left").frame(width: leftZone)
                Spacer(minLength: 0)
                arrow(behavior.sharedAction && sharedMovesLeft ? "chevron.left" : "chevron.right").frame(width: rightZone)
            }
            .frame(maxHeight: .infinity)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)   // the zones carry their own VoiceOver labels (`PageTapZones`)
        .transition(.opacity)
    }

    private func arrow(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 34, height: 34)
            .background(Circle().fill(.ultraThinMaterial))
            .environment(\.colorScheme, isDarkChrome ? .dark : .light)
    }
}
#endif

/// Panel reading is for this reading session only. An object rather than `@State` so the mode menu
/// can observe it (see `ReaderModeMenuButtons`).
final class PanelReadingState: ObservableObject {
    @Published var isEnabled = false
}

#if os(iOS)
/// The mode entries of the reader's menus, the current one ticked. A menu keeps the items it was
/// built with, so a `Picker` bound by the parent kept ticking "Pagine" after choosing "Vignette":
/// choosing "Pagine" then did nothing and the reader stayed in panel mode, where there is no
/// zoom. This view observes the state itself, so its entries (and the tick) follow it.
struct ReaderModeMenuButtons: View {
    @ObservedObject var panelReading: PanelReadingState
    @ObservedObject var overrides: ComicReaderOverrides
    let current: () -> ReaderMode
    let select: (ReaderMode) -> Void

    var body: some View {
        let mode = current()
        ForEach(ReaderMode.allCases) { entry in
            Button {
                select(entry)
            } label: {
                Label(entry.label, systemImage: mode == entry ? "checkmark" : entry.systemImage)
            }
        }
    }
}
#endif

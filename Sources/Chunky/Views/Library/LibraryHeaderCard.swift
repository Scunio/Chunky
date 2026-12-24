import SwiftUI

#if os(iOS)
/// The card at the top of the library, in the style chosen with a long press on it (or in
/// Settings › Libreria). Each style lives in its own file; this picks one and falls back to the
/// classic card when a style has nothing to show.
struct LibraryHeaderCard: View {
    /// The comics as the library shows them now.
    let comics: [ComicEntity]
    /// Comics in progress across the whole library: "Vedi tutti" when there are more.
    let otherCount: Int
    let onOpen: (ComicEntity) -> Void
    let onShowAll: () -> Void
    @AppStorage(LibraryHeaderCardStyle.storageKey) private var styleRaw = LibraryHeaderCardStyle.classic.rawValue

    @ObservedObject private var pro = ProStore.shared

    private var style: LibraryHeaderCardStyle { .effective(rawValue: styleRaw, isPro: pro.isPro) }

    /// Whether the card has anything to show: a comic in progress, or the streak.
    static func isVisible(for comics: [ComicEntity], styleRaw: String, isPro: Bool) -> Bool {
        let style = LibraryHeaderCardStyle.effective(rawValue: styleRaw, isPro: isPro)
        guard style != .hidden else { return false }
        return style.worksWithoutComicInProgress || ContinueReadingCard.featured(in: comics) != nil
    }

    var body: some View {
        content
            .accessibilityIdentifier("library.headerCard")
    }

    @ViewBuilder
    private var content: some View {
        let featured = ContinueReadingCard.featured(in: comics)
        switch style {
        case .streak:
            VStack(alignment: .leading, spacing: 8) {
                LibraryHeaderCardHeading(title: "Giorni di lettura")
                ReadingStreakCard()
                    .modifier(LibraryHeaderCardStyleMenu())
            }
        case .featured:
            if let featured {
                VStack(alignment: .leading, spacing: 8) {
                    LibraryHeaderCardHeading(title: "Continua a leggere", showAllCount: otherCount, onShowAll: onShowAll)
                    FeaturedReadingCard(comic: featured) { onOpen(featured) }
                }
            }
        case .inProgress:
            let active = Array(ReadingList.comics(from: comics).active.prefix(5))
            if active.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    LibraryHeaderCardHeading(title: "In corso", showAllCount: otherCount, onShowAll: onShowAll)
                    InProgressRowCard(comics: active, onOpen: onOpen)
                }
            } else if let featured {
                classic(featured)
            }
        case .compact:
            if let featured { CompactReadingCard(comic: featured) { onOpen(featured) } }
        case .classic:
            if let featured { classic(featured) }
        case .hidden:
            EmptyView()
        }
    }

    private func classic(_ comic: ComicEntity) -> some View {
        ContinueReadingCard(comic: comic, otherCount: otherCount, onShowAll: onShowAll) { onOpen(comic) }
    }
}

/// The long-press menu that switches the card's style. Applied to each card's own button: a
/// menu on a parent never sees the long press, the button takes it.
struct LibraryHeaderCardStyleMenu: ViewModifier {
    @AppStorage(LibraryHeaderCardStyle.storageKey) private var styleRaw = LibraryHeaderCardStyle.classic.rawValue
    @ObservedObject private var pro = ProStore.shared

    func body(content: Content) -> some View {
        content.contextMenu {
            Picker("Scheda in alto", selection: $styleRaw) {
                ForEach(LibraryHeaderCardStyle.allCases) { style in
                    Label { style.pickerTitle(isPro: pro.isPro) } icon: { Image(systemName: style.systemImage) }
                        .tag(style.rawValue)
                }
            }
            .pickerStyle(.inline)
        }
    }
}
#endif

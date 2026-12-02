import SwiftUI

/// Bookmarks in the reader: add/remove one on the current page, jump to any of them.
/// iPhone: in the ⋯ menu. iPad: their own button in the header capsule. Mac: a toolbar menu.
/// The slider shows a small mark where each bookmark is.
extension ReaderContentView {
    var bookmarkedPages: [Int] { bookmarks.pages(for: comic.id) }

    var isCurrentPageBookmarked: Bool { bookmarks.contains(currentPage, in: comic.id) }

    func toggleBookmark() {
        bookmarks.toggle(currentPage, in: comic.id)
        Haptics.tap()
    }

    /// Same page turn as "Vai a pagina".
    func jumpToBookmark(_ page: Int) {
        guard let provider = provider else { return }
        jumpPageNumber = min(page, provider.pageCount - 1) + 1
        confirmPageJump()
    }

    /// Menu items, shared by the ⋯ menu, the iPad button and the Mac toolbar.
    @ViewBuilder
    var bookmarkMenuItems: some View {
        Button(action: toggleBookmark) {
            if isCurrentPageBookmarked {
                Label("Rimuovi segnalibro", systemImage: "bookmark.slash")
            } else {
                Label("Aggiungi segnalibro", systemImage: "bookmark")
            }
        }
        let pages = bookmarkedPages
        if !pages.isEmpty {
            Menu {
                ForEach(pages, id: \.self) { page in
                    Button(action: { jumpToBookmark(page) }) {
                        Text("Pagina \(page + 1)")
                    }
                }
            } label: {
                Label("Segnalibri", systemImage: "bookmark.fill")
            }
        }
    }

    /// Just the list (the iPhone ⋯ menu: adding is the bookmark button beside it).
    @ViewBuilder
    var bookmarkListMenu: some View {
        let pages = bookmarkedPages
        if !pages.isEmpty {
            Menu {
                ForEach(pages, id: \.self) { page in
                    Button(action: { jumpToBookmark(page) }) {
                        Text("Pagina \(page + 1)")
                    }
                }
            } label: {
                Label("Segnalibri", systemImage: "bookmark")
            }
        }
    }

    /// The header button on iPad and the Mac toolbar item.
    var bookmarkMenuButton: some View {
        Menu {
            bookmarkMenuItems
        } label: {
            #if os(iOS)
            Image(systemName: isCurrentPageBookmarked ? "bookmark.fill" : "bookmark")
                .frame(width: 44, height: 44)
            #else
            Label("Segnalibri", systemImage: isCurrentPageBookmarked ? "bookmark.fill" : "bookmark")
            #endif
        }
        .accessibilityLabel(Text("Segnalibri"))
        .accessibilityValue(Text(isCurrentPageBookmarked ? "Pagina con segnalibro" : ""))
    }

    #if os(macOS)
    /// Toolbar version: a click toggles the bookmark of this page (like the iPhone's single button),
    /// the arrow lists them all.
    var macBookmarkToolbarButton: some View {
        Menu {
            bookmarkMenuItems
        } label: {
            Label("Segnalibri", systemImage: isCurrentPageBookmarked ? "bookmark.fill" : "bookmark")
        } primaryAction: {
            toggleBookmark()
        }
        .accessibilityValue(Text(isCurrentPageBookmarked ? "Pagina con segnalibro" : ""))
    }
    #endif

    /// Small marks on the slider track, one per bookmark.
    func bookmarkTicks(width: CGFloat, maxValue: Double, rightToLeft: Bool) -> some View {
        ForEach(bookmarkedPages.filter { Double($0) <= maxValue }, id: \.self) { page in
            let fraction = maxValue > 0 ? CGFloat(Double(page) / maxValue) : 0
            Capsule()
                .fill(Color.orange)
                .frame(width: 3, height: 10)
                .position(x: (rightToLeft ? 1 - fraction : fraction) * width, y: 12)
        }
        .allowsHitTesting(false)
    }
}

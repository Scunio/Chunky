import SwiftUI

#if !os(tvOS)
extension ReaderContentView {
    /// Pages on screen right now: two in a spread.
    var visiblePageRange: ClosedRange<Int> {
        guard let provider, provider.pageCount > 0 else { return 0...0 }
        let second = pagination(pageCount: provider.pageCount).showsSecondPage(from: currentPage)
        return currentPage...min(currentPage + (second ? 1 : 0), provider.pageCount - 1)
    }

    private func ensureThumbnailCache() -> ThumbnailCache? {
        guard let provider else { return nil }
        if let thumbnailCache { return thumbnailCache }
        let cache = ThumbnailCache(provider: provider)
        thumbnailCache = cache
        return cache
    }

    /// The strip inside the expanded bottom panel (see `footer`).
    @ViewBuilder
    var footerThumbnailStrip: some View {
        if isThumbnailStripPresented, let provider, let cache = thumbnailCache {
            ThumbnailStrip(
                pageCount: provider.pageCount,
                cache: cache,
                visiblePages: visiblePageRange,
                rightToLeft: comic.readingDirection == .rightToLeft,
                onSelect: { jumpToBookmark($0) }
            )
            .padding(.trailing, 10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder
    var thumbnailGrid: some View {
        if let provider, let cache = thumbnailCache {
            ThumbnailGrid(
                pageCount: provider.pageCount,
                cache: cache,
                visiblePages: visiblePageRange,
                rightToLeft: comic.readingDirection == .rightToLeft,
                bookmarked: Set(bookmarkedPages),
                onSelect: { jumpToBookmark($0) },
                onGoToPage: {
                    jumpPageNumber = currentPage + 1
                    isPageJumpPresented = true
                }
            )
        }
    }

    /// The page number: thumbnails when they're on (the grid in vertical scrolling, where a
    /// strip of single pages makes less sense), "Vai a pagina" otherwise.
    func pageCounterTapped() {
        guard isPageThumbnailsEnabled, ensureThumbnailCache() != nil else {
            jumpPageNumber = currentPage + 1
            isPageJumpPresented = true
            return
        }
        #if os(iOS)
        if isVerticalScrollEnabled && !isPanelReadingEnabled {
            isThumbnailGridPresented = true
            return
        }
        #endif
        withAnimation(.spring(duration: 0.35)) { isThumbnailStripPresented.toggle() }
    }
}
#else
extension ReaderContentView {

    func pageCounterTapped() {
        jumpPageNumber = currentPage + 1
        isPageJumpPresented = true
    }
}
#endif

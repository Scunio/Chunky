import SwiftUI

#if os(iOS)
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

    @ViewBuilder
    var thumbnailStrip: some View {
        if isThumbnailStripPresented, let provider, let cache = thumbnailCache {
            ThumbnailStrip(
                pageCount: provider.pageCount,
                cache: cache,
                visiblePages: visiblePageRange,
                rightToLeft: comic.readingDirection == .rightToLeft,
                onSelect: { jumpToBookmark($0) },
                onShowAll: { isThumbnailGridPresented = true },
                onGoToPage: {
                    jumpPageNumber = currentPage + 1
                    isPageJumpPresented = true
                }
            )
            .readerGlassPanel()
            .frame(maxWidth: 560)
            .padding(.horizontal, 16)
            .padding(.leading, PlatformSafeArea.leftInset)
            .padding(.trailing, PlatformSafeArea.rightInset)
            .environment(\.colorScheme, isBackgroundDark ? .dark : .light)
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
                onSelect: { jumpToBookmark($0) }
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
        if isVerticalScrollEnabled && !isPanelReadingEnabled {
            isThumbnailGridPresented = true
        } else {
            withAnimation(.easeInOut(duration: 0.22)) { isThumbnailStripPresented.toggle() }
        }
    }
}
#else
extension ReaderContentView {
    var thumbnailStrip: some View { EmptyView() }

    func pageCounterTapped() {
        jumpPageNumber = currentPage + 1
        isPageJumpPresented = true
    }
}
#endif

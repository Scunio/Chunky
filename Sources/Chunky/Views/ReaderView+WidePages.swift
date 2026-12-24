import SwiftUI

/// Wide pages on a tall screen (Settings › Lettura, iPhone and iPad): turned or shown one half
/// at a time. See `WidePagePolicy` and `SplitPagination`.
extension ReaderContentView {
    #if os(iOS)
    var isWidePageModeActive: Bool {
        WidePagePolicy.isActive(
            mode: widePageMode, viewportSize: viewportSize, isSinglePage: !effectiveDoublePage,
            isVerticalScroll: isVerticalScrollEnabled, isPanelReading: isPanelReadingEnabled
        )
    }

    var isSplittingPages: Bool { isWidePageModeActive && widePageMode == .split }

    private var widePages: Set<Int> { Set(measuredPages.filter(\.value).keys) }

    func splitPagination(pageCount: Int) -> SplitPagination {
        SplitPagination(pagination: pagination(pageCount: pageCount), splitPages: isSplittingPages ? widePages : [])
    }

    /// The pager's current step.
    var currentStop: Int {
        splitPagination(pageCount: provider?.pageCount ?? 0).stop(page: currentPage, secondHalfPage: secondHalfPage)
    }

    func show(stop: Int) {
        let page = SplitPagination.page(ofStop: stop)
        secondHalfPage = SplitPagination.half(ofStop: stop) == 1 ? page : nil
        currentPage = page
    }

    var stopSelection: Binding<Int> {
        Binding(get: { currentStop }, set: { show(stop: $0) })
    }
    #endif

    /// The half on screen (0 = first in reading order).
    var currentHalf: Int {
        #if os(iOS)
        return SplitPagination.half(ofStop: currentStop)
        #else
        return 0
        #endif
    }

    func pageTransform(for page: Int, half: Int) -> PageTransform {
        #if os(iOS)
        return WidePagePolicy.transform(
            mode: widePageMode, isActive: isWidePageModeActive, isWide: measuredPages[page] == true,
            half: half, rightToLeft: comic.readingDirection == .rightToLeft
        )
        #else
        return .none
        #endif
    }

    /// Every variant of a page the pager can show, in reading order: what the prefetch prepares.
    func pageTransforms(for page: Int) -> [PageTransform] {
        let first = pageTransform(for: page, half: 0)
        let second = pageTransform(for: page, half: 1)
        return first == second ? [first] : [first, second]
    }

    #if os(iOS)
    /// What the measuring and prefetch task depends on.
    var widePageKey: [Int] {
        [currentPage, isWidePageModeActive ? 1 : 0, WidePageMode.allCases.firstIndex(of: widePageMode) ?? 0]
    }

    /// What the pager's cells draw differently without a page turn.
    var widePageContentToken: AnyHashable {
        guard isWidePageModeActive else { return AnyHashable(0) }
        return AnyHashable([AnyHashable(widePageMode), AnyHashable(widePages)])
    }

    nonisolated static func measureStartingPage(_ page: Int, provider: ComicPageProvider) -> (page: Int, isWide: Bool) {
        let index = min(max(page, 0), provider.pageCount - 1)
        return (index, WidePagePolicy.isWide(try? provider.pagePixelSize(atPage: index)))
    }

    /// Reads the proportions of the pages around the current one, nearest first, off the main
    /// thread. Each page is read once; the results arrive all together.
    func measureWidePages(provider: ComicPageProvider) async {
        guard widePageMode != .whole else { return }
        let pages = [0, 1, -1, 2, -2, 3, -3, 4, -4, 5, -5]
            .map { currentPage + $0 }
            .filter { $0 >= 0 && $0 < provider.pageCount && measuredPages[$0] == nil }
        guard !pages.isEmpty else { return }
        let found: [Int: Bool] = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var result: [Int: Bool] = [:]
                for page in pages {
                    result[page] = WidePagePolicy.isWide(try? provider.pagePixelSize(atPage: page))
                }
                continuation.resume(returning: result)
            }
        }
        measuredPages.merge(found) { _, new in new }
    }
    #endif
}

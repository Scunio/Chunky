import Foundation

/// The reader's steps when wide pages can be shown one half at a time.
///
/// Pages stay physical everywhere else (saved progress, bookmarks, slider, stats): only the
/// pager walks in "stops", `page * 2 + half`. A stop's ID doesn't change when another page is
/// found to be wide, so the pager can learn the proportions while the comic is being read.
struct SplitPagination: Equatable {
    let pagination: ReaderPagination
    /// The pages shown in two halves; empty when not splitting, which leaves one stop per spread.
    let splitPages: Set<Int>

    /// `half` is in reading order: 0 is the first half read, whichever side it's on.
    static func stop(page: Int, half: Int) -> Int { page * 2 + half }
    static func page(ofStop stop: Int) -> Int { stop / 2 }
    static func half(ofStop stop: Int) -> Int { stop % 2 }

    var stops: [Int] {
        pagination.spreadStarts.flatMap { page in
            splitPages.contains(page)
                ? [Self.stop(page: page, half: 0), Self.stop(page: page, half: 1)]
                : [Self.stop(page: page, half: 0)]
        }
    }

    /// The stop on screen. The second half is remembered together with its page, so a jump to
    /// another page (slider, thumbnails, search, another device) lands on a first half.
    func stop(page: Int, secondHalfPage: Int?) -> Int {
        Self.stop(page: page, half: secondHalfPage == page && splitPages.contains(page) ? 1 : 0)
    }

    /// Same meaning as `ReaderPagination.step`, with stops in place of spread starts.
    func step(from current: Int, direction: Int) -> ReaderPagination.StepOutcome {
        let stops = self.stops
        guard let index = stops.lastIndex(where: { $0 <= current }) else { return .beginningReached }
        let effectiveDirection = pagination.isRightToLeft ? -direction : direction
        let target = index + effectiveDirection
        if target >= stops.count { return .endReached(triggersNextComic: effectiveDirection > 0) }
        guard target >= 0 else { return .beginningReached }
        return .page(stops[target])
    }
}

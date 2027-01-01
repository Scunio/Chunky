import CoreGraphics
import XCTest

/// The prefetch must fit in the byte budget: when it didn't, its far pages evicted the near
/// ones and every page turn decoded the whole window again.
final class PageImageCacheTests: XCTestCase {
    private final class CountingProvider: ComicPageProvider {
        var reads: [Int] = []
        var pageCount: Int { 40 }

        func image(atPage index: Int) throws -> PlatformImage {
            reads.append(index)
            let context = CGContext(
                data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 400,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
            guard let image = context?.makeImage() else { throw ComicReadError.corruptArchive }
            return PlatformImage.from(cgImage: image)
        }
    }

    private let options = PageImageCache.ProcessingOptions(autoCrop: false, autoTintContrast: false, upscaleTargetSize: nil)
    /// 100 × 100 × 4 bytes.
    private let pageCost = 40_000

    /// What the reader does on each page: shows it, then prefetches around it.
    private func show(_ page: Int, in cache: PageImageCache) async {
        _ = await cache.image(at: page, options: options)
        await cache.prefetch([0, 1, 2, 3, -1, 4, -2].map { (index: page + $0, options: options) })
    }

    func testTurningPagesDecodesOnePageAtATimeWhenTheWindowDoesNotFit() async {
        for capacity in [3, 5, 6, 8] {
            let provider = CountingProvider()
            let cache = PageImageCache(provider: provider, costLimit: pageCost * capacity)
            await show(10, in: cache)
            await show(11, in: cache)
            for page in 12...16 {
                provider.reads = []
                await show(page, in: cache)
                XCTAssertLessThanOrEqual(provider.reads.count, 1, "capacity \(capacity), page \(page): \(provider.reads)")
            }
        }
    }

    func testThePrefetchKeepsTheNearestPagesWhenTheyDoNotAllFit() async {
        let provider = CountingProvider()
        let cache = PageImageCache(provider: provider, costLimit: pageCost * 5)
        await show(10, in: cache)
        XCTAssertEqual(provider.reads, [10, 11, 12, 13, 9])
        provider.reads = []
        for page in [10, 11, 12, 13, 9] { _ = await cache.image(at: page, options: options) }
        XCTAssertEqual(provider.reads, [])
    }

    /// Huge pages: the current one and the next two are kept even over budget.
    func testTheMinimumIsPrefetchedEvenOverBudget() async {
        let provider = CountingProvider()
        let cache = PageImageCache(provider: provider, costLimit: pageCost)
        await show(10, in: cache)
        XCTAssertEqual(provider.reads, [10, 11, 12])
    }

    func testPrefetchAroundStartsFromTheCurrentPage() async {
        let provider = CountingProvider()
        let cache = PageImageCache(provider: provider, costLimit: pageCost * 4)
        await cache.prefetch(around: 10, radius: 3, pageCount: provider.pageCount, options: options)
        XCTAssertEqual(provider.reads, [10, 11, 9, 12])
    }
}

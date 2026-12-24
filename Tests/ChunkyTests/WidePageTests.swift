import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

final class WidePagePolicyTests: XCTestCase {
    private let portrait = CGSize(width: 390, height: 844)
    private let landscape = CGSize(width: 844, height: 390)

    func testWideMeansMoreThanTheRatio() {
        XCTAssertTrue(WidePagePolicy.isWide(CGSize(width: 2400, height: 1800)))
        XCTAssertFalse(WidePagePolicy.isWide(CGSize(width: 1100, height: 1000)))
        XCTAssertTrue(WidePagePolicy.isWide(CGSize(width: 1101, height: 1000)))
        XCTAssertFalse(WidePagePolicy.isWide(CGSize(width: 1200, height: 1800)))
        XCTAssertFalse(WidePagePolicy.isWide(nil), "an unknown page counts as whole")
        XCTAssertFalse(WidePagePolicy.isWide(.zero))
    }

    private func isActive(
        _ mode: WidePageMode = .rotate, viewport: CGSize? = nil, single: Bool = true,
        vertical: Bool = false, panels: Bool = false
    ) -> Bool {
        WidePagePolicy.isActive(
            mode: mode, viewportSize: viewport ?? portrait, isSinglePage: single,
            isVerticalScroll: vertical, isPanelReading: panels
        )
    }

    func testOnlyOnATallScreenReadingOnePageAtATime() {
        XCTAssertTrue(isActive())
        XCTAssertFalse(isActive(.whole))
        XCTAssertFalse(isActive(viewport: landscape))
        XCTAssertFalse(isActive(viewport: CGSize(width: 800, height: 800)))
        XCTAssertFalse(isActive(viewport: .zero))
        XCTAssertFalse(isActive(single: false))
        XCTAssertFalse(isActive(vertical: true))
        XCTAssertFalse(isActive(panels: true))
    }

    func testOnlyWidePagesAreTransformed() {
        XCTAssertEqual(WidePagePolicy.transform(mode: .rotate, isActive: true, isWide: true), .rotated)
        XCTAssertEqual(WidePagePolicy.transform(mode: .rotate, isActive: true, isWide: false), .none)
        XCTAssertEqual(WidePagePolicy.transform(mode: .rotate, isActive: false, isWide: true), .none)
        XCTAssertEqual(WidePagePolicy.transform(mode: .whole, isActive: true, isWide: true), .none)
    }

    func testFirstHalfFollowsTheReadingDirection() {
        func half(_ half: Int, rightToLeft: Bool) -> PageTransform {
            WidePagePolicy.transform(mode: .split, isActive: true, isWide: true, half: half, rightToLeft: rightToLeft)
        }
        XCTAssertEqual(half(0, rightToLeft: false), .leftHalf)
        XCTAssertEqual(half(1, rightToLeft: false), .rightHalf)
        XCTAssertEqual(half(0, rightToLeft: true), .rightHalf)
        XCTAssertEqual(half(1, rightToLeft: true), .leftHalf)
    }
}

final class SplitPaginationTests: XCTestCase {
    private func split(_ pages: Set<Int>, count: Int = 4, step: Int = 1, rightToLeft: Bool = false) -> SplitPagination {
        SplitPagination(
            pagination: ReaderPagination(pageCount: count, pageStep: step, isRightToLeft: rightToLeft),
            splitPages: pages
        )
    }

    /// Walks in one direction until the reader has nowhere to go.
    private func walk(_ pagination: SplitPagination, from stop: Int, direction: Int) -> (stops: [Int], end: ReaderPagination.StepOutcome) {
        var current = stop
        var visited = [stop]
        while true {
            let outcome = pagination.step(from: current, direction: direction)
            guard case .page(let next) = outcome else { return (visited, outcome) }
            current = next
            visited.append(next)
        }
    }

    private func stop(_ page: Int, _ half: Int = 0) -> Int { SplitPagination.stop(page: page, half: half) }

    func testForwardAndBackLeftToRight() {
        let pagination = split([1])
        let order = [stop(0), stop(1), stop(1, 1), stop(2), stop(3)]
        XCTAssertEqual(pagination.stops, order)
        let forward = walk(pagination, from: stop(0), direction: 1)
        XCTAssertEqual(forward.stops, order)
        XCTAssertEqual(forward.end, .endReached(triggersNextComic: true))
        // Going back enters the wide page on its second half.
        let back = walk(pagination, from: stop(3), direction: -1)
        XCTAssertEqual(back.stops, order.reversed())
        XCTAssertEqual(back.end, .beginningReached)
    }

    /// Manga: the same stops, with the directions swapped.
    func testForwardAndBackRightToLeft() {
        let pagination = split([1], rightToLeft: true)
        let order = [stop(0), stop(1), stop(1, 1), stop(2), stop(3)]
        let forward = walk(pagination, from: stop(0), direction: -1)
        XCTAssertEqual(forward.stops, order)
        XCTAssertEqual(forward.end, .endReached(triggersNextComic: true))
        let back = walk(pagination, from: stop(3), direction: 1)
        XCTAssertEqual(back.stops, order.reversed())
        XCTAssertEqual(back.end, .beginningReached)
    }

    func testWideFirstAndLastPage() {
        let pagination = split([0, 3])
        XCTAssertEqual(pagination.stops, [stop(0), stop(0, 1), stop(1), stop(2), stop(3), stop(3, 1)])
        XCTAssertEqual(pagination.step(from: stop(0), direction: -1), .beginningReached)
        XCTAssertEqual(pagination.step(from: stop(0), direction: 1), .page(stop(0, 1)))
        // The second half comes before the end card.
        XCTAssertEqual(pagination.step(from: stop(3), direction: 1), .page(stop(3, 1)))
        XCTAssertEqual(pagination.step(from: stop(3, 1), direction: 1), .endReached(triggersNextComic: true))
    }

    func testLateDiscoveryKeepsTheStopIDs() {
        let before = split([])
        let after = split([0, 2])
        XCTAssertTrue(Set(before.stops).isSubset(of: after.stops))
        XCTAssertEqual(after.stop(page: 1, secondHalfPage: nil), before.stop(page: 1, secondHalfPage: nil))
        // The page on screen turns out to be wide: it is on its first half.
        XCTAssertEqual(after.stop(page: 2, secondHalfPage: nil), stop(2))
        XCTAssertEqual(after.step(from: stop(1), direction: 1), .page(stop(2)))
        XCTAssertEqual(after.step(from: stop(1), direction: -1), .page(stop(0, 1)))
    }

    /// The slider, thumbnails, search and the other devices only set the page.
    func testAJumpLandsOnTheFirstHalf() {
        let pagination = split([1, 2])
        XCTAssertEqual(pagination.stop(page: 1, secondHalfPage: 1), stop(1, 1))
        XCTAssertEqual(pagination.stop(page: 2, secondHalfPage: 1), stop(2))
    }

    /// Turning the device (or double page) removes the halves: the reader is on the whole page.
    func testWithoutSplittingEverySpreadIsOneStop() {
        XCTAssertEqual(split([]).stop(page: 1, secondHalfPage: 1), stop(1))
        XCTAssertEqual(split([]).stops, [0, 2, 4, 6])
        let double = split([], step: 2)
        XCTAssertEqual(double.stops, [stop(0), stop(2)])
        XCTAssertEqual(double.step(from: stop(0), direction: 1), .page(stop(2)))
        XCTAssertEqual(double.step(from: stop(2), direction: 1), .endReached(triggersNextComic: true))
    }
}

/// A page whose left half is red and right half blue.
private enum TwoColourPage {
    static func cgImage(width: Int, height: Int) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return context.makeImage()
    }

    static func data(width: Int, height: Int, orientation: Int = 1) -> Data {
        let data = NSMutableData()
        guard let image = cgImage(width: width, height: height),
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}

private final class StubProvider: ComicPageProvider {
    let data: Data
    /// Page reads: macOS decodes from the raw bytes, iOS through `image(atPage:)`.
    private(set) var reads = 0
    var pageCount: Int { 3 }

    init(width: Int = 40, height: Int = 20, orientation: Int = 1) {
        data = TwoColourPage.data(width: width, height: height, orientation: orientation)
    }

    func image(atPage index: Int) throws -> PlatformImage {
        guard let data = try rawData(atPage: index),
              let image = PlatformImage.from(data: data) else { throw ComicReadError.corruptArchive }
        return image
    }

    func rawData(atPage index: Int) throws -> Data? {
        reads += 1
        return data
    }
}

final class PageTransformTests: XCTestCase {
    private let red = PixelProbe.RGB.red
    private let blue = PixelProbe.RGB.blue

    private func assertColour(_ image: CGImage, x: CGFloat, y: CGFloat, is colour: PixelProbe.RGB, line: UInt = #line) throws {
        let sample = try XCTUnwrap(PixelProbe.sample(image, atRelativeX: x, y: y), line: line)
        XCTAssertTrue(sample.isCloseTo(colour), "\(sample) at \(x), \(y)", line: line)
    }

    func testRotationIsAQuarterTurnClockwise() throws {
        let source = PlatformImage.from(cgImage: try XCTUnwrap(TwoColourPage.cgImage(width: 40, height: 20)))
        let result = try XCTUnwrap(PageTransform.rotated.applied(to: source).cgImageRepresentation)
        XCTAssertEqual(result.width, 20)
        XCTAssertEqual(result.height, 40)
        // The left edge is on top.
        try assertColour(result, x: 0.5, y: 0.2, is: red)
        try assertColour(result, x: 0.5, y: 0.8, is: blue)
    }

    func testHalvesSplitAtTheMiddleAndTheOddColumnGoesRight() throws {
        let source = PlatformImage.from(cgImage: try XCTUnwrap(TwoColourPage.cgImage(width: 41, height: 20)))
        let left = try XCTUnwrap(PageTransform.leftHalf.applied(to: source).cgImageRepresentation)
        let right = try XCTUnwrap(PageTransform.rightHalf.applied(to: source).cgImageRepresentation)
        XCTAssertEqual(left.width, 20)
        XCTAssertEqual(right.width, 21)
        XCTAssertEqual(left.height, 20)
        XCTAssertEqual(right.height, 20)
        try assertColour(left, x: 0.1, y: 0.5, is: red)
        try assertColour(left, x: 0.9, y: 0.5, is: red)
        try assertColour(right, x: 0.1, y: 0.5, is: blue)
        try assertColour(right, x: 0.9, y: 0.5, is: blue)
    }

    #if canImport(UIKit)
    /// `UIImage.cgImage` ignores the EXIF orientation: the transform must work on the page as seen.
    func testRotationFollowsTheImageOrientation() throws {
        let cgImage = try XCTUnwrap(TwoColourPage.cgImage(width: 40, height: 20))
        let upsideDown = UIImage(cgImage: cgImage, scale: 1, orientation: .down)
        let result = try XCTUnwrap(PageTransform.rotated.applied(to: upsideDown).cgImage)
        try assertColour(result, x: 0.5, y: 0.2, is: blue)
        try assertColour(result, x: 0.5, y: 0.8, is: red)
    }
    #endif

    func testPixelSizeComesFromTheHeaderAndItsOrientation() throws {
        let upright = StubProvider()
        XCTAssertEqual(try upright.pagePixelSize(atPage: 0), CGSize(width: 40, height: 20))
        let onItsSide = StubProvider(orientation: 6)
        XCTAssertEqual(try onItsSide.pagePixelSize(atPage: 0), CGSize(width: 20, height: 40))
    }

    func testSwitchableProviderForwardsThePixelSize() throws {
        final class Sized: ComicPageProvider {
            var pageCount: Int { 1 }
            func image(atPage index: Int) throws -> PlatformImage { throw ComicReadError.corruptArchive }
            func pagePixelSize(atPage index: Int) throws -> CGSize? { CGSize(width: 3, height: 2) }
        }
        XCTAssertEqual(try SwitchablePageProvider(Sized()).pagePixelSize(atPage: 0), CGSize(width: 3, height: 2))
    }

    /// The key is page plus transform: two variants of a page stay in the cache together.
    func testCacheKeepsOneEntryPerTransform() async throws {
        let provider = StubProvider()
        let cache = PageImageCache(provider: provider)
        let plain = PageImageCache.ProcessingOptions(autoCrop: false, autoTintContrast: false, upscaleTargetSize: nil)
        var turned = plain
        turned.transform = .rotated
        XCTAssertNotEqual(plain, turned)

        let first = await cache.image(at: 0, options: plain)?.cgImageRepresentation
        let second = await cache.image(at: 0, options: turned)?.cgImageRepresentation
        XCTAssertEqual(first?.width, 40)
        XCTAssertEqual(second?.width, 20)
        _ = await cache.image(at: 0, options: plain)
        _ = await cache.image(at: 0, options: turned)
        XCTAssertEqual(provider.reads, 2)

        await cache.invalidate(0)
        _ = await cache.image(at: 0, options: plain)
        _ = await cache.image(at: 0, options: turned)
        XCTAssertEqual(provider.reads, 4, "invalidating a page drops every variant")
    }

    func testBothHalvesOfAPageStayCached() async {
        let provider = StubProvider()
        let cache = PageImageCache(provider: provider)
        var options = PageImageCache.ProcessingOptions(autoCrop: false, autoTintContrast: false, upscaleTargetSize: nil)
        for transform in [PageTransform.leftHalf, .rightHalf, .leftHalf, .rightHalf] {
            options.transform = transform
            _ = await cache.image(at: 0, options: options)
        }
        XCTAssertEqual(provider.reads, 2)
    }
}

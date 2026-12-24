import CoreGraphics
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// What is done to a page before it is shown, after cropping.
enum PageTransform: Hashable, Sendable {
    case none
    /// A quarter turn clockwise: the page's left edge ends up on top.
    case rotated
    case leftHalf, rightHalf

    /// The image with the transform applied; the image itself for `.none` or if it can't be drawn.
    func applied(to image: PlatformImage) -> PlatformImage {
        guard self != .none, let cgImage = Self.uprightCGImage(of: image),
              let result = transformed(cgImage) else { return image }
        #if os(macOS)
        return PlatformImage(cgImage: result, size: CGSize(width: result.width, height: result.height))
        #else
        return PlatformImage(cgImage: result)
        #endif
    }

    private func transformed(_ source: CGImage) -> CGImage? {
        let width = source.width
        let height = source.height
        switch self {
        case .none:
            return source
        case .rotated:
            guard let context = Self.context(width: height, height: width) else { return nil }
            context.translateBy(x: 0, y: CGFloat(width))
            context.rotate(by: -.pi / 2)
            context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
            return context.makeImage()
        case .leftHalf:
            return Self.slice(source, from: 0, width: width / 2)
        case .rightHalf:
            // The odd column of an odd width goes here.
            return Self.slice(source, from: width / 2, width: width - width / 2)
        }
    }

    private static func slice(_ source: CGImage, from x: Int, width: Int) -> CGImage? {
        guard width > 0, let context = context(width: width, height: source.height) else { return nil }
        context.draw(source, in: CGRect(x: -x, y: 0, width: source.width, height: source.height))
        return context.makeImage()
    }

    /// A bitmap of its own, so the result doesn't keep the whole source page in memory.
    private static func context(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    }

    /// The pixels as they are seen: `UIImage.cgImage` ignores the EXIF orientation.
    private static func uprightCGImage(of image: PlatformImage) -> CGImage? {
        #if os(macOS)
        return image.cgImageRepresentation
        #else
        guard image.imageOrientation != .up else { return image.cgImage }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
        #endif
    }
}

/// Settings › Lettura, "Pagine doppie in verticale".
enum WidePageMode: String, CaseIterable, Identifiable {
    case whole, rotate, split

    static let key = "widePagesInPortrait"

    var id: String { rawValue }
}

/// When a wide page (a spread scanned as one image) is turned or split to suit a tall screen.
enum WidePagePolicy {
    /// Width over height above which a page counts as wide.
    static let wideRatio: CGFloat = 1.1

    /// An unknown size counts as a whole page.
    static func isWide(_ pixelSize: CGSize?) -> Bool {
        guard let pixelSize, pixelSize.width > 0, pixelSize.height > 0 else { return false }
        return pixelSize.width / pixelSize.height > wideRatio
    }

    /// Only on a screen taller than wide, one page at a time, with page turns.
    static func isActive(
        mode: WidePageMode, viewportSize: CGSize, isSinglePage: Bool,
        isVerticalScroll: Bool, isPanelReading: Bool
    ) -> Bool {
        mode != .whole && viewportSize.height > viewportSize.width
            && isSinglePage && !isVerticalScroll && !isPanelReading
    }

    /// `half` is in reading order: in manga the first half is the one on the right.
    static func transform(
        mode: WidePageMode, isActive: Bool, isWide: Bool, half: Int = 0, rightToLeft: Bool = false
    ) -> PageTransform {
        guard isActive, isWide else { return .none }
        switch mode {
        case .whole: return .none
        case .rotate: return .rotated
        case .split: return (half == 0) != rightToLeft ? .leftHalf : .rightHalf
        }
    }
}

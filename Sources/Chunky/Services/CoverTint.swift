import CoreData
import CoreGraphics
import SwiftUI

/// A colour taken from a comic's cover, for the reader's controls and the "Continua a leggere"
/// card (Settings › Aspetto › "Colori dalla copertina"). The cover's most present vivid hue,
/// softened so white text stays readable on it; none for black-and-white or washed-out covers,
/// which keep the neutral look.
enum CoverTint {
    static let enabledKey = "coverTintEnabled"

    /// RGB in 0…1.
    struct RGB: Equatable {
        var red: Double
        var green: Double
        var blue: Double
    }

    /// Fraction of vivid pixels a cover needs to get a colour.
    static let minimumVividShare = 0.12

    private static let cache = NSCache<NSManagedObjectID, Box>()
    private final class Box { let value: Color?; init(_ value: Color?) { self.value = value } }

    /// Cached per comic; nil when off, protected, without cover, or colourless.
    @MainActor
    static func color(for comic: ComicEntity, defaults: UserDefaults = .standard) -> Color? {
        guard defaults.object(forKey: enabledKey) as? Bool ?? true else { return nil }
        if let hit = cache.object(forKey: comic.objectID) { return hit.value }
        let color = CoverThumbnailCache.image(for: comic)?.cgImageRepresentation
            .flatMap(tint(of:))
            .map { Color(red: $0.red, green: $0.green, blue: $0.blue) }
        cache.setObject(Box(color), forKey: comic.objectID)
        return color
    }

    /// The tint of an image: the hue bin holding the most saturated weight, averaged and toned
    /// to a medium brightness. Pure, for the tests.
    static func tint(of image: CGImage) -> RGB? {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))

        let binCount = 12
        var weights = [Double](repeating: 0, count: binCount)
        var sums = [RGB](repeating: RGB(red: 0, green: 0, blue: 0), count: binCount)
        var vivid = 0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let rgb = RGB(red: Double(pixels[index]) / 255, green: Double(pixels[index + 1]) / 255,
                          blue: Double(pixels[index + 2]) / 255)
            let (hue, saturation, brightness) = hsb(rgb)
            guard saturation > 0.3, brightness > 0.2 else { continue }
            vivid += 1
            let bin = min(Int(hue * Double(binCount)), binCount - 1)
            let weight = saturation * brightness
            weights[bin] += weight
            sums[bin].red += rgb.red * weight
            sums[bin].green += rgb.green * weight
            sums[bin].blue += rgb.blue * weight
        }
        guard Double(vivid) / Double(side * side) >= minimumVividShare,
              let best = weights.indices.max(by: { weights[$0] < weights[$1] }), weights[best] > 0 else { return nil }
        let average = RGB(red: sums[best].red / weights[best], green: sums[best].green / weights[best],
                          blue: sums[best].blue / weights[best])
        let (hue, saturation, _) = hsb(average)
        // Not neon, not muddy: a colour the white controls read well on.
        return rgb(hue: hue, saturation: min(max(saturation, 0.45), 0.75), brightness: 0.62)
    }

    static func hsb(_ color: RGB) -> (hue: Double, saturation: Double, brightness: Double) {
        let maxValue = max(color.red, color.green, color.blue)
        let minValue = min(color.red, color.green, color.blue)
        let delta = maxValue - minValue
        let saturation = maxValue == 0 ? 0 : delta / maxValue
        guard delta > 0 else { return (0, saturation, maxValue) }
        var hue: Double
        if maxValue == color.red {
            hue = (color.green - color.blue) / delta
        } else if maxValue == color.green {
            hue = 2 + (color.blue - color.red) / delta
        } else {
            hue = 4 + (color.red - color.green) / delta
        }
        hue /= 6
        if hue < 0 { hue += 1 }
        return (hue, saturation, maxValue)
    }

    static func rgb(hue: Double, saturation: Double, brightness: Double) -> RGB {
        let sector = (hue * 6).truncatingRemainder(dividingBy: 6)
        let index = Int(sector)
        let fraction = sector - Double(index)
        let p = brightness * (1 - saturation)
        let q = brightness * (1 - saturation * fraction)
        let t = brightness * (1 - saturation * (1 - fraction))
        switch index {
        case 0: return RGB(red: brightness, green: t, blue: p)
        case 1: return RGB(red: q, green: brightness, blue: p)
        case 2: return RGB(red: p, green: brightness, blue: t)
        case 3: return RGB(red: p, green: q, blue: brightness)
        case 4: return RGB(red: t, green: p, blue: brightness)
        default: return RGB(red: brightness, green: p, blue: q)
        }
    }
}

private struct ReaderTintKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

extension EnvironmentValues {
    /// The open comic's cover colour, for the reader's glass controls.
    var readerTint: Color? {
        get { self[ReaderTintKey.self] }
        set { self[ReaderTintKey.self] = newValue }
    }
}

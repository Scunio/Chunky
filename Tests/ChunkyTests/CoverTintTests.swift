import CoreGraphics
import Foundation
import Testing

/// The colour taken from a cover for the reader's controls.
struct CoverTintTests {
    private func image(_ fill: (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> CGImage {
        let side = 32
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let (red, green, blue) = fill(x, y)
                let index = (y * side + x) * 4
                pixels[index] = red; pixels[index + 1] = green; pixels[index + 2] = blue
            }
        }
        let context = try #require(CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                             bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try #require(context.makeImage())
    }

    @Test func blackAndWhiteCoverHasNoTint() throws {
        let cover = try image { x, _ in x % 2 == 0 ? (0, 0, 0) : (240, 240, 240) }
        #expect(CoverTint.tint(of: cover) == nil)
    }

    @Test func redCoverGivesARed() throws {
        let cover = try image { _, y in y < 24 ? (220, 30, 30) : (20, 20, 20) }
        let tint = try #require(CoverTint.tint(of: cover))
        #expect(tint.red > tint.green && tint.red > tint.blue)
        // Toned down: never full brightness, so white controls stay readable.
        #expect(max(tint.red, tint.green, tint.blue) < 0.7)
    }

    @Test func dominantHueWins() throws {
        // Mostly blue, a little yellow.
        let cover = try image { x, _ in x < 26 ? (30, 60, 220) : (240, 220, 20) }
        let tint = try #require(CoverTint.tint(of: cover))
        #expect(tint.blue > tint.red)
    }

    @Test func hsbRoundTrips() {
        let color = CoverTint.RGB(red: 0.2, green: 0.6, blue: 0.4)
        let (hue, saturation, brightness) = CoverTint.hsb(color)
        let back = CoverTint.rgb(hue: hue, saturation: saturation, brightness: brightness)
        #expect(abs(back.red - color.red) < 0.001 && abs(back.green - color.green) < 0.001 && abs(back.blue - color.blue) < 0.001)
    }
}

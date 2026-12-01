import CoreGraphics
import Foundation
import Testing
// Niente `@testable import Chunky`: i test compilano i sorgenti direttamente
// nello stesso modulo (vedi template `ChunkyUnitTest` in project.yml).

/// Vignette: pagine sintetiche con vignette piene su sfondo, l'ordine di lettura conta.
struct PanelDetectorTests {
    /// A page of `size` with filled rects (top-left coordinates) on a plain background.
    private func page(_ size: CGSize, background: CGFloat, panels: [CGRect], ink: CGFloat) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.setFillColor(gray: background, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(gray: ink, alpha: 1)
        for panel in panels {
            context.fill(CGRect(x: panel.minX, y: size.height - panel.maxY, width: panel.width, height: panel.height))
        }
        return try #require(context.makeImage())
    }

    private let layout = [
        CGRect(x: 30, y: 30, width: 540, height: 380),   // tier 1: one wide panel
        CGRect(x: 30, y: 440, width: 260, height: 430),  // tier 2, left
        CGRect(x: 310, y: 440, width: 260, height: 430)  // tier 2, right
    ]

    @Test func tiersThenPanelsInReadingOrder() throws {
        let image = try page(CGSize(width: 600, height: 900), background: 1, panels: layout, ink: 0.2)
        let panels = PanelDetector.panels(in: image)
        #expect(panels.count == 3)
        guard panels.count == 3 else { return }
        #expect(panels[0].minY < panels[1].minY)
        #expect(panels[1].minX < panels[2].minX)
        #expect(abs(panels[0].minX - 0.05) < 0.02)
        #expect(abs(panels[0].width - 0.9) < 0.02)
    }

    @Test func mangaReadsTheTierRightToLeft() throws {
        let image = try page(CGSize(width: 600, height: 900), background: 1, panels: layout, ink: 0.2)
        let panels = PanelDetector.panels(in: image, rightToLeft: true)
        #expect(panels.count == 3)
        guard panels.count == 3 else { return }
        #expect(panels[1].minX > panels[2].minX)
    }

    @Test func blackGuttersWorkToo() throws {
        let image = try page(CGSize(width: 600, height: 900), background: 0, panels: layout, ink: 0.85)
        #expect(PanelDetector.panels(in: image).count == 3)
    }

    /// A pale yellow panel has nearly the paper's brightness: its color must keep it apart.
    @Test func paleColoredPanelsAreNotGutter() throws {
        let context = try #require(CGContext(
            data: nil, width: 600, height: 900, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 600, height: 900))
        context.setFillColor(red: 0.98, green: 0.92, blue: 0.45, alpha: 1)
        for panel in layout {
            context.fill(CGRect(x: panel.minX, y: 900 - panel.maxY, width: panel.width, height: panel.height))
        }
        let image = try #require(context.makeImage())
        #expect(PanelDetector.panels(in: image).count == 3)
    }

    @Test func splashPageHasNoPanels() throws {
        let image = try page(CGSize(width: 600, height: 900), background: 1,
                             panels: [CGRect(x: 10, y: 10, width: 580, height: 880)], ink: 0.3)
        #expect(PanelDetector.panels(in: image).isEmpty)
    }

    @Test func tinySpecksAreIgnored() throws {
        let image = try page(CGSize(width: 600, height: 900), background: 1,
                             panels: layout + [CGRect(x: 290, y: 880, width: 10, height: 8)], ink: 0.2)
        #expect(PanelDetector.panels(in: image).count == 3)
    }
}

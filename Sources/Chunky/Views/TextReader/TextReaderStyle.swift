import Foundation

/// How a text book looks, chosen in the reader and kept for every book.
struct TextReaderStyle: Equatable {
    enum Theme: String, CaseIterable, Identifiable {
        case automatic, light, sepia, dark

        var id: String { rawValue }
    }

    enum Margins: String, CaseIterable, Identifiable {
        case narrow, medium, wide

        var id: String { rawValue }

        var points: Int {
            switch self {
            case .narrow: 12
            case .medium: 24
            case .wide: 48
            }
        }
    }

    static let fontSizeKey = "textReaderFontSize"
    static let themeKey = "textReaderTheme"
    static let marginsKey = "textReaderMargins"
    static let fontSizes = 12...36
    static let defaultFontSize = 19

    var fontSize = TextReaderStyle.defaultFontSize
    var theme = Theme.automatic
    var margins = Margins.medium

    /// Page and text colours, as hexadecimal RGB.
    func colors(systemIsDark: Bool) -> (background: UInt32, text: UInt32, link: UInt32) {
        switch theme {
        case .light: (0xFFFFFF, 0x1A1A1A, 0x0A5FC2)
        case .sepia: (0xF4ECD8, 0x433422, 0x8A4B12)
        case .dark: (0x121212, 0xD6D6D6, 0x6FB1FF)
        case .automatic: TextReaderStyle(theme: systemIsDark ? .dark : .light).colors(systemIsDark: systemIsDark)
        }
    }

    /// The stylesheet that pages a chapter: one CSS column per screen, side by side.
    func css(width: Int, height: Int, systemIsDark: Bool) -> String {
        let colors = colors(systemIsDark: systemIsDark)
        func hex(_ value: UInt32) -> String { String(format: "#%06X", value) }
        let size = min(max(fontSize, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
        let margin = min(margins.points, width / 4)
        // A book's own black rules (quotes, tables) would vanish on the dark page.
        let isDarkPage = theme == .dark || (theme == .automatic && systemIsDark)
        let borders = isDarkPage ? "body * { border-color: \(hex(colors.text)) !important; }" : ""
        return """
        html { margin: 0 !important; padding: 0 !important; height: \(height)px !important; overflow: hidden !important;
          writing-mode: horizontal-tb !important; -webkit-text-size-adjust: none !important;
          font-size: \(size)px !important; background: \(hex(colors.background)) !important; }
        body { margin: 0 !important; padding: 0 \(margin)px !important; border: 0 !important;
          box-sizing: border-box !important; width: \(width)px !important; max-width: none !important;
          min-width: 0 !important; height: \(height)px !important; column-width: \(width - margin * 2)px !important;
          column-gap: \(margin * 2)px !important; column-fill: auto !important; font-size: 1rem !important;
          line-height: 1.5; overflow-wrap: break-word; background: transparent !important; }
        body, body * { color: \(hex(colors.text)) !important; background-color: transparent !important; }
        a, a * { color: \(hex(colors.link)) !important; }
        img, svg, video { max-width: 100% !important; max-height: \(height)px !important; break-inside: avoid; }
        img { height: auto; object-fit: contain; }
        \(borders)
        """
    }
}

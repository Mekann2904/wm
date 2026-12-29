import AppKit

enum ClockStyle {
    static let textAlpha = Double(0xFF) / 255.0

    static let labelGap: CGFloat = 4

    static let fontFamily = "Hack Nerd Font"

    static let statusFontSize: CGFloat = 10

    private static let cachedStatusFont: NSFont =
        NSFont(name: fontFamily, size: statusFontSize)
            ?? .monospacedDigitSystemFont(ofSize: statusFontSize, weight: .semibold)

    static func statusFont() -> NSFont {
        cachedStatusFont
    }

    static func textColor(alpha: Double) -> NSColor {
        NSColor.white.withAlphaComponent(CGFloat(alpha))
    }

    static let titleHeight: CGFloat = 44

    static let bodyExtent: CGFloat = 456

    static let heroHeight: CGFloat = 116

    static let headerHeight: CGFloat = 44

    static let weekdayHeight: CGFloat = 30

    static let rowHeight: CGFloat = 42

    static let paddingH: CGFloat = 18

    static let gridBottomPadding: CGFloat = 16
}

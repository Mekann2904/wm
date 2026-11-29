import AppKit

enum ClockStyle {
    static let textAlpha = Double(0xFF) / 255.0

    static let labelGap: CGFloat = 4

    static let fontFamily = "Hack Nerd Font"

    static let statusFontSize: CGFloat = 10

    static func statusFont() -> NSFont {
        NSFont(name: fontFamily, size: statusFontSize)
            ?? .systemFont(ofSize: statusFontSize, weight: .semibold)
    }

    static func textColor(alpha: Double) -> NSColor {
        NSColor.white.withAlphaComponent(CGFloat(alpha))
    }
}

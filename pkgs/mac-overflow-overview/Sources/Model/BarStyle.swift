import AppKit
import Foundation

enum BarStyle {
    static let barHeight: Double = 57

    static let backgroundAlpha = 0.0
    static let textAlpha = Double(0xFF) / 255.0

    static func backgroundAlpha(solidBlackWallpaper: Bool) -> Double {
        solidBlackWallpaper ? 1.0 : backgroundAlpha
    }

    static let defaultPadding: CGFloat = 5
    static let labelGap: CGFloat = 4

    static let fontFamily = "Hack Nerd Font"

    static let statusFontSize: CGFloat = 10

    static func statusFont() -> NSFont {
        NSFont(name: fontFamily, size: statusFontSize)
            ?? .systemFont(ofSize: statusFontSize, weight: .semibold)
    }

    static func agentTitleFont() -> NSFont {
        NSFont(name: fontFamily, size: 11)
            ?? .systemFont(ofSize: 11, weight: .semibold)
    }

    static func agentDetailFont() -> NSFont {
        NSFont(name: fontFamily, size: 8)
            ?? .systemFont(ofSize: 8, weight: .medium)
    }

    static func agentStatusFont() -> NSFont {
        NSFont(name: fontFamily, size: 7)
            ?? .systemFont(ofSize: 7, weight: .bold)
    }

    static func textColor(alpha: Double) -> NSColor {
        NSColor.white.withAlphaComponent(CGFloat(alpha))
    }
}

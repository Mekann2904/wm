import AppKit

enum AgentStyle {
    static let fontFamily = "Hack Nerd Font"

    static func titleFont() -> NSFont {
        NSFont(name: fontFamily, size: 11)
            ?? .systemFont(ofSize: 11, weight: .semibold)
    }

    static func detailFont() -> NSFont {
        NSFont(name: fontFamily, size: 8)
            ?? .systemFont(ofSize: 8, weight: .medium)
    }

    static func statusFont() -> NSFont {
        NSFont(name: fontFamily, size: 7)
            ?? .systemFont(ofSize: 7, weight: .bold)
    }
}

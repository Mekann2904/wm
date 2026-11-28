import CapsOverlay
import KittyTint
import Wallpaper
import OverflowKit
import OverflowSelfTests

enum InstalledPlugins {
    static let plugins: [(name: String, daemon: (any OverflowPlugin.Type)?, bar: (any BarPlugin.Type)?)] = [
        (name: "caps-overlay", daemon: CapsOverlay.Feature.self, bar: nil),
        (name: "kitty-tint", daemon: KittyTint.Feature.self, bar: nil),
        (name: "wallpaper", daemon: Wallpaper.Feature.self, bar: nil),
    ]
    static let selfTestSuites: [SelfTestSuite] =
        CapsOverlay.Feature.selfTests +
        Wallpaper.Feature.selfTests
}

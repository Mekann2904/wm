import CapsOverlay
import KittyTint
import Wallpaper
import OverflowKit
import OverflowSelfTests

enum InstalledPlugins {
    static let types: [(name: String, type: any OverflowPlugin.Type)] = [
        (name: "caps-overlay", type: CapsOverlay.Feature.self),
        (name: "kitty-tint", type: KittyTint.Feature.self),
        (name: "wallpaper", type: Wallpaper.Feature.self),
    ]
    static let selfTestSuites: [SelfTestSuite] =
        CapsOverlay.Feature.selfTests +
        Wallpaper.Feature.selfTests
}

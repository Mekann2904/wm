import CapsOverlay
import KittyTint
import Wallpaper
import OverflowKit
import OverflowSelfTests

enum InstalledPlugins {
    static let types: [any OverflowPlugin.Type] = [
        CapsOverlay.Feature.self,
        KittyTint.Feature.self,
        Wallpaper.Feature.self,
    ]
    static let selfTestSuites: [SelfTestSuite] =
        CapsOverlay.Feature.selfTests +
        Wallpaper.Feature.selfTests
}

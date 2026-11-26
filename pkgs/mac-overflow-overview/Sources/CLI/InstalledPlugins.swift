import PluginCapsOverlay
import PluginKittyTint
import PluginWallpaper
import OverflowKit
import OverflowSelfTests

enum InstalledPlugins {
    static let types: [any OverflowPlugin.Type] = [
        PluginCapsOverlay.Feature.self,
        PluginKittyTint.Feature.self,
        PluginWallpaper.Feature.self,
    ]
    static let selfTestSuites: [SelfTestSuite] =
        PluginCapsOverlay.Feature.selfTests +
        PluginWallpaper.Feature.selfTests
}

import OverflowKit

struct CapsOverlaySettings {
    static let defaultBundleIdentifier = "com.vivaldi.Vivaldi"

    var enabled = true
    var bundleIdentifier = defaultBundleIdentifier
    var launchArgument = "--new-window"

    init(_ settings: PluginSettings) {
        enabled = settings.bool("enabled", default: enabled)
        bundleIdentifier = settings.string("bundle-identifier", default: Self.defaultBundleIdentifier)
        if bundleIdentifier.isEmpty {
            settings.fail("bundle-identifier", "`bundle-identifier` is empty; the key keeps its default")
            bundleIdentifier = Self.defaultBundleIdentifier
        }
        launchArgument = settings.string("launch-argument", default: launchArgument)
    }
}

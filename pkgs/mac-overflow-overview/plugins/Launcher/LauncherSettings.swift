import OverflowKit

struct LauncherSettings {
    struct Tap: Equatable {
        var bundleIdentifier = ""
        var argument = ""
        var noMatchArgument = ""

        var isEnabled: Bool { !bundleIdentifier.isEmpty }
    }

    var doubleTap = Tap()
    var tripleTap = Tap()

    init(_ settings: PluginSettings) {
        doubleTap.bundleIdentifier = settings.string("double-tap-bundle-identifier", default: "")
        doubleTap.argument = settings.string("double-tap-argument", default: "")
        doubleTap.noMatchArgument = settings.string("double-tap-no-match-argument", default: "")
        tripleTap.bundleIdentifier = settings.string("triple-tap-bundle-identifier", default: "")
        tripleTap.argument = settings.string("triple-tap-argument", default: "")
        tripleTap.noMatchArgument = settings.string("triple-tap-no-match-argument", default: "")
    }
}

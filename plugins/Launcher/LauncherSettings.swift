import WmCore

struct LauncherSettings {
    struct Tap: Equatable {
        var bundleIdentifier = ""
        var argument = ""
        var noMatchArgument = ""

        var isEnabled: Bool { !bundleIdentifier.isEmpty }
    }

    private(set) var doubleTap = Tap()
    private(set) var tripleTap = Tap()

    init(_ settings: PluginSettings) {
        var before = settings.issues.count
        doubleTap.bundleIdentifier = settings.string("double-tap-bundle-identifier", default: "")
        doubleTap.argument = settings.string("double-tap-argument", default: "")
        doubleTap.noMatchArgument = settings.string("double-tap-no-match-argument", default: "")
        doubleTap.validate("double-tap", settings: settings, previousIssues: before)

        before = settings.issues.count
        tripleTap.bundleIdentifier = settings.string("triple-tap-bundle-identifier", default: "")
        tripleTap.argument = settings.string("triple-tap-argument", default: "")
        tripleTap.noMatchArgument = settings.string("triple-tap-no-match-argument", default: "")
        tripleTap.validate("triple-tap", settings: settings, previousIssues: before)
    }
}

private extension LauncherSettings.Tap {
    mutating func validate(_ prefix: String, settings: PluginSettings, previousIssues: Int) {
        guard settings.issues.count == previousIssues else {
            self = .init()
            return
        }
        guard isEnabled else { return }
        if bundleIdentifier.contains(where: \.isWhitespace) {
            settings.fail("\(prefix)-bundle-identifier", "\(prefix)-bundle-identifier cannot contain whitespace")
        } else if !argument.contains(where: { !$0.isWhitespace }) {
            settings.fail("\(prefix)-argument", "\(prefix)-argument is required when the bundle identifier is set")
        } else {
            return
        }
        self = .init()
    }
}

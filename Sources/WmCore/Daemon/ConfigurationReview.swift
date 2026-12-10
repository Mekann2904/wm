import Foundation

/// What the daemon notes about a configuration when it starts, as one review, so that
/// `wm check-config` reports what the daemon would report without a daemon running.
enum ConfigurationReview {
    struct Review {
        var issues: [ConfigIssue]
        var binds: KeyBindings.Resolved
    }

    /// `linked` names every plugin of the build, which decides the sections that are claimed;
    /// `settings` are the cursors whose reports to include; `commands` are the plugin commands
    /// a bind may name. The order is the daemon's: the file's own issues, the sections no
    /// linked plugin claims, the settings reports, the binds that name no command.
    static func review(
        _ load: ConfigLoad, linked: [String], settings: [PluginSettings], commands: Set<String>
    ) -> Review {
        let binds = KeyBindings.resolve(load.binds, pluginCommands: commands)
        return Review(issues: load.issuesWithPlugins(linked: linked, settings: settings) + binds.issues, binds: binds)
    }
}

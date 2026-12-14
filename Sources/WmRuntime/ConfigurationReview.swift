import Foundation
import WmCore

/// What the daemon notes about a configuration when it starts, as one review, so that
/// `wm check-config` reports what the daemon would report without a daemon running.
package enum ConfigurationReview {
    package struct Review {
        package var issues: [ConfigIssue]
        package var binds: KeyBindings.Resolved
    }

    /// `linked` names every plugin of the build, which decides the sections that are claimed;
    /// `settings` are the cursors whose reports to include; `registry` holds the commands
    /// a bind may name, the same table the daemon dispatches on. The order is the daemon's: the file's own issues, the sections no
    /// linked plugin claims, the settings reports, the binds that name no command.
    package static func review(
        _ load: ConfigLoad, linked: [String], settings: [PluginSettings], registry: CommandRegistry
    ) -> Review {
        let binds = KeyBindings.resolve(load.binds, registry: registry)
        return Review(issues: load.issuesWithPlugins(linked: linked, settings: settings) + binds.issues, binds: binds)
    }
}

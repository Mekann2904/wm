public typealias PluginTable = [(name: String, daemon: (any OverflowPlugin.Type)?, bar: (any BarPlugin.Type)?)]

/// The status-bar host. Core knows this shape only; a build without the bar
/// file set compiles no conformance and the CLI has no `bar` subcommand.
public protocol BarHost {
    static func run(configPath: String, plugins: PluginTable)
}

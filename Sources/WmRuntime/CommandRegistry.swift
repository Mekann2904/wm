import WmCore

/// A command of the daemon that no plugin owns. The raw value is the one spelling of its
/// name, shared by a command line, a bind and an IPC request; the daemon's dispatch switches
/// on the command, so a case added here without a handler does not compile.
package enum CoreCommand: String, CaseIterable {
    case status
    case focus
    case close
    case workspace
    case move
    case moveNodeToWorkspace = "move-node-to-workspace"
    case pan
    case columns
    case grid
    case prepareRestart = "prepare-restart"
    case reloadConfig = "reload-config"

    var arguments: CommandArguments {
        switch self {
        case .status, .close, .prepareRestart, .reloadConfig: return .noWords
        case .focus, .workspace, .move, .moveNodeToWorkspace, .pan, .columns, .grid: return .manyWords
        }
    }

    /// The line `wm usage` prints, in the order the cases are declared.
    package var usage: String {
        switch self {
        case .status: return "status"
        case .focus: return "focus <left|right|up|down|game|window-id>"
        case .close: return "close"
        case .workspace: return "workspace <next|prev|N> [--monitor DISPLAY_ID]"
        case .move: return "move <left|right|up|down>"
        case .moveNodeToWorkspace: return "move-node-to-workspace <N|next|prev> [--follow]"
        case .pan: return "pan <+N|-N>"
        case .columns: return "columns <2|3|4|next|prev> [--monitor DISPLAY_ID]"
        case .grid: return "grid [toggle|on|off] [--monitor DISPLAY_ID]"
        case .prepareRestart: return "prepare-restart"
        case .reloadConfig: return "reload-config"
        }
    }
}

/// Every command a command line, a bind and an IPC request may name, computed once from the
/// installed plugin table: the core commands, and the commands the plugins declare and the
/// rules accept. A refused declaration is reported and leaves no name behind, so the CLI,
/// `check-config` and the daemon refuse the same command for the same reason.
package struct CommandRegistry {
    package struct Plugin {
        package let spec: PluginCommandSpec
        package let owner: String
    }

    package struct Refusal: Equatable {
        package let owner: String
        let usage: String
        let reason: String

        package var line: String { "plugin \(owner): command \"\(usage)\" refused: \(reason)" }
    }

    /// Names the product CLI keeps while one plugin implements each: a core feature that
    /// moved out of the daemon keeps its command name. A build without that plugin refuses
    /// the name as an unknown command.
    package static let movedNames: Set<String> = ["fullscreen", "measure-corners", "zen", "overview", "panel"]

    package static var coreNames: Set<String> { Set(CoreCommand.allCases.map(\.rawValue)) }

    private var plugins: [String: Plugin] = [:]
    /// The accepted plugin commands in link order.
    private var accepted: [Plugin] = []
    /// In declaration order.
    package private(set) var refusals: [Refusal] = []

    package init() {}

    /// `table` names each installed plugin and its daemon type, in link order.
    package init(
        _ table: [(name: String, daemon: (any WmPlugin.Type)?)] = [],
        report: (Refusal) -> Void = { _ in }
    ) {
        for entry in table {
            for spec in entry.daemon?.commands ?? [] {
                declare(spec, owner: entry.name, report: report)
            }
        }
    }

    @discardableResult
    package mutating func declare(
        _ spec: PluginCommandSpec, owner: String, report: (Refusal) -> Void = { _ in }
    ) -> Bool {
        if let reason = refusal(of: spec.name, owner: owner, taken: plugins[spec.name] != nil) {
            let refusal = Refusal(owner: owner, usage: spec.usage, reason: reason)
            refusals.append(refusal)
            report(refusal)
            return false
        }
        let plugin = Plugin(spec: spec, owner: owner)
        plugins[spec.name] = plugin
        accepted.append(plugin)
        return true
    }

    package func command(named name: String) -> Plugin? {
        plugins[name]
    }

    /// The commands the plugins declare that the rules accepted.
    package var names: Set<String> {
        Set(plugins.keys)
    }

    package func isKnown(_ name: String) -> Bool {
        CoreCommand(rawValue: name) != nil || plugins[name] != nil
    }

    /// How many words follow `name` on a command line; nil for a name this build does not answer.
    func argumentRule(for name: String) -> CommandArguments? {
        CoreCommand(rawValue: name)?.arguments ?? plugins[name]?.spec.arguments
    }

    /// Why `arguments` is not a command this build answers, or nil when it is one: an empty
    /// line, an unknown name, or a word the command's rule does not take.
    package func refusal(for arguments: [String]) -> String? {
        guard let name = arguments.first, !name.isEmpty else { return "spells no command" }
        guard let rule = argumentRule(for: name) else { return "is an unknown command" }
        return rule.refusal(for: Array(arguments.dropFirst()))
    }

    /// The request `arguments` spell, or nil when `refusal(for:)` is not nil.
    package func parse(_ arguments: [String]) -> Ipc.Request? {
        guard let name = arguments.first, let rule = argumentRule(for: name), refusal(for: arguments) == nil else {
            return nil
        }
        return Ipc.Request(command: name, args: rule.accepted(Array(arguments.dropFirst())))
    }

    /// The lines of `wm usage`: the core commands in their declared order, then each
    /// accepted plugin command in link order.
    package func usageLines(bar: Bool) -> [String] {
        ["usage: wm [--config PATH] [daemon\(bar ? " | bar" : "") | check-config | <command> ...]"]
            + CoreCommand.allCases.map(\.usage)
            + accepted.map(\.spec.usage)
    }

    private func refusal(of name: String, owner: String, taken: Bool) -> String? {
        if CoreCommand(rawValue: name) != nil {
            return "\(name) is a core command name"
        }
        if Self.movedNames.contains(name) {
            return taken ? "the command name is declared twice" : nil
        }
        let parts = name.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return "a command name is <plugin>:<verb>"
        }
        guard parts[0] == owner else {
            return "a command name starts with the plugin's own name"
        }
        guard !parts[1].isEmpty else {
            return "a command name has a verb after the colon"
        }
        guard parts[1].range(of: "^[a-z0-9-]+$", options: .regularExpression) != nil else {
            return "a verb is lowercase letters, digits and hyphens"
        }
        guard !taken else {
            return "the command name is declared twice"
        }
        return nil
    }
}

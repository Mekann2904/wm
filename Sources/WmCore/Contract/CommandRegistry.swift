import Foundation

/// A command of the daemon that no plugin owns. The raw value is the one spelling of its
/// name, shared by a command line, a bind and an IPC request; the daemon's dispatch switches
/// on the command, so a case added here without a handler does not compile.
enum CoreCommand: String, CaseIterable {
    case status
    case focus
    case close
    case workspace
    case move
    case moveNodeToWorkspace = "move-node-to-workspace"
    case pan
    case columns
    case grid
    case panel
    case prepareRestart = "prepare-restart"
    case reloadConfig = "reload-config"

    /// How many words follow the name on a command line.
    enum Arguments: Equatable {
        /// None. One more word is refused.
        case noWords
        /// At most one. `panel` reads `toggle` when the word is missing.
        case oneWord
        /// The daemon reads the words and answers for a wrong one.
        case manyWords
    }

    var arguments: Arguments {
        switch self {
        case .status, .close, .prepareRestart, .reloadConfig: return .noWords
        case .panel: return .oneWord
        case .focus, .workspace, .move, .moveNodeToWorkspace, .pan, .columns, .grid: return .manyWords
        }
    }

    /// The line `wm usage` prints, in the order the cases are declared.
    var usage: String {
        switch self {
        case .status: return "status"
        case .focus: return "focus <left|right|up|down|window-id>"
        case .close: return "close"
        case .workspace: return "workspace <next|prev|N> [--monitor DISPLAY_ID]"
        case .move: return "move <left|right|up|down>"
        case .moveNodeToWorkspace: return "move-node-to-workspace <N|next|prev> [--follow]"
        case .pan: return "pan <+N|-N>"
        case .columns: return "columns <2|3|4|next|prev> [--monitor DISPLAY_ID]"
        case .grid: return "grid [toggle|on|off] [--monitor DISPLAY_ID]"
        case .panel: return "panel <toggle|on|off|next|prev>"
        case .prepareRestart: return "prepare-restart"
        case .reloadConfig: return "reload-config"
        }
    }
}

/// Every command a command line, a bind and an IPC request may name, computed once from the
/// installed plugin table: the core commands, and the commands the plugins declare and the
/// rules accept. A refused declaration is reported and leaves no name behind, so the CLI,
/// `check-config` and the daemon refuse the same command for the same reason.
struct CommandRegistry {
    struct Plugin {
        let spec: PluginCommandSpec
        let owner: String
    }

    struct Refusal: Equatable {
        let owner: String
        let usage: String
        let reason: String

        var line: String { "plugin \(owner): command \"\(usage)\" refused: \(reason)" }
    }

    /// Names the product CLI keeps while one plugin implements each: a core feature that
    /// moved out of the daemon keeps its command name.
    static let movedNames: Set<String> = ["fullscreen", "measure-corners", "zen", "overview"]

    static var coreNames: Set<String> { Set(CoreCommand.allCases.map(\.rawValue)) }

    private var plugins: [String: Plugin] = [:]
    /// The accepted plugin commands in link order.
    private var accepted: [Plugin] = []
    /// In declaration order.
    private(set) var refusals: [Refusal] = []

    init() {}

    /// `table` names each installed plugin and its daemon type, in link order.
    init(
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
    mutating func declare(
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

    func command(named name: String) -> Plugin? {
        plugins[name]
    }

    /// The commands the plugins declare that the rules accepted.
    var names: Set<String> {
        Set(plugins.keys)
    }

    func isKnown(_ name: String) -> Bool {
        CoreCommand(rawValue: name) != nil || plugins[name] != nil
    }

    /// Why `arguments` is not a command this build answers, or nil when it is one: an empty
    /// line, an unknown name, or a word the command's rule does not take.
    func refusal(for arguments: [String]) -> String? {
        guard let name = arguments.first, !name.isEmpty else { return "spells no command" }
        let words = Array(arguments.dropFirst())
        if let core = CoreCommand(rawValue: name) {
            switch core.arguments {
            case .noWords where !words.isEmpty:
                return "takes no argument"
            case .oneWord where words.count > 1:
                return "takes one argument"
            default:
                return nil
            }
        }
        return plugins[name] == nil ? "is an unknown command" : nil
    }

    /// The request `arguments` spell, or nil when `refusal(for:)` is not nil.
    func parse(_ arguments: [String]) -> Ipc.Request? {
        guard refusal(for: arguments) == nil, let name = arguments.first else { return nil }
        let words = Array(arguments.dropFirst())
        guard let core = CoreCommand(rawValue: name) else { return Ipc.Request(command: name, args: words) }
        switch core.arguments {
        case .noWords: return Ipc.Request(command: name, args: [])
        case .oneWord: return Ipc.Request(command: name, args: [words.first ?? "toggle"])
        case .manyWords: return Ipc.Request(command: name, args: words)
        }
    }

    /// The lines of `wm usage`: the core commands in their declared order, then each
    /// accepted plugin command in link order.
    func usageLines(bar: Bool) -> [String] {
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

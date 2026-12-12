import Foundation

public struct ConfigIssue: Hashable, CustomStringConvertible {
    public let line: Int
    public let section: String
    public let message: String

    public init(line: Int, section: String, message: String) {
        self.line = line
        self.section = section
        self.message = message
    }

    public var description: String {
        "line \(line), [\(section)]: \(message)"
    }
}

public struct ConfigLoad {
    public struct BindLine: Hashable {
        public let line: Int
        public let chord: String
        public let command: String

        public init(line: Int, chord: String, command: String) {
            self.line = line
            self.chord = chord
            self.command = command
        }
    }

    public let config: Config
    public let sections: [String: [String: String]]
    public let binds: [BindLine]
    public let issues: [ConfigIssue]
    let lines: [String: [String: Int]]

    init(
        config: Config = Config(),
        sections: [String: [String: String]] = [:],
        binds: [BindLine] = [],
        lines: [String: [String: Int]] = [:],
        issues: [ConfigIssue] = []
    ) {
        self.config = config
        self.sections = sections
        self.binds = binds
        self.lines = lines
        self.issues = issues
    }

    /// The file at `path`, a missing file being the defaults, or, for a file that cannot be
    /// read, the defaults with the reason as the file's one issue: what the daemon and the bar
    /// start on.
    public static func open(_ path: String) -> ConfigLoad {
        do {
            return try Config.load(path: path)
        } catch {
            return ConfigLoad(issues: [
                ConfigIssue(line: 0, section: "root", message: "cannot read the config file: \(error); using defaults")
            ])
        }
    }
}

public struct ConfigIssueReport: Codable, Equatable {
    public static let lineLimit = 20

    public let count: Int
    public let lines: [String]

    public init(_ issues: [ConfigIssue] = []) {
        let ordered = Self.ordered(issues)
        count = ordered.count
        lines = ordered.prefix(Self.lineLimit).map(\.description)
    }

    public static func ordered(_ issues: [ConfigIssue]) -> [ConfigIssue] {
        issues.enumerated().sorted { left, right in
            let a = left.element.line
            let b = right.element.line
            return a == b ? left.offset < right.offset : a < b
        }.map(\.element)
    }
}

extension ConfigLoad {
    /// The issues a configuration and its plugins carry, in the order they are noted: the
    /// file's own, the sections no linked plugin claims, and each settings cursor's report.
    /// A process that binds keys adds its binds' issues itself.
    func issuesWithPlugins(linked: [String], settings: [PluginSettings]) -> [ConfigIssue] {
        issues + unclaimedSections(plugins: linked) + settings.flatMap(\.report)
    }

    public func unclaimedSections(plugins: [String]) -> [ConfigIssue] {
        // A plugin's section is `[plugin.<name>]` and every table under it.
        func claimed(_ section: String) -> Bool {
            if Config.coreSections.contains(section) || section == "binds" { return true }
            return plugins.contains { section == "plugin.\($0)" || section.hasPrefix("plugin.\($0).") }
        }
        return sections.keys.filter { !claimed($0) }.sorted { left, right in
            let a = lines[left]?[""] ?? 0
            let b = lines[right]?[""] ?? 0
            return a == b ? left < right : a < b
        }.map {
            ConfigIssue(line: lines[$0]?[""] ?? 0, section: $0, message: "section [\($0)] belongs to no installed plugin")
        }
    }

    func settings(for plugin: String) -> PluginSettings {
        PluginSettings.cursor("plugin.\(plugin)", under: "", sections: sections, lines: lines)
    }
}

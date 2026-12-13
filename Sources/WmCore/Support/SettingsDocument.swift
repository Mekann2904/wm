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

    package init(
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
    /// file's own, the sections no linked plugin claims, the parts of a plugin's section the
    /// file names both ways, and each settings cursor's report. A process that binds keys
    /// adds its binds' issues itself.
    package func issuesWithPlugins(linked: [String], settings: [PluginSettings]) -> [ConfigIssue] {
        issues + unclaimedSections(plugins: linked) + aliasedTwice(plugins: linked) + settings.flatMap(\.report)
    }

    public func unclaimedSections(plugins: [String]) -> [ConfigIssue] {
        // A plugin's section is `[plugin.<name>]`, every table under it, and both under its alias.
        func claimed(_ section: String) -> Bool {
            if Config.coreSections.contains(section) || section == "binds" { return true }
            return plugins.contains { Self.ownName(section, of: $0) != nil }
        }
        return sections.keys.filter { !claimed($0) }.sorted(by: precedes).map {
            ConfigIssue(line: lines[$0]?[""] ?? 0, section: $0, message: "section [\($0)] belongs to no installed plugin")
        }
    }

    /// Whether `left`'s header stands before `right`'s in the file; of two headers the file
    /// does not number, the lesser name comes first.
    private func precedes(_ left: String, _ right: String) -> Bool {
        let a = lines[left]?[""] ?? 0
        let b = lines[right]?[""] ?? 0
        return a == b ? left < right : a < b
    }

    /// The plugin's own name of `section` when it belongs to plugin `plugin`: the section itself
    /// when the file wrote it under `plugin.<name>`, or the same part under the alias, which
    /// `under` then names.
    private static func ownName(_ section: String, of plugin: String) -> (under: String, own: String)? {
        let target = pluginSection(plugin)
        if section == target || section.hasPrefix(target + ".") { return (target, section) }
        for (alias, canonical) in Config.sectionAliases where canonical == target {
            if section == alias || section.hasPrefix(alias + ".") {
                return (alias, target + section.dropFirst(alias.count))
            }
        }
        return nil
    }

    /// The sections the file wrote under an alias of `plugin`'s section, each with its own name.
    private func aliasedParts(of plugin: String) -> [(alias: String, own: String)] {
        sections.keys.compactMap { section in
            guard let part = Self.ownName(section, of: plugin), part.under != Self.pluginSection(plugin) else { return nil }
            return (section, part.own)
        }
    }

    /// A part of a plugin's section the file names both ways, `[panel]` and `[plugin.panel]`:
    /// the plugin's own name is read, and the alias is reported once, at its line.
    func aliasedTwice(plugins: [String]) -> [ConfigIssue] {
        let twice = plugins.flatMap { aliasedParts(of: $0) }.filter { sections[$0.own] != nil }
        return twice.sorted { precedes($0.alias, $1.alias) }.map {
            ConfigIssue(
                line: lines[$0.alias]?[""] ?? 0, section: $0.alias,
                message: "section [\($0.alias)] is another name of [\($0.own)]; the file names both")
        }
    }

    /// The plugin's section as its cursor reads it: what the file wrote under an alias is read
    /// under the section's own name, and `spelled` names each such section as the file did. A
    /// part the file names both ways stays as `[plugin.<name>]` wrote it.
    private func pluginFile(for plugin: String) -> (sections: [String: [String: String]], lines: [String: [String: Int]], spelled: [String: String]) {
        var sections = self.sections
        var lines = self.lines
        var spelled: [String: String] = [:]
        for part in aliasedParts(of: plugin) where sections[part.own] == nil {
            sections[part.own] = self.sections[part.alias]
            lines[part.own] = self.lines[part.alias]
            spelled[part.own] = part.alias
        }
        return (sections, lines, spelled)
    }

    package func settings(for plugin: String) -> PluginSettings {
        let file = pluginFile(for: plugin)
        return PluginSettings.cursor(
            Self.pluginSection(plugin), under: "", sections: file.sections, lines: file.lines, spelled: file.spelled)
    }

    /// The section that is plugin `plugin`'s own.
    private static func pluginSection(_ plugin: String) -> String {
        "plugin.\(plugin)"
    }
}

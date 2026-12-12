import Foundation

/// A plugin's section of the configuration: the keys it asks for are read, the others are
/// reported, and a table under the section is read once the plugin asks for its tables.
public final class PluginSettings {
    public let name: String
    private let section: [String: String]
    private var reads: Set<String> = []
    /// The tables under this section the plugin asked for, by name.
    private var tablesRead: Set<String> = []
    public private(set) var issues: [ConfigIssue] = []
    public var line: (_ key: String) -> Int
    private let headerLine: Int
    /// The tables directly under this section, in file order.
    private let subtables: [PluginSettings]
    /// The name of the table this section is, under the plugin's own section; empty there.
    private let table: String

    private init(
        name: String, table: String, section: [String: String], headerLine: Int, lines: [String: Int],
        subtables: [PluginSettings]
    ) {
        self.name = name
        self.table = table
        self.section = section
        self.headerLine = headerLine
        self.subtables = subtables
        line = { lines[$0] ?? headerLine }
    }

    /// A cursor over `section`, with `tables` under it in file order: `"app.1"` names
    /// `[plugin.<plugin>.app.1]`.
    public static func fixture(
        _ section: [String: String], tables: [(name: String, keys: [String: String])] = [], plugin: String = "tabs"
    ) -> PluginSettings {
        let name = "plugin.\(plugin)"
        var sections = [name: section]
        var lines: [String: [String: Int]] = [:]
        for (index, table) in tables.enumerated() {
            let header = index + 2
            sections["\(name).\(table.name)"] = table.keys
            lines["\(name).\(table.name)"] = ["": header]
                .merging(table.keys.keys.enumerated().map { ($1, header + $0 + 1) }) { first, _ in first }
        }
        return cursor(name, under: "", sections: sections, lines: lines)
    }

    /// The cursor of `name` and of the tables under it, in file order: a table's parent is the
    /// nearest section above it, so `[plugin.p.app.1]` is a table of `[plugin.p]` whether or not
    /// the file names `[plugin.p.app]`.
    static func cursor(
        _ name: String, under table: String, sections: [String: [String: String]], lines: [String: [String: Int]]
    ) -> PluginSettings {
        let prefix = name + "."
        let below = sections.keys.filter { section in
            guard section.hasPrefix(prefix) else { return false }
            let parts = section.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
            return (1..<parts.count).allSatisfy { depth in sections[prefix + parts[..<depth].joined(separator: ".")] == nil }
        }
        func header(_ section: String) -> Int { lines[section]?[""] ?? 0 }
        let children = below.sorted { left, right in
            let a = header(left)
            let b = header(right)
            return a == b ? left < right : a < b
        }.map { child in
            let part = String(child.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)[0])
            return cursor(child, under: table.isEmpty ? part : table, sections: sections, lines: lines)
        }
        return PluginSettings(
            name: name, table: table, section: sections[name] ?? [:], headerLine: header(name),
            lines: lines[name] ?? [:], subtables: children)
    }

    /// The tables named `<table>.<something>` under this section, in file order. A table the
    /// plugin never asks for is reported as not read.
    public func tables(under table: String) -> [PluginSettings] {
        tablesRead.insert(table)
        return subtables.filter { $0.table == table }
    }

    public var read: Set<String> {
        reads
    }

    public var unread: Set<String> {
        Set(section.keys).subtracting(reads)
    }

    public func bool(_ key: String, default fallback: Bool) -> Bool {
        guard let raw = section[key] else { return fallback }
        reads.insert(key)
        guard let value = Config.boolValue(raw) else { return rejected(key, raw, fallback) }
        return value
    }

    public func int(_ key: String, default fallback: Int) -> Int {
        guard let raw = section[key] else { return fallback }
        reads.insert(key)
        guard let value = Config.intValue(raw) else { return rejected(key, raw, fallback) }
        return value
    }

    public func double(_ key: String, default fallback: Double) -> Double {
        guard let raw = section[key] else { return fallback }
        reads.insert(key)
        guard let value = Config.doubleValue(raw) else { return rejected(key, raw, fallback) }
        return value
    }

    public func string(_ key: String, default fallback: String) -> String {
        guard let raw = section[key] else { return fallback }
        reads.insert(key)
        guard let value = Config.stringValue(raw) else { return rejected(key, raw, fallback) }
        return value
    }

    public func stringArray(_ key: String, default fallback: [String]) -> [String] {
        guard let raw = section[key] else { return fallback }
        reads.insert(key)
        guard let value = Config.stringArrayValue(raw) else { return rejected(key, raw, fallback) }
        return value
    }

    /// What is wrong or unread in this section and in the tables the plugin asked for, by line; a
    /// table it never asked for is one line.
    public var report: [ConfigIssue] {
        var seen: Set<ConfigIssue> = []
        let unreadKeys = unread.map { key in
            ConfigIssue(line: line(key), section: name, message: Self.unreadMessage(key, in: name))
        }
        let unreadTables = subtables.filter { !tablesRead.contains($0.table) }.map {
            ConfigIssue(line: $0.headerLine, section: $0.name, message: "table [\($0.name)] was not read")
        }
        let readTables = subtables.filter { tablesRead.contains($0.table) }.flatMap(\.report)
        return ConfigIssueReport.ordered(issues + unreadKeys + unreadTables + readTables)
            .filter { seen.insert($0).inserted }
    }

    private static func unreadMessage(_ key: String, in section: String) -> String {
        guard let owner = Config.soleOwner(of: key, outside: section) else {
            return "key `\(key)` was not read"
        }
        return "key `\(key)` was not read; the key belongs to \(owner)"
    }

    public func fail(_ key: String, _ message: String) {
        issues.append(ConfigIssue(line: line(key), section: name, message: message))
    }

    private func rejected<Value>(_ key: String, _ raw: String, _ fallback: Value) -> Value {
        fail(key, "invalid value `\(raw)` for `\(key)`; the key keeps its default")
        return fallback
    }
}

import Foundation

/// A plugin's section of the configuration: the keys it asks for are read, the others are
/// reported, and a table under the section is read once the plugin asks for its tables.
public final class PluginSettings {
    /// The section's own name, `[plugin.<name>]`.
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
    /// The section as the file spells it, which is another name of `name` for a section read
    /// through a plugin's alias.
    private let spelled: String

    private init(
        name: String, spelled: String, table: String, section: [String: String], headerLine: Int, lines: [String: Int],
        subtables: [PluginSettings]
    ) {
        self.name = name
        self.spelled = spelled
        self.table = table
        self.section = section
        self.headerLine = headerLine
        self.subtables = subtables
        line = { lines[$0] ?? headerLine }
    }

    /// A cursor over `section`, with `tables` under it in file order: `"app.1"` names
    /// `[plugin.<plugin>.app.1]`. The lines are those of the file that holds them: the section's
    /// header on line 1, its keys in name order, then each table's header and its keys.
    public static func fixture(
        _ section: [String: String], tables: [(name: String, keys: [String: String])] = [], plugin: String = "tabs"
    ) -> PluginSettings {
        let name = "plugin.\(plugin)"
        var sections = [name: section]
        var lines: [String: [String: Int]] = [name: ["": 1]]
        var number = 2
        for key in section.keys.sorted { $0 < $1 } {
            lines[name]?[key] = number
            number += 1
        }
        for (table, values) in tables {
            let place = "\(name).\(table)"
            sections[place] = values
            lines[place] = ["": number]
            number += 1
            for key in values.keys.sorted { $0 < $1 } {
                lines[place]?[key] = number
                number += 1
            }
        }
        return cursor(name, under: "", sections: sections, lines: lines)
    }

    /// The cursor of `name` and of the tables under it, in file order. The first part under the
    /// section names the table: `[plugin.p.app.1]` is a table of `[plugin.p]` under `app` whether
    /// or not the file names `[plugin.p.app]`, which is the same table written as one, so a
    /// table's entries hang under the section and never under the table named above them. A
    /// deeper part makes a table of the entry above it. `spelled` names a section as the file did;
    /// `depth` is `name`'s under the plugin's own section.
    static func cursor(
        _ name: String, under table: String, depth: Int = 0, sections: [String: [String: String]],
        lines: [String: [String: Int]], spelled: [String: String] = [:]
    ) -> PluginSettings {
        let prefix = name + "."
        let below = sections.keys.filter { section in
            guard section.hasPrefix(prefix) else { return false }
            let parts = section.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
            if depth + parts.count == 2 { return depth == 0 }
            return (1..<parts.count).allSatisfy { level in
                sections[prefix + parts[..<level].joined(separator: ".")] == nil
            }
        }
        func header(_ section: String) -> Int { lines[section]?[""] ?? 0 }
        let children = below.sorted { left, right in
            let a = header(left)
            let b = header(right)
            return a == b ? left < right : a < b
        }.map { child in
            let parts = child.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
            return cursor(
                child, under: table.isEmpty ? String(parts[0]) : table, depth: depth + parts.count, sections: sections, lines: lines,
                spelled: spelled)
        }
        return PluginSettings(
            name: name, spelled: spelled[name] ?? name, table: table, section: sections[name] ?? [:],
            headerLine: header(name), lines: lines[name] ?? [:], subtables: children)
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
        guard let text = asked(key) else { return fallback }
        guard let parsed = Config.boolValue(text) else { return rejected(key, text, fallback) }
        return parsed
    }

    public func int(_ key: String, default fallback: Int) -> Int {
        int(key, fallback, nil)
    }

    /// `key` inside `bounds`; a value outside is reported with the key's line and keeps the default.
    public func int(_ key: String, default fallback: Int, in bounds: ClosedRange<Int>) -> Int {
        int(key, fallback, bounds)
    }

    private func int(_ key: String, _ fallback: Int, _ bounds: ClosedRange<Int>?) -> Int {
        guard let text = asked(key) else { return fallback }
        guard let parsed = Config.intValue(text) else { return rejected(key, text, fallback) }
        if let bounds, !bounds.contains(parsed) { return outside(key, parsed, bounds, fallback, String.init) }
        return parsed
    }

    public func double(_ key: String, default fallback: Double) -> Double {
        double(key, fallback, nil)
    }

    /// `key` inside `bounds`; a value outside is reported with the key's line and keeps the default.
    public func double(_ key: String, default fallback: Double, in bounds: ClosedRange<Double>) -> Double {
        double(key, fallback, bounds)
    }

    private func double(_ key: String, _ fallback: Double, _ bounds: ClosedRange<Double>?) -> Double {
        guard let text = asked(key) else { return fallback }
        guard let parsed = Config.doubleValue(text) else { return rejected(key, text, fallback) }
        if let bounds, !bounds.contains(parsed) { return outside(key, parsed, bounds, fallback, Config.describe) }
        return parsed
    }

    public func string(_ key: String, default fallback: String) -> String {
        guard let text = asked(key) else { return fallback }
        guard let parsed = Config.stringValue(text) else { return rejected(key, text, fallback) }
        return parsed
    }

    public func stringArray(_ key: String, default fallback: [String]) -> [String] {
        guard let text = asked(key) else { return fallback }
        guard let parsed = Config.stringArrayValue(text) else { return rejected(key, text, fallback) }
        return parsed
    }

    /// The key's text, and a note that the plugin asked for it.
    private func asked(_ key: String) -> String? {
        guard let text = section[key] else { return nil }
        reads.insert(key)
        return text
    }

    private func outside<Number: Comparable>(
        _ key: String, _ parsed: Number, _ bounds: ClosedRange<Number>, _ fallback: Number, _ text: (Number) -> String
    ) -> Number {
        fail(key, "`\(key)` = \(text(parsed)) is outside \(text(bounds.lowerBound))...\(text(bounds.upperBound)); the key keeps its default")
        return fallback
    }

    /// What is wrong or unread in this section and in the tables the plugin asked for, by line; a
    /// table it never asked for is one line.
    public var report: [ConfigIssue] {
        var seen: Set<ConfigIssue> = []
        let unreadKeys = unread.map { key in
            ConfigIssue(line: line(key), section: spelled, message: Self.unreadMessage(key, in: name))
        }
        let unreadTables = subtables.filter { !tablesRead.contains($0.table) }.map {
            ConfigIssue(line: $0.headerLine, section: $0.spelled, message: "table [\($0.spelled)] was not read")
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

    /// Notes what is wrong with `key`, at its line.
    public func fail(_ key: String, _ message: String) {
        issues.append(ConfigIssue(line: line(key), section: spelled, message: message))
    }

    /// Notes what is wrong with this section or table as a whole, at its header.
    public func reject(_ message: String) {
        issues.append(ConfigIssue(line: headerLine, section: spelled, message: message))
    }

    private func rejected<Value>(_ key: String, _ raw: String, _ fallback: Value) -> Value {
        fail(key, "invalid value `\(raw)` for `\(key)`; the key keeps its default")
        return fallback
    }
}

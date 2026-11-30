import Foundation

public final class PluginSettings {
    public let name: String
    private let section: [String: String]
    private var reads: Set<String> = []
    public private(set) var issues: [ConfigIssue] = []
    public var line: (_ key: String) -> Int = { _ in 0 }

    init(name: String, section: [String: String]) {
        self.name = name
        self.section = section
    }

    public static func fixture(_ section: [String: String], plugin: String = "tabs") -> PluginSettings {
        PluginSettings(name: "plugin.\(plugin)", section: section)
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

    public var report: [ConfigIssue] {
        var seen: Set<ConfigIssue> = []
        let byLine = unread.sorted { left, right in
            let a = line(left)
            let b = line(right)
            return a == b ? left < right : a < b
        }
        return (issues + byLine.map { key in
            ConfigIssue(line: line(key), section: name, message: Self.unreadMessage(key, in: name))
        }).filter { seen.insert($0).inserted }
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

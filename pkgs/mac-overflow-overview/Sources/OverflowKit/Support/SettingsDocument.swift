import Foundation

public struct ConfigIssue: Equatable, CustomStringConvertible {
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
    public let config: Config
    public let sections: [String: [String: String]]
    public let issues: [ConfigIssue]
    let lines: [String: [String: Int]]

    init(
        config: Config = Config(),
        sections: [String: [String: String]] = [:],
        lines: [String: [String: Int]] = [:],
        issues: [ConfigIssue] = []
    ) {
        self.config = config
        self.sections = sections
        self.lines = lines
        self.issues = issues
    }
}

public struct ConfigIssueReport: Codable, Equatable {
    public static let lineLimit = 20

    public let count: Int
    public let lines: [String]

    public init(_ issues: [ConfigIssue]) {
        count = issues.count
        lines = issues.prefix(Self.lineLimit).map(\.description)
    }
}

extension ConfigLoad {
    func settings(for plugin: String) -> PluginSettings {
        let name = "plugin.\(plugin)"
        let lines = lines[name] ?? [:]
        let settings = PluginSettings(name: name, section: sections[name] ?? [:])
        settings.line = { lines[$0] ?? 0 }
        return settings
    }
}

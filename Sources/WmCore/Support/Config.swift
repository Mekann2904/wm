import Foundation

public enum WorkspaceSwitch: String, Equatable {
    case cover
    case drain
}

public struct Config: Equatable {
    public struct BorderConfig: Equatable {
        public var size: Double = 3
        public var activeColor = "#7aa2f7"
        public var activeColorSecondary = "#bb9af7"
        public var activeAngle: Double = 45
        public var inactiveColor = "#292e42"
        public var cornerRadius: Double = 10
        public var cornerRadiusOverrides: [String: Double] = [:]

        public init() {}
    }

    public var visibleColumns: Int = 2
    public var innerGap: Double = 8
    public var outerGap: Double = 8
    public var animationDurationMs: Double = 0
    public var windowsMove = true
    public var workspaceSwitch = WorkspaceSwitch.cover
    public var overviewMaximumScale: Double = 0.9
    public var overviewSidebarBackground = "#141414"
    public var captureFrameIntervalMs: Double = 33

    public var border = BorderConfig()
    package var windowRules: [WindowRule] = []


    public init() {}

    public static func load(path: String) throws -> ConfigLoad {
        guard FileManager.default.fileExists(atPath: path) else { return ConfigLoad() }
        return parse(try String(contentsOfFile: path, encoding: .utf8))
    }

    public static func parse(_ text: String) -> ConfigLoad {
        let text = text.first == "\u{FEFF}" ? text.dropFirst() : text[...]
        var config = Config()
        var sections: [String: [String: String]] = [:]
        var binds: [ConfigLoad.BindLine] = []
        var lines: [String: [String: Int]] = [:]
        var issues: [ConfigIssue] = []
        var section = ""
        var skipping = false

        for (index, rawLine) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let number = index + 1
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }

            if line.hasPrefix("[") {
                switch header(headerText(line)) {
                case let .malformed(name, reason):
                    issues.append(ConfigIssue(line: number, section: name, message: reason))
                    skipping = true
                case let .core(name):
                    section = name
                    skipping = false
                    lines[name, default: [:]][""] = number
                case let .stored(name):
                    if name.hasPrefix("window.rule."), sections[name] != nil {
                        issues.append(ConfigIssue(line: number, section: name, message: "duplicate window rule"))
                    }
                    section = name
                    skipping = false
                    sections[name] = sections[name] ?? [:]
                    lines[name, default: [:]][""] = number
                }
                continue
            }

            guard !skipping else { continue }
            guard let separator = keyValueSeparator(in: line),
                !line[..<separator].trimmingCharacters(in: .whitespaces).isEmpty
            else {
                issues.append(ConfigIssue(
                    line: number,
                    section: issueSection(section),
                    message: "cannot parse `\(line)` as `key = value`"
                ))
                continue
            }
            let key = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
            let rawValue = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            let value = stripComment(rawValue)

            if !coreSections.contains(section) {
                if section.hasPrefix("window.rule."), sections[section]?[key] != nil {
                    issues.append(ConfigIssue(line: number, section: section, message: "duplicate rule key \(key)"))
                }
                sections[section, default: [:]][key] = value
                lines[section, default: [:]][key] = number
                if section == "binds" {
                    binds.append(ConfigLoad.BindLine(line: number, chord: key, command: value))
                }
                continue
            }
            guard let spec = schema.first(where: { $0.section == section && ($0.key == key || $0.key == nil) }) else {
                issues.append(unknownKey(section, key, number))
                continue
            }
            if spec.set(key, value, &config) {
                lines[section, default: [:]][key] = number
            } else {
                issues.append(invalidValue(section, key, value, number))
            }
        }

        let rules = sections.keys.filter { $0.hasPrefix("window.rule.") }
            .sorted { (lines[$0]?[""] ?? 0) < (lines[$1]?[""] ?? 0) }
        for name in rules {
            let values = sections.removeValue(forKey: name) ?? [:]
            guard !issues.contains(where: { $0.section == name }) else { continue }
            let table = PluginSettings.cursor(name, under: "rule", sections: [name: values], lines: lines)
            if name.split(separator: ".").count != 3 {
                table.reject("use [window.rule.<name>] with a single name")
            }
            if let rule = WindowRule(table) { config.windowRules.append(rule) }
            issues += table.report
        }
        issues += config.validate(lines)
        return ConfigLoad(config: config, sections: sections, binds: binds, lines: lines, issues: issues)
    }

    private typealias Field<Value> = WritableKeyPath<Config, Value>

    private struct KeySpec {
        let section: String
        let key: String?
        let set: (_ key: String, _ value: String, _ config: inout Config) -> Bool

        init(
            _ section: String,
            _ key: String?,
            _ set: @escaping (_ key: String, _ value: String, _ config: inout Config) -> Bool
        ) {
            self.section = section
            self.key = key
            self.set = set
        }
    }

    private static func key<Value>(
        _ section: String,
        _ key: String,
        _ path: WritableKeyPath<Config, Value>,
        _ parse: @escaping (String) -> Value?
    ) -> KeySpec {
        KeySpec(section, key) { _, value, config in
            guard let parsed = parse(value) else { return false }
            config[keyPath: path] = parsed
            return true
        }
    }

    private static let schema: [KeySpec] = [
        key("", "visible-columns", \Config.visibleColumns, intValue),
        key("layout", "inner-gap", \Config.innerGap, doubleValue),
        key("layout", "outer-gap", \Config.outerGap, doubleValue),
        key("border", "size", \Config.border.size, doubleValue),
        key("border", "active-color", \Config.border.activeColor, stringValue),
        key("border", "active-color-secondary", \Config.border.activeColorSecondary, stringValue),
        key("border", "active-angle", \Config.border.activeAngle, doubleValue),
        key("border", "inactive-color", \Config.border.inactiveColor, stringValue),
        key("border", "corner-radius", \Config.border.cornerRadius, doubleValue),
        KeySpec("border.corner-radius-overrides", nil) { key, value, config in
            guard let name = unquoted(key), let parsed = doubleValue(value) else { return false }
            config.border.cornerRadiusOverrides[name] = parsed
            return true
        },
        key("animation", "duration-ms", \Config.animationDurationMs, doubleValue),
        key("animation", "windows-move", \Config.windowsMove, boolValue),
        key("animation", "workspace-switch", \Config.workspaceSwitch, workspaceSwitchValue),
        key("overview", "maximum-scale", \Config.overviewMaximumScale, doubleValue),
        key("overview", "sidebar-background", \Config.overviewSidebarBackground, stringValue),
        key("capture", "frame-interval-ms", \Config.captureFrameIntervalMs, doubleValue),
    ]

    package static let coreSections: Set<String> = Set(schema.map(\.section))

    /// The older name of a plugin's section: a file may write `[panel]` for `[plugin.panel]` and
    /// `[panel.<table>]` for a table under it. It counts only while the plugin is linked; without
    /// it `[panel]` is a section no installed plugin claims. `core.panel` of the nix settings is
    /// rendered through the same table.
    static let sectionAliases: [String: String] = ["panel": "plugin.panel"]

    private enum Header {
        case core(String)
        case stored(String)
        case malformed(String, String)
    }

    /// `[layout] # gaps` is the `[layout]` header with a comment after it, and the comment may
    /// hold brackets of its own, as `[layout] # [0..100]`; the header ends at its first one. A
    /// line whose first bracket is followed by anything else stays as written, so `[layout` is
    /// still malformed.
    static func headerText(_ line: String) -> String {
        guard let close = line.firstIndex(of: "]") else { return line }
        let rest = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
        guard rest.hasPrefix("#") else { return line }
        return String(line[...close])
    }

    private static func header(_ line: String) -> Header {
        guard line.hasSuffix("]"), line.count > 2 else {
            return .malformed("root", "cannot parse `\(line)` as a section header")
        }
        let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        if name.split(separator: ".", omittingEmptySubsequences: false).contains("") {
            return .malformed(name, "wrongly named section [\(name)]: a section name has no empty part")
        }
        return coreSections.contains(name) ? .core(name) : .stored(name)
    }

    private static func issueSection(_ section: String) -> String {
        section.isEmpty ? "root" : section
    }

    private static func invalidValue(_ section: String, _ key: String, _ value: String, _ line: Int) -> ConfigIssue {
        ConfigIssue(
            line: line,
            section: issueSection(section),
            message: "invalid value `\(value)` for `\(key)`; the line is skipped"
        )
    }

    private static func unknownKey(_ section: String, _ key: String, _ line: Int) -> ConfigIssue {
        if let owner = soleOwner(of: key, outside: section) {
            return ConfigIssue(
                line: line,
                section: issueSection(section),
                message: "unknown key `\(key)` in [\(issueSection(section))]; the key belongs to \(owner)"
            )
        }
        return ConfigIssue(
            line: line,
            section: issueSection(section),
            message: "unknown key `\(key)` in [\(issueSection(section))]"
        )
    }

    static func soleOwner(of key: String, outside section: String) -> String? {
        var owners = schema.filter { $0.key == key }.map(\.section)
        owners.removeAll { $0 == section }
        guard owners.count == 1, let owner = owners.first else { return nil }
        return owner.isEmpty ? "the root section" : "[\(owner)]"
    }

    /// The `=` that ends the key: the first one outside the key's quotes, so `"A=B" = 12` has
    /// the key `A=B`. A key is quoted only where it begins, so an apostrophe inside an unquoted
    /// key (`don't`) opens nothing.
    private static func keyValueSeparator(in line: String) -> String.Index? {
        var quote: Character?
        var escaped = false
        for index in line.indices {
            let character = line[index]
            if escaped {
                escaped = false
            } else if character == "\\", quote != nil {
                escaped = true
            } else if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'", index == line.startIndex {
                quote = character
            } else if character == "=" {
                return index
            }
        }
        return nil
    }

    // A '#' ends the value unless it sits inside the value's own quotes or brackets.
    private static func stripComment(_ value: String) -> String {
        var depth = 0
        var quote: Character?
        var escaped = false
        for index in value.indices {
            let character = value[index]
            if escaped {
                escaped = false
            } else if character == "\\", quote != nil {
                escaped = true
            } else if let open = quote {
                if character == open { quote = nil }
            } else {
                switch character {
                case "\"", "'":
                    quote = character
                case "[":
                    depth += 1
                case "]":
                    depth = max(0, depth - 1)
                case "#" where depth == 0:
                    return String(value[..<index]).trimmingCharacters(in: .whitespaces)
                default:
                    break
                }
            }
        }
        return value
    }

    /// A double-quoted key is a JSON string, read as the renderer writes it (`"com.a\"b"`
    /// is `com.a"b`); a single-quoted key keeps its inner text; any other key is itself.
    package static func unquoted(_ key: String) -> String? {
        if key.hasPrefix("\"") { return stringValue(key) }
        if key.hasPrefix("'") && key.hasSuffix("'") && key.count > 1 {
            return String(key.dropFirst().dropLast())
        }
        return key.isEmpty ? nil : key
    }

    static func boolValue(_ text: String) -> Bool? {
        switch text {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }

    static func intValue(_ text: String) -> Int? {
        Int(text)
    }

    static func doubleValue(_ text: String) -> Double? {
        guard let parsed = Double(text), parsed.isFinite else { return nil }
        return parsed
    }

    private static let jsonDecoder = JSONDecoder()

    static func stringValue(_ text: String) -> String? {
        let utf8 = text.utf8
        if utf8.count >= 2, utf8.first == 0x22, utf8.last == 0x22 {
            var plain = true
            var index = utf8.index(after: utf8.startIndex)
            let last = utf8.index(before: utf8.endIndex)
            while index < last {
                let byte = utf8[index]
                if byte == 0x5C || byte == 0x22 || byte < 0x20 {
                    plain = false
                    break
                }
                utf8.formIndex(after: &index)
            }
            if plain {
                return String(text[text.index(after: text.startIndex)..<text.index(before: text.endIndex)])
            }
        }
        guard let data = text.data(using: .utf8),
            let parsed = try? jsonDecoder.decode(String.self, from: data)
        else { return nil }
        return parsed
    }

    static func workspaceSwitchValue(_ text: String) -> WorkspaceSwitch? {
        stringValue(text).flatMap(WorkspaceSwitch.init(rawValue:))
    }

    static func stringArrayValue(_ text: String) -> [String]? {
        guard let data = text.data(using: .utf8),
            let parsed = try? jsonDecoder.decode([String].self, from: data)
        else { return nil }
        return parsed
    }

    private mutating func reset<Value>(_ path: WritableKeyPath<Config, Value>) {
        self[keyPath: path] = Config()[keyPath: path]
    }

    private static func show(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
    }

    /// A number as an issue's text writes it: a double that is a whole number has no `.0`.
    static func describe(_ value: Double) -> String {
        show(value)
    }

    static func describe(_ value: Int) -> String {
        String(value)
    }

    /// The longest animation a key may ask for, in milliseconds. The kernel's latency policy
    /// holds the same bound; the kit's latency suite holds the two equal.
    package static let maximumAnimationDurationMs: Double = 100

    private mutating func validate(_ lines: [String: [String: Int]]) -> [ConfigIssue] {
        var issues: [ConfigIssue] = []
        func line(_ section: String, _ key: String) -> Int? {
            lines[section == "root" ? "" : section]?[key]
        }
        func fail(_ section: String, _ key: String, _ detail: String) {
            issues.append(ConfigIssue(line: line(section, key) ?? 0, section: section, message: "`\(key)` \(detail)"))
        }
        func atLeast(_ section: String, _ key: String, _ value: Double, _ minimum: Double, _ path: Field<Double>) {
            guard value < minimum else { return }
            fail(section, key, "= \(Self.show(value)) is below \(Self.show(minimum)); the key keeps its default")
            reset(path)
        }
        func color(_ section: String, _ key: String, _ hex: String, _ path: Field<String>) {
            guard Self.rgbaHex(hex) == nil else { return }
            fail(section, key, "= `\(hex)` is not a #rrggbb or #rrggbbaa color; the key keeps its default")
            reset(path)
        }

        if !(2...4).contains(visibleColumns) {
            fail("root", "visible-columns", "= \(visibleColumns) is outside 2...4; the key keeps its default")
            reset(\.visibleColumns)
        }
        atLeast("layout", "inner-gap", innerGap, 0, \.innerGap)
        atLeast("layout", "outer-gap", outerGap, 0, \.outerGap)
        atLeast("border", "size", border.size, 0, \.border.size)
        atLeast("border", "corner-radius", border.cornerRadius, 0, \.border.cornerRadius)
        let overrides = lines["border.corner-radius-overrides"] ?? [:]
        for (name, radius) in border.cornerRadiusOverrides.sorted(by: { $0.key < $1.key })
        where name.isEmpty || radius < 0 {
            let detail = name.isEmpty ? "has an empty name" : "= \(Self.show(radius)) is below 0"
            issues.append(ConfigIssue(
                line: overrides.compactMap { Self.unquoted($0.key) == name ? $0.value : nil }.max() ?? 0,
                section: "border.corner-radius-overrides",
                message: "`\(name)` \(detail); the override is dropped"
            ))
            border.cornerRadiusOverrides[name] = nil
        }
        color("border", "active-color", border.activeColor, \.border.activeColor)
        color("border", "active-color-secondary", border.activeColorSecondary, \.border.activeColorSecondary)
        color("border", "inactive-color", border.inactiveColor, \.border.inactiveColor)
        let longest = Self.show(Self.maximumAnimationDurationMs)
        if animationDurationMs < 0 || animationDurationMs > Self.maximumAnimationDurationMs {
            let value = Self.show(animationDurationMs)
            fail("animation", "duration-ms", "= \(value) is outside 0...\(longest); the key keeps its default")
            reset(\.animationDurationMs)
        }
        if !(0 < overviewMaximumScale && overviewMaximumScale <= 1) {
            let value = Self.show(overviewMaximumScale)
            fail("overview", "maximum-scale", "= \(value) is outside (0, 1]; the key keeps its default")
            reset(\.overviewMaximumScale)
        }
        color("overview", "sidebar-background", overviewSidebarBackground, \.overviewSidebarBackground)
        atLeast("capture", "frame-interval-ms", captureFrameIntervalMs, 8, \.captureFrameIntervalMs)
        return issues
    }

    public var bezier: BezierCurve {
        .default()
    }

    public static func rgbaHex(_ string: String) -> (red: Double, green: Double, blue: Double, alpha: Double)? {
        @inline(__always)
        func hexNibble(_ byte: UInt8) -> UInt32? {
            if byte >= 48 && byte <= 57 { return UInt32(byte - 48) }
            if byte >= 97 && byte <= 102 { return UInt32(byte - 87) }
            if byte >= 65 && byte <= 70 { return UInt32(byte - 55) }
            return nil
        }
        let utf8 = string.utf8
        var index = utf8.startIndex
        let end = utf8.endIndex
        guard index < end else { return nil }
        if utf8[index] == 35 { utf8.formIndex(after: &index) }
        let count = utf8.distance(from: index, to: end)
        guard count == 6 || count == 8 else { return nil }
        var value: UInt32 = 0
        while index < end {
            guard let nibble = hexNibble(utf8[index]) else { return nil }
            value = (value << 4) | nibble
            utf8.formIndex(after: &index)
        }
        let inv255 = 1.0 / 255.0
        if count == 8 {
            return (
                Double((value >> 24) & 0xFF) * inv255,
                Double((value >> 16) & 0xFF) * inv255,
                Double((value >> 8) & 0xFF) * inv255,
                Double(value & 0xFF) * inv255
            )
        }
        return (
            Double((value >> 16) & 0xFF) * inv255,
            Double((value >> 8) & 0xFF) * inv255,
            Double(value & 0xFF) * inv255,
            1.0
        )
    }
}

import Foundation

public struct Config: Equatable {
    public struct LaunchAction: Equatable {
        public var bundleIdentifier = ""
        public var argument = ""
    }

    public struct InputConfig: Equatable {
        public var optionDoubleTap = LaunchAction()
        public var optionTripleTap = LaunchAction()
    }

    public struct BorderConfig: Equatable {
        public var size: Double = 3
        public var activeColor = "#7aa2f7"
        public var activeColorSecondary = "#bb9af7"
        public var activeAngle: Double = 45
        public var inactiveColor = "#292e42"
        public var cornerRadius: Double = 10
        public var cornerRadiusOverrides: [String: Double] = [:]
        public var activeGlowColor = ""
        public var activeGlowRadius: Double = 10

        public init() {}
    }

    public struct PanelAppConfig: Equatable {
        public var bundleIdentifier = ""
        public var ownerName = ""
        public var titleContains = ""
        public var launchArgument = ""

        public init(
            bundleIdentifier: String = "",
            ownerName: String = "",
            titleContains: String = "",
            launchArgument: String = ""
        ) {
            self.bundleIdentifier = bundleIdentifier
            self.ownerName = ownerName
            self.titleContains = titleContains
            self.launchArgument = launchArgument
        }
    }

    public struct PanelConfig: Equatable {
        public var apps: [PanelAppConfig] = []
        public var widthFraction: Double = 0.25
        public var width: Double = 420

        public init() {}
    }

    public struct WallpaperConfig: Equatable {
        public var directory = ""

        public init() {}
    }

    public struct ZenConfig: Equatable {
        public var widthFraction: Double = 0.6

        public init() {}
    }

    public struct KittyConfig: Equatable {
        public var command = ""
        public var solidBackground = "#000000"
        public var solidForeground = "#c0caf5"
        public var normalBackground = "#141414"
        public var normalActiveTabBackground = "#7aa2f7"
        public var normalActiveTabForeground = "#16161e"
        public var normalInactiveTabBackground = "#292e42"
        public var solidBlackThreshold = 8

        public init() {}
    }

    public var visibleColumns: Int = 2
    public var innerGap: Double = 8
    public var outerGap: Double = 8
    public var animationDurationMs: Double = 0
    public var overviewMaximumScale: Double = 0.9
    public var captureFrameIntervalMs: Double = 33
    public var captureIdleFrameIntervalMs: Double = 1000
    public var input = InputConfig()
    public var capsOverlay = CapsOverlayConfig()

    public var border = BorderConfig()
    public var panel = PanelConfig()
    public struct BarConfig: Equatable {
        public var remoteAgentHosts: [String] = []

        public init() {}
    }

    public struct CapsOverlayConfig: Equatable {
        public var enabled = true
        public var bundleIdentifier = "com.vivaldi.Vivaldi"
        public var launchArgument = "--new-window"

        public init() {}
    }

    public var bar = BarConfig()

    public var wallpaper = WallpaperConfig()
    public var kitty = KittyConfig()
    public var zen = ZenConfig()

    public init() {}

    public static func load(path: String) throws -> ConfigLoad {
        guard FileManager.default.fileExists(atPath: path) else { return ConfigLoad() }
        return parse(try String(contentsOfFile: path, encoding: .utf8))
    }

    public static func parse(_ text: String) -> ConfigLoad {
        var config = Config()
        var sections: [String: [String: String]] = [:]
        var lines: [String: [String: Int]] = [:]
        var issues: [ConfigIssue] = []
        var slots: [String] = []
        var section = ""
        var skipping = false

        for (index, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let number = index + 1
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }

            if line.hasPrefix("[") {
                switch header(line) {
                case let .malformed(name, reason):
                    issues.append(ConfigIssue(line: number, section: name, message: reason))
                    skipping = true
                case let .panelApp(name):
                    config.panel.apps.append(PanelAppConfig())
                    slots.append(name)
                    section = name
                    skipping = false
                    lines[name, default: [:]][""] = number
                case let .core(name):
                    section = name
                    skipping = false
                    lines[name, default: [:]][""] = number
                case let .stored(name):
                    section = name
                    skipping = false
                    sections[name] = sections[name] ?? [:]
                    lines[name, default: [:]][""] = number
                }
                continue
            }

            guard !skipping else { continue }
            guard let separator = line.firstIndex(of: "="),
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

            if section.hasPrefix("panel.app.") {
                guard let field = panelAppKeys[key] else {
                    issues.append(unknownKey(section, key, number))
                    continue
                }
                guard let parsed = stringValue(value) else {
                    issues.append(invalidValue(section, key, value, number))
                    continue
                }
                config.panel.apps[config.panel.apps.count - 1][keyPath: field] = parsed
                lines[section, default: [:]][key] = number
                continue
            }
            if !coreSections.contains(section) {
                sections[section, default: [:]][key] = value
                lines[section, default: [:]][key] = number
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

        issues += config.validate(lines, slots)
        return ConfigLoad(config: config, sections: sections, lines: lines, issues: issues)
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
        key("border", "glow-color", \Config.border.activeGlowColor, stringValue),
        key("border", "glow-radius", \Config.border.activeGlowRadius, doubleValue),
        KeySpec("border.corner-radius-overrides", nil) { key, value, config in
            guard let name = unquoted(key), let parsed = doubleValue(value) else { return false }
            config.border.cornerRadiusOverrides[name] = parsed
            return true
        },
        key("animation", "duration-ms", \Config.animationDurationMs, doubleValue),
        key("overview", "maximum-scale", \Config.overviewMaximumScale, doubleValue),
        key("capture", "frame-interval-ms", \Config.captureFrameIntervalMs, doubleValue),
        key("capture", "idle-frame-interval-ms", \Config.captureIdleFrameIntervalMs, doubleValue),
        key("input", "option-double-tap-bundle-identifier", \Config.input.optionDoubleTap.bundleIdentifier, stringValue),
        key("input", "option-double-tap-argument", \Config.input.optionDoubleTap.argument, stringValue),
        key("input", "option-triple-tap-bundle-identifier", \Config.input.optionTripleTap.bundleIdentifier, stringValue),
        key("input", "option-triple-tap-argument", \Config.input.optionTripleTap.argument, stringValue),
        key("plugin.caps-overlay", "enabled", \Config.capsOverlay.enabled, boolValue),
        key("plugin.caps-overlay", "bundle-identifier", \Config.capsOverlay.bundleIdentifier, stringValue),
        key("plugin.caps-overlay", "launch-argument", \Config.capsOverlay.launchArgument, stringValue),
        key("panel", "width-fraction", \Config.panel.widthFraction, doubleValue),
        key("panel", "width", \Config.panel.width, doubleValue),
        key("wallpaper", "directory", \Config.wallpaper.directory, stringValue),
        key("kitty", "command", \Config.kitty.command, stringValue),
        key("kitty", "solid-background", \Config.kitty.solidBackground, stringValue),
        key("kitty", "solid-foreground", \Config.kitty.solidForeground, stringValue),
        key("kitty", "normal-background", \Config.kitty.normalBackground, stringValue),
        key("kitty", "normal-active-tab-background", \Config.kitty.normalActiveTabBackground, stringValue),
        key("kitty", "normal-active-tab-foreground", \Config.kitty.normalActiveTabForeground, stringValue),
        key("kitty", "normal-inactive-tab-background", \Config.kitty.normalInactiveTabBackground, stringValue),
        key("kitty", "solid-black-threshold", \Config.kitty.solidBlackThreshold, intValue),
        key("zen", "width-fraction", \Config.zen.widthFraction, doubleValue),
        key("bar", "remote-agent-hosts", \Config.bar.remoteAgentHosts, stringArrayValue),
    ]

    static let coreSections: Set<String> = Set(schema.map(\.section))

    private static let panelAppKeys: [String: WritableKeyPath<PanelAppConfig, String>] = [
        "bundle-identifier": \PanelAppConfig.bundleIdentifier,
        "owner-name": \PanelAppConfig.ownerName,
        "title-contains": \PanelAppConfig.titleContains,
        "launch-argument": \PanelAppConfig.launchArgument,
    ]

    private enum Header {
        case core(String)
        case panelApp(String)
        case stored(String)
        case malformed(String, String)
    }

    private static func header(_ line: String) -> Header {
        guard line.hasSuffix("]"), line.count > 2 else {
            return .malformed("root", "cannot parse `\(line)` as a section header")
        }
        let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("panel.app.") {
            let app = String(name.dropFirst("panel.app.".count))
            if app.isEmpty || app.contains(".") {
                return .malformed(
                    name,
                    "wrongly named section [\(name)]: a panel app section is [panel.app.<name>] "
                    + "with a name that has no dot"
                )
            }
            return .panelApp(name)
        }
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
        if section == "panel", panelAppKeys[key] != nil {
            return ConfigIssue(
                line: line,
                section: section,
                message: "[panel] takes only app subsections: [panel.app.<name>]"
            )
        }
        var owners = schema.filter { $0.key == key }.map(\.section)
        if panelAppKeys[key] != nil { owners.append("panel.app.<name>") }
        owners.removeAll { $0 == section }
        if owners.count == 1, let owner = owners.first {
            let place = owner.isEmpty ? "the root section" : "[\(owner)]"
            return ConfigIssue(
                line: line,
                section: issueSection(section),
                message: "unknown key `\(key)` in [\(issueSection(section))]; the key belongs to \(place)"
            )
        }
        return ConfigIssue(
            line: line,
            section: issueSection(section),
            message: "unknown key `\(key)` in [\(issueSection(section))]"
        )
    }

    private static func stripComment(_ value: String) -> String {
        if value.hasPrefix("\"") { return value }
        if value.hasPrefix("[") { return value }
        if let hash = value.firstIndex(of: "#") {
            return String(value[..<hash]).trimmingCharacters(in: .whitespaces)
        }
        return value
    }

    private static func unquoted(_ key: String) -> String? {
        for quote in ["\"", "'"] where key.hasPrefix(quote) && key.hasSuffix(quote) && key.count > 1 {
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

    static func stringValue(_ text: String) -> String? {
        guard let data = text.data(using: .utf8),
            let parsed = try? JSONDecoder().decode(String.self, from: data)
        else { return nil }
        return parsed
    }

    static func stringArrayValue(_ text: String) -> [String]? {
        guard let data = text.data(using: .utf8),
            let parsed = try? JSONDecoder().decode([String].self, from: data)
        else { return nil }
        return parsed
    }

    public func optionTapAction(tapCount: Int) -> LaunchAction? {
        let action: LaunchAction
        switch tapCount {
        case 2: action = input.optionDoubleTap
        case 3: action = input.optionTripleTap
        default: return nil
        }
        return action.bundleIdentifier.isEmpty ? nil : action
    }

    private mutating func reset<Value>(_ path: WritableKeyPath<Config, Value>) {
        self[keyPath: path] = Config()[keyPath: path]
    }

    private static func show(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(value)
    }

    private mutating func validate(_ lines: [String: [String: Int]], _ slots: [String]) -> [ConfigIssue] {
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
        func inside(
            _ section: String, _ key: String, _ value: Double, _ bounds: ClosedRange<Double>, _ path: Field<Double>
        ) {
            guard !bounds.contains(value) else { return }
            let span = "\(Self.show(bounds.lowerBound))...\(Self.show(bounds.upperBound))"
            fail(section, key, "= \(Self.show(value)) is outside \(span); the key keeps its default")
            reset(path)
        }
        func color(_ section: String, _ key: String, _ hex: String, _ path: Field<String>) {
            guard Self.rgbaHex(hex) == nil else { return }
            fail(section, key, "= `\(hex)` is not a #rrggbb or #rrggbbaa color; the key keeps its default")
            reset(path)
        }

        if let host = bar.remoteAgentHosts.first(where: { $0.isEmpty || $0.contains(where: \.isWhitespace) }) {
            fail(
                "bar", "remote-agent-hosts",
                "holds `\(host)`, which is empty or has whitespace; the key keeps its default"
            )
            bar.remoteAgentHosts = []
        }
        if !(2...4).contains(visibleColumns) {
            fail("root", "visible-columns", "= \(visibleColumns) is outside 2...4; the key keeps its default")
            reset(\.visibleColumns)
        }
        atLeast("layout", "inner-gap", innerGap, 0, \.innerGap)
        atLeast("layout", "outer-gap", outerGap, 0, \.outerGap)
        atLeast("border", "size", border.size, 0, \.border.size)
        atLeast("border", "corner-radius", border.cornerRadius, 0, \.border.cornerRadius)
        atLeast("border", "glow-radius", border.activeGlowRadius, 0, \.border.activeGlowRadius)
        if !border.activeGlowColor.isEmpty {
            color("border", "glow-color", border.activeGlowColor, \.border.activeGlowColor)
        }
        let overrides = lines["border.corner-radius-overrides"] ?? [:]
        for (name, radius) in border.cornerRadiusOverrides.sorted(by: { $0.key < $1.key })
        where name.isEmpty || radius < 0 {
            let detail = name.isEmpty ? "has an empty name" : "= \(Self.show(radius)) is below 0"
            issues.append(ConfigIssue(
                line: overrides.first { Self.unquoted($0.key) == name }?.value ?? 0,
                section: "border.corner-radius-overrides",
                message: "`\(name)` \(detail); the override is dropped"
            ))
            border.cornerRadiusOverrides[name] = nil
        }
        color("border", "active-color", border.activeColor, \.border.activeColor)
        color("border", "active-color-secondary", border.activeColorSecondary, \.border.activeColorSecondary)
        color("border", "inactive-color", border.inactiveColor, \.border.inactiveColor)
        let longest = Self.show(InteractionLatencyPolicy.maximumAnimationDurationMs)
        if animationDurationMs < 0 || animationDurationMs > InteractionLatencyPolicy.maximumAnimationDurationMs {
            let value = Self.show(animationDurationMs)
            fail("animation", "duration-ms", "= \(value) is outside 0...\(longest); the key keeps its default")
            reset(\.animationDurationMs)
        }
        if !(0 < overviewMaximumScale && overviewMaximumScale <= 1) {
            let value = Self.show(overviewMaximumScale)
            fail("overview", "maximum-scale", "= \(value) is outside (0, 1]; the key keeps its default")
            reset(\.overviewMaximumScale)
        }
        atLeast("capture", "frame-interval-ms", captureFrameIntervalMs, 8, \.captureFrameIntervalMs)
        if captureIdleFrameIntervalMs < captureFrameIntervalMs {
            let idle = Self.show(captureIdleFrameIntervalMs)
            let active = Self.show(captureFrameIntervalMs)
            issues.append(ConfigIssue(
                line: line("capture", "idle-frame-interval-ms") ?? line("capture", "frame-interval-ms") ?? 0,
                section: "capture",
                message: "idle-frame-interval-ms = \(idle) is below frame-interval-ms = \(active); "
                    + "both keys keep their defaults"
            ))
            reset(\.captureFrameIntervalMs)
            reset(\.captureIdleFrameIntervalMs)
        }
        if panel.widthFraction != 0, !(panel.widthFraction > 0 && panel.widthFraction <= 0.6) {
            let value = Self.show(panel.widthFraction)
            fail("panel", "width-fraction", "= \(value) is neither 0 nor inside (0, 0.6]; the key keeps its default")
            reset(\.panel.widthFraction)
        }
        inside("panel", "width", panel.width, 160...4096, \.panel.width)
        let matchless = panel.apps.indices.filter {
            panel.apps[$0].bundleIdentifier.isEmpty && panel.apps[$0].ownerName.isEmpty
        }
        for index in matchless {
            let name = slots[index]
            issues.append(ConfigIssue(
                line: lines[name]?[""] ?? 0,
                section: name,
                message: "the section has no app matcher (bundle-identifier or owner-name); the slot is dropped"
            ))
        }
        for index in matchless.reversed() {
            panel.apps.remove(at: index)
        }
        if capsOverlay.bundleIdentifier.isEmpty {
            fail("plugin.caps-overlay", "bundle-identifier", "is empty; the key keeps its default")
            reset(\.capsOverlay.bundleIdentifier)
        }
        if !wallpaper.directory.isEmpty,
            !(wallpaper.directory.hasPrefix("/") || wallpaper.directory.hasPrefix("~"))
        {
            fail(
                "wallpaper", "directory",
                "= `\(wallpaper.directory)` is not an absolute path or a ~ path; the key keeps its default"
            )
            reset(\.wallpaper.directory)
        }
        if !(0 < zen.widthFraction && zen.widthFraction <= 1) {
            let value = Self.show(zen.widthFraction)
            fail("zen", "width-fraction", "= \(value) is outside (0, 1]; the key keeps its default")
            reset(\.zen.widthFraction)
        }
        if !(0...255).contains(kitty.solidBlackThreshold) {
            let value = String(kitty.solidBlackThreshold)
            fail("kitty", "solid-black-threshold", "= \(value) is outside 0...255; the key keeps its default")
            reset(\.kitty.solidBlackThreshold)
        }
        if !kitty.command.isEmpty {
            color("kitty", "solid-background", kitty.solidBackground, \.kitty.solidBackground)
            color("kitty", "solid-foreground", kitty.solidForeground, \.kitty.solidForeground)
            color("kitty", "normal-background", kitty.normalBackground, \.kitty.normalBackground)
            color(
                "kitty", "normal-active-tab-background",
                kitty.normalActiveTabBackground, \.kitty.normalActiveTabBackground
            )
            color(
                "kitty", "normal-active-tab-foreground",
                kitty.normalActiveTabForeground, \.kitty.normalActiveTabForeground
            )
            color(
                "kitty", "normal-inactive-tab-background",
                kitty.normalInactiveTabBackground, \.kitty.normalInactiveTabBackground
            )
        }
        return issues
    }

    public var bezier: BezierCurve {
        .default()
    }

    public static func rgbaHex(_ string: String) -> (red: Double, green: Double, blue: Double, alpha: Double)? {
        var hex = string
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6 || hex.count == 8,
            hex.allSatisfy({ $0.isHexDigit }),
            let value = UInt64(hex, radix: 16)
        else { return nil }
        func channel(_ shift: UInt64) -> Double {
            Double((value >> shift) & 0xFF) / 255.0
        }
        if hex.count == 8 {
            return (channel(24), channel(16), channel(8), channel(0))
        }
        return (channel(16), channel(8), channel(0), 1)
    }
}

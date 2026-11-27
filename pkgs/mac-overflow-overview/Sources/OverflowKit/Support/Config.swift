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
        public var solidBlackThreshold = 8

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

    public static func load(path: String) throws -> Config {
        let data = try String(contentsOfFile: path, encoding: .utf8)
        return try parse(data)
    }

    public enum ConfigError: Error, CustomStringConvertible {
        case invalidLine(Int, String)
        case invalidSection(Int, String)
        case unknownKey(String, String)
        case invalidValue(String, String, String)

        public var description: String {
            switch self {
            case let .invalidLine(line, text):
                return "config line \(line): cannot parse `\(text)`"
            case let .invalidSection(line, text):
                return "config line \(line): invalid section `\(text)`"
            case let .unknownKey(section, key):
                return "config: unknown key `\(key)` in [\(section)]"
            case let .invalidValue(section, key, text):
                return "config: invalid value `\(text)` for `\(key)` in [\(section)]"
            }
        }
    }

    public static func parse(_ text: String) throws -> Config {
        var config = Config()
        var section = ""
        var panelAppIndex: Int?
        var panelAppSectionsSeen = false
        var legacyPanelKeysSeen = false

        for (lineNumber, rawLine) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }

            if line.hasPrefix("[") {
                guard line.hasSuffix("]"), line.count > 2 else {
                    throw ConfigError.invalidSection(lineNumber + 1, line)
                }
                let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                if name.hasPrefix("panel.app.") {
                    let appName = String(name.dropFirst("panel.app.".count))
                    guard !appName.isEmpty, !appName.contains("."), !legacyPanelKeysSeen else {
                        throw ConfigError.invalidSection(lineNumber + 1, name)
                    }
                    config.panel.apps.append(PanelAppConfig())
                    panelAppIndex = config.panel.apps.count - 1
                    panelAppSectionsSeen = true
                    section = name
                    continue
                }
                guard Self.knownSections.contains(name) else {
                    throw ConfigError.invalidSection(lineNumber + 1, name)
                }
                panelAppIndex = nil
                section = name
                continue
            }

            guard let separator = line.firstIndex(of: "=") else {
                throw ConfigError.invalidLine(lineNumber + 1, line)
            }
            let key = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
            let rawValue = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            let value = Self.stripComment(rawValue)

            if section.hasPrefix("panel.app.") {
                guard let index = panelAppIndex,
                    config.panel.apps.indices.contains(index)
                else {
                    throw ConfigError.unknownKey(section, key)
                }
                let appApplied: Bool
                switch key {
                case "bundle-identifier":
                    appApplied = assignString(value, into: &config.panel.apps[index].bundleIdentifier)
                case "owner-name":
                    appApplied = assignString(value, into: &config.panel.apps[index].ownerName)
                case "title-contains":
                    appApplied = assignString(value, into: &config.panel.apps[index].titleContains)
                case "launch-argument":
                    appApplied = assignString(value, into: &config.panel.apps[index].launchArgument)
                default:
                    throw ConfigError.unknownKey(section, key)
                }
                if !appApplied {
                    throw ConfigError.invalidValue(section, key, value)
                }
                continue
            }

            let applied: Bool
            switch (section, key) {
            case ("", "visible-columns"):
                applied = assignInt(value, into: &config.visibleColumns, section, key)
            case ("layout", "inner-gap"):
                applied = assignDouble(value, into: &config.innerGap, section, key)
            case ("layout", "outer-gap"):
                applied = assignDouble(value, into: &config.outerGap, section, key)
            case ("border", "size"):
                applied = assignDouble(value, into: &config.border.size, section, key)
            case ("border", "active-color"):
                applied = assignString(value, into: &config.border.activeColor)
            case ("border", "active-color-secondary"):
                applied = assignString(value, into: &config.border.activeColorSecondary)
            case ("border", "active-angle"):
                applied = assignDouble(value, into: &config.border.activeAngle, section, key)
            case ("border", "inactive-color"):
                applied = assignString(value, into: &config.border.inactiveColor)
            case ("border", "corner-radius"):
                applied = assignDouble(value, into: &config.border.cornerRadius, section, key)
            case ("border", "glow-color"):
                applied = assignString(value, into: &config.border.activeGlowColor)
            case ("border", "glow-radius"):
                applied = assignDouble(value, into: &config.border.activeGlowRadius, section, key)
            case ("border.corner-radius-overrides", _):
                var name = key
                for quote in ["\"", "'"] where name.hasPrefix(quote) && name.hasSuffix(quote) && name.count > 1 {
                    name = String(name.dropFirst().dropLast())
                }
                guard !name.isEmpty, let parsed = Double(value), parsed.isFinite else {
                    throw ConfigError.invalidValue(section, key, value)
                }
                config.border.cornerRadiusOverrides[name] = parsed
                applied = true
            case ("animation", "duration-ms"):
                applied = assignDouble(value, into: &config.animationDurationMs, section, key)
            case ("overview", "maximum-scale"):
                applied = assignDouble(value, into: &config.overviewMaximumScale, section, key)
            case ("capture", "frame-interval-ms"):
                applied = assignDouble(value, into: &config.captureFrameIntervalMs, section, key)
            case ("capture", "idle-frame-interval-ms"):
                applied = assignDouble(value, into: &config.captureIdleFrameIntervalMs, section, key)
            case ("input", "option-double-tap-bundle-identifier"):
                applied = assignString(value, into: &config.input.optionDoubleTap.bundleIdentifier)
            case ("input", "option-double-tap-argument"):
                applied = assignString(value, into: &config.input.optionDoubleTap.argument)
            case ("input", "option-triple-tap-bundle-identifier"):
                applied = assignString(value, into: &config.input.optionTripleTap.bundleIdentifier)
            case ("input", "option-triple-tap-argument"):
                applied = assignString(value, into: &config.input.optionTripleTap.argument)
            case ("caps-overlay", "enabled"):
                applied = assignBool(value, into: &config.capsOverlay.enabled)
            case ("caps-overlay", "bundle-identifier"):
                applied = assignString(value, into: &config.capsOverlay.bundleIdentifier)
            case ("caps-overlay", "launch-argument"):
                applied = assignString(value, into: &config.capsOverlay.launchArgument)
            case ("panel", "bundle-identifier"), ("panel", "owner-name"), ("panel", "launch-argument"):
                guard !panelAppSectionsSeen, config.panel.apps.count <= 1 else {
                    throw ConfigError.unknownKey(section, key)
                }
                legacyPanelKeysSeen = true
                if config.panel.apps.isEmpty {
                    config.panel.apps.append(PanelAppConfig())
                }
                switch key {
                case "bundle-identifier":
                    applied = assignString(value, into: &config.panel.apps[0].bundleIdentifier)
                case "owner-name":
                    applied = assignString(value, into: &config.panel.apps[0].ownerName)
                default:
                    applied = assignString(value, into: &config.panel.apps[0].launchArgument)
                }
            case ("panel", "width-fraction"):
                applied = assignDouble(value, into: &config.panel.widthFraction, section, key)
            case ("panel", "width"):
                applied = assignDouble(value, into: &config.panel.width, section, key)
            case ("wallpaper", "directory"):
                applied = assignString(value, into: &config.wallpaper.directory)
            case ("wallpaper", "solid-black-threshold"):
                applied = assignInt(value, into: &config.wallpaper.solidBlackThreshold, section, key)
            case ("kitty", "command"):
                applied = assignString(value, into: &config.kitty.command)
            case ("kitty", "solid-background"):
                applied = assignString(value, into: &config.kitty.solidBackground)
            case ("kitty", "solid-foreground"):
                applied = assignString(value, into: &config.kitty.solidForeground)
            case ("kitty", "normal-background"):
                applied = assignString(value, into: &config.kitty.normalBackground)
            case ("kitty", "normal-active-tab-background"):
                applied = assignString(value, into: &config.kitty.normalActiveTabBackground)
            case ("kitty", "normal-active-tab-foreground"):
                applied = assignString(value, into: &config.kitty.normalActiveTabForeground)
            case ("kitty", "normal-inactive-tab-background"):
                applied = assignString(value, into: &config.kitty.normalInactiveTabBackground)
            case ("zen", "width-fraction"):
                applied = assignDouble(value, into: &config.zen.widthFraction, section, key)
            case ("bar", "remote-agent-hosts"):
                applied = assignStringArray(value, into: &config.bar.remoteAgentHosts)
            default:
                throw ConfigError.unknownKey(section, key)
            }
            if !applied {
                throw ConfigError.invalidValue(section, key, value)
            }
        }

        try config.validate()
        return config
    }

    private static let knownSections: Set<String> = ["", "layout", "animation", "overview", "capture", "input", "border", "border.corner-radius-overrides", "panel", "wallpaper", "kitty", "zen", "bar", "caps-overlay"]

    private static func stripComment(_ value: String) -> String {
        if value.hasPrefix("\"") { return value }
        if value.hasPrefix("[") { return value }
        if let hash = value.firstIndex(of: "#") {
            return String(value[..<hash]).trimmingCharacters(in: .whitespaces)
        }
        return value
    }

    private static func assignInt(_ value: String, into target: inout Int, _ section: String, _ key: String) -> Bool {
        guard let parsed = Int(value) else { return false }
        target = parsed
        return true
    }

    private static func assignDouble(_ value: String, into target: inout Double, _ section: String, _ key: String) -> Bool {
        guard let parsed = Double(value), parsed.isFinite else { return false }
        target = parsed
        return true
    }

    private static func assignString(_ value: String, into target: inout String) -> Bool {
        guard let data = value.data(using: .utf8),
            let parsed = try? JSONDecoder().decode(String.self, from: data)
        else { return false }
        target = parsed
        return true
    }

    private static func assignBool(_ value: String, into target: inout Bool) -> Bool {
        if value == "true" { target = true; return true }
        if value == "false" { target = false; return true }
        return false
    }

    private static func assignStringArray(_ value: String, into target: inout [String]) -> Bool {
        guard let data = value.data(using: .utf8),
            let parsed = try? JSONDecoder().decode([String].self, from: data)
        else { return false }
        target = parsed
        return true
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

    private func validate() throws {
        if capsOverlay.bundleIdentifier.isEmpty {
            throw ConfigError.invalidValue(
                "caps-overlay", "bundle-identifier", capsOverlay.bundleIdentifier
            )
        }
        for host in bar.remoteAgentHosts {
            guard !host.isEmpty, host.contains(where: { $0.isWhitespace }) == false else {
                throw ConfigError.invalidValue("bar", "remote-agent-hosts", host)
            }
        }
        if !(2...4).contains(visibleColumns) {
            throw ConfigError.invalidValue("root", "visible-columns", String(visibleColumns))
        }
        if innerGap < 0 {
            throw ConfigError.invalidValue("layout", "inner-gap", String(innerGap))
        }
        if outerGap < 0 {
            throw ConfigError.invalidValue("layout", "outer-gap", String(outerGap))
        }
        if border.size < 0 {
            throw ConfigError.invalidValue("border", "size", String(border.size))
        }
        if border.cornerRadius < 0 {
            throw ConfigError.invalidValue("border", "corner-radius", String(border.cornerRadius))
        }
        if border.activeGlowRadius < 0 {
            throw ConfigError.invalidValue("border", "glow-radius", String(border.activeGlowRadius))
        }
        if !border.activeGlowColor.isEmpty, Self.rgbaHex(border.activeGlowColor) == nil {
            throw ConfigError.invalidValue("border", "glow-color", border.activeGlowColor)
        }
        for (name, radius) in border.cornerRadiusOverrides {
            guard name.isEmpty == false, radius >= 0 else {
                throw ConfigError.invalidValue("border.corner-radius-overrides", name, String(radius))
            }
        }
        for (key, hex) in [
            ("active-color", border.activeColor),
            ("active-color-secondary", border.activeColorSecondary),
            ("inactive-color", border.inactiveColor),
        ] where Self.rgbaHex(hex) == nil {
            throw ConfigError.invalidValue("border", key, hex)
        }
        if animationDurationMs < 0
            || animationDurationMs > InteractionLatencyPolicy.maximumAnimationDurationMs
        {
            throw ConfigError.invalidValue("animation", "duration-ms", String(animationDurationMs))
        }
        if !(0 < overviewMaximumScale && overviewMaximumScale <= 1) {
            throw ConfigError.invalidValue("overview", "maximum-scale", String(overviewMaximumScale))
        }
        if captureFrameIntervalMs < 8 || captureIdleFrameIntervalMs < captureFrameIntervalMs {
            throw ConfigError.invalidValue("capture", "frame-interval-ms", "\(captureFrameIntervalMs)/\(captureIdleFrameIntervalMs)")
        }
        if panel.widthFraction != 0
            && !(panel.widthFraction > 0 && panel.widthFraction <= 0.6)
        {
            throw ConfigError.invalidValue("panel", "width-fraction", String(panel.widthFraction))
        }
        if panel.width < 160 || panel.width > 4096 {
            throw ConfigError.invalidValue("panel", "width", String(panel.width))
        }
        for (index, app) in panel.apps.enumerated() {
            if app.bundleIdentifier.isEmpty && app.ownerName.isEmpty {
                throw ConfigError.invalidValue("panel.app.", "bundle-identifier/owner-name", "slot \(index) has no app matcher")
            }
        }
        if !wallpaper.directory.isEmpty,
            !(wallpaper.directory.hasPrefix("/") || wallpaper.directory.hasPrefix("~"))
        {
            throw ConfigError.invalidValue("wallpaper", "directory", wallpaper.directory)
        }
        if !(0...255).contains(wallpaper.solidBlackThreshold) {
            throw ConfigError.invalidValue(
                "wallpaper",
                "solid-black-threshold",
                String(wallpaper.solidBlackThreshold)
            )
        }
        if !(0 < zen.widthFraction && zen.widthFraction <= 1) {
            throw ConfigError.invalidValue("zen", "width-fraction", String(zen.widthFraction))
        }
        if !kitty.command.isEmpty {
            for (key, hex) in [
                ("solid-background", kitty.solidBackground),
                ("solid-foreground", kitty.solidForeground),
                ("normal-background", kitty.normalBackground),
                ("normal-active-tab-background", kitty.normalActiveTabBackground),
                ("normal-active-tab-foreground", kitty.normalActiveTabForeground),
                ("normal-inactive-tab-background", kitty.normalInactiveTabBackground),
            ] where Self.rgbaHex(hex) == nil {
                throw ConfigError.invalidValue("kitty", key, hex)
            }
        }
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

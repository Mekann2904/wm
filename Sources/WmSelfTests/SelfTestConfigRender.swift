@testable import WmCore
import Carbon.HIToolbox
import Foundation

enum ConfigRenderFixture {
    static let rendered = #"""
visible-columns = 3

[border.corner-radius-overrides]
"com.a\"b\\c" = 12.5
"com.apple.Safari" = 12

[layout]
inner-gap = 6
outer-gap = 4e-07

[overview]
maximum-scale = 0.12345678901234568
sidebar-background = "#1a2b3c"

[panel]
width = 420

[panel.app.1]
bundle-identifier = "com.vivaldi.Vivaldi"
launch-argument = "--app=panel"

[panel.app.2]
owner-name = "Slack Helper"
title-contains = "huddle"

[panel.app.3]
bundle-identifier = "日本.app"
launch-argument = "a=b c"
owner-name = "A\nB"
title-contains = "x\"y\\z\t#]"

[binds]
"cmd+q" = "none"
"cmd+shift+h" = "move left"

[plugin.active-border]
glow-color = "#7aa2f7"
glow-radius = 12.0

[plugin.agent-monitor]
remote-hosts = ["buildbox", "user@desktop", "a\"b", "c\\d", "e#f", "g]h", "line\nbreak", "日本"]

[plugin.caps-overlay]
bundle-identifier = "com.vivaldi.Vivaldi"
enabled = true
launch-argument = "--app=panel"

[plugin.fixture.pet.1]
kind = "cat"
name = "reo"

[plugin.fixture.pet.2]
kind = "dog"
name = "coal"
voice = "woof"

[plugin.wallpaper]
directory = "~/Pictures/Wall Papers \"quoted\" #tag\\slash"

[plugin.zen]
width-fraction = 0.55
"""#
}

extension SelfTest {
    mutating func configRender() {
        let load = Config.parse(ConfigRenderFixture.rendered)
        let config = load.config
        check(
            load.issues.isEmpty,
            "the fixture rendered from nix parses with no issue: \(load.issues.map(\.description).joined(separator: "; "))"
        )
        check(config.visibleColumns == 3, "the root key parses")
        check(
            config.innerGap == 6 && config.outerGap == 0.0000004 && config.overviewMaximumScale == 0.12345678901234568,
            "a double reads back as the same double: 0.0000004 is not cut to 0 and 0.12345678901234568 keeps its digits"
        )
        check(near(load.settings(for: "zen").double("width-fraction", default: 0), 0.55),
              "a plugin's fraction is written as nix prints it and reads back through its settings cursor")
        let fixture = load.settings(for: "fixture")
        let pets = fixture.tables(under: "pet")
        check(
            pets.map(\.name) == ["plugin.fixture.pet.1", "plugin.fixture.pet.2"]
                && pets.map { $0.string("name", default: "") } == ["reo", "coal"]
                && pets.map { $0.string("kind", default: "") } == ["cat", "dog"],
            "a plugin's list of tables renders one [plugin.<name>.<table>.<n>] per entry, in list order"
        )
        check(config.overviewSidebarBackground == "#1a2b3c", "a colour string of a section parses")
        check(
            config.border.cornerRadiusOverrides == ["com.apple.Safari": 12, "com.a\"b\\c": 12.5],
            "a dotted section renders its quoted key, and a quote and a backslash in a key read back as written"
        )
        check(
            load.settings(for: "agent-monitor").stringArray("remote-hosts", default: [])
                == ["buildbox", "user@desktop", "a\"b", "c\\d", "e#f", "g]h", "line\nbreak", "日本"],
            "a list is written as the quoted string array the key table parses: a quote, a backslash, a `#`, a bracket, a newline and non-ASCII text survive"
        )
        check(
            config.panel.width == 420
                && config.panel.apps == [
                    Config.PanelAppConfig(
                        bundleIdentifier: "com.vivaldi.Vivaldi", ownerName: "", titleContains: "", launchArgument: "--app=panel"
                    ),
                    Config.PanelAppConfig(
                        bundleIdentifier: "", ownerName: "Slack Helper", titleContains: "huddle", launchArgument: ""
                    ),
                    Config.PanelAppConfig(
                        bundleIdentifier: "日本.app", ownerName: "A\nB", titleContains: "x\"y\\z\t#]", launchArgument: "a=b c"
                    ),
                ],
            "panel.apps renders one [panel.app.<n>] slot per element, in list order with the values in that order, and a newline, a quote, a backslash, a tab, a `#` and non-ASCII text in a slot read back as written"
        )
        let caps = load.settings(for: "caps-overlay")
        check(
            caps.bool("enabled", default: false)
                && caps.string("bundle-identifier", default: "") == "com.vivaldi.Vivaldi"
                && caps.string("launch-argument", default: "") == "--app=panel"
                && caps.issues.isEmpty,
            "a plugin section renders its keys: a boolean as true and strings quoted"
        )
        check(
            load.settings(for: "wallpaper").string("directory", default: "") == "~/Pictures/Wall Papers \"quoted\" #tag\\slash",
            "a quoted string keeps its space, a quote, a `#` and a backslash"
        )
        let border = load.settings(for: "active-border")
        check(
            border.string("glow-color", default: "") == "#7aa2f7"
                && near(border.double("glow-radius", default: 0), 12)
                && border.issues.isEmpty,
            "the active-border plugin's moved glow keys render from nix"
        )
        let binds = KeyBindings.resolve(load.binds, registry: CommandRegistry())
        check(
            binds.issues.isEmpty
                && binds.table == [
                    Chord(modifiers: [.command, .shift], keyCode: UInt16(kVK_ANSI_H)): Ipc.Request(command: "move", args: ["left"]),
                    Chord(modifiers: .command, keyCode: UInt16(kVK_ANSI_Q)): nil,
                ],
            "[binds] renders two chords with quoted commands, and both resolve without an issue"
        )
    }

    mutating func configFlag() {
        check(
            Invocation.parse(["--config", "/a/b", "daemon"], defaultConfigPath: "/default")
                == Invocation(configPath: "/a/b", arguments: ["daemon"]),
            "--config PATH is taken from the first two arguments and the rest follows without them"
        )
        check(
            Invocation.parse(["daemon"], defaultConfigPath: "/default")
                == Invocation(configPath: "/default", arguments: ["daemon"])
                && Invocation.parse([], defaultConfigPath: "/default")
                    == Invocation(configPath: "/default", arguments: []),
            "without --config the default path is used and the arguments are kept as written"
        )
        check(
            Invocation.parse(["--config"], defaultConfigPath: "/default") == nil,
            "--config without a path is refused"
        )
        check(
            Invocation.parse(["status", "--config", "/x"], defaultConfigPath: "/default") == nil
                && Invocation.parse(["daemon", "--config", "/x"], defaultConfigPath: "/default") == nil
                && Invocation.parse(["--config", "/a", "--config", "/b", "daemon"], defaultConfigPath: "/default") == nil
                && Invocation.parse(["--config", "/a", "daemon", "--config"], defaultConfigPath: "/default") == nil,
            "a --config after the command, a second one, or one without a path is refused, wherever it stands"
        )
        check(
            Invocation.parse(["focus", "left"], defaultConfigPath: "/default")
                == Invocation(configPath: "/default", arguments: ["focus", "left"])
                && Invocation.parse(["--config", "", "daemon"], defaultConfigPath: "/default")
                == Invocation(configPath: "", arguments: ["daemon"]),
            "a command line without --config keeps its words, and an empty path is a path the caller reports"
        )
    }
}

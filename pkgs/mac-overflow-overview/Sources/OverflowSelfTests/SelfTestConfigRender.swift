@testable import OverflowKit
import Carbon.HIToolbox
import Foundation

enum ConfigRenderFixture {
    static let rendered = #"""
visible-columns = 3

[border.corner-radius-overrides]
"com.apple.Safari" = 12

[layout]
inner-gap = 6
outer-gap = 12

[overview]
sidebar-background = "#1a2b3c"

[panel]
width = 420

[panel.app.1]
bundle-identifier = "com.vivaldi.Vivaldi"
launch-argument = "--app=panel"

[panel.app.2]
owner-name = "Slack Helper"
title-contains = "huddle"

[binds]
"cmd+q" = "none"
"cmd+shift+h" = "move left"

[plugin.active-border]
glow-color = "#7aa2f7"
glow-radius = 12.000000

[plugin.agent-monitor]
remote-hosts = ["buildbox", "user@desktop"]

[plugin.caps-overlay]
bundle-identifier = "com.vivaldi.Vivaldi"
enabled = true
launch-argument = "--app=panel"

[plugin.wallpaper]
directory = "~/Pictures/Wall Papers"

[plugin.zen]
width-fraction = 0.550000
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
        check(near(config.innerGap, 6) && near(config.outerGap, 12), "the keys of an ordinary section parse")
        check(near(load.settings(for: "zen").double("width-fraction", default: 0), 0.55),
              "a plugin's fraction is written as nix prints it and reads back through its settings cursor")
        check(config.overviewSidebarBackground == "#1a2b3c", "a colour string of a section parses")
        check(config.border.cornerRadiusOverrides == ["com.apple.Safari": 12], "a dotted section renders its quoted key")
        check(
            load.settings(for: "agent-monitor").stringArray("remote-hosts", default: []) == ["buildbox", "user@desktop"],
            "a list is written as the quoted string array the key table parses"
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
                ],
            "panel.apps renders one [panel.app.<n>] slot per element, in list order, with its keys under the section"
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
            load.settings(for: "wallpaper").string("directory", default: "") == "~/Pictures/Wall Papers",
            "a quoted string keeps its space"
        )
        let border = load.settings(for: "active-border")
        check(
            border.string("glow-color", default: "") == "#7aa2f7"
                && near(border.double("glow-radius", default: 0), 12)
                && border.issues.isEmpty,
            "the active-border plugin's moved glow keys render from nix"
        )
        let binds = KeyBindings.resolve(load.binds, pluginCommands: [])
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
        let late = Invocation.parse(["status", "--config", "/x"], defaultConfigPath: "/default")
        check(
            late == Invocation(configPath: "/default", arguments: ["status", "--config", "/x"])
                && Ipc.parseArguments(late?.arguments ?? [], pluginCommands: [])
                    == Ipc.Request(command: "status", args: []),
            "--config is read in first position only: later it is an ordinary argument, so the status command still parses"
        )
    }
}

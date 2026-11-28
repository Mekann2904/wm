@testable import OverflowKit
import Foundation

extension SelfTest {
    mutating func pluginSettingsAreReadThroughTheCursor() {
        let empty = PluginSettings.fixture([:])
        check(
            empty.bool("on", default: true) && !empty.bool("off", default: false)
                && empty.int("count", default: 3) == 3
                && empty.double("gap", default: 1.5) == 1.5
                && empty.string("name", default: "tabs") == "tabs"
                && empty.stringArray("hosts", default: ["a"]) == ["a"]
                && empty.issues.isEmpty,
            "a missing key returns the plugin's fallback from every accessor, with no issue"
        )

        let section = [
            "on": "true", "count": "4", "gap": "2.5", "name": "\"kitty\"", "hosts": "[\"a\", \"b\"]",
            "broken-bool": "yes", "broken-int": "4.5", "broken-double": "nan", "broken-string": "kitty",
            "broken-array": "a b", "never-read": "1",
        ]
        let lines = [
            "broken-bool": 7, "broken-int": 8, "broken-double": 9, "broken-string": 10, "broken-array": 11,
            "never-read": 12, "width": 13,
        ]
        let settings = PluginSettings.fixture(section, plugin: "tabs")
        settings.line = { lines[$0] ?? 0 }
        check(
            settings.name == "plugin.tabs"
                && settings.bool("on", default: false)
                && settings.int("count", default: 0) == 4
                && settings.double("gap", default: 0) == 2.5
                && settings.string("name", default: "") == "kitty"
                && settings.stringArray("hosts", default: []) == ["a", "b"],
            "a well-formed value is returned by the accessor that reads it"
        )
        check(
            !settings.bool("broken-bool", default: false)
                && settings.int("broken-int", default: 1) == 1
                && settings.double("broken-double", default: 2) == 2
                && settings.string("broken-string", default: "x") == "x"
                && settings.stringArray("broken-array", default: ["y"]) == ["y"],
            "a malformed value returns the plugin's fallback from every accessor"
        )
        check(
            settings.issues == [
                ConfigIssue(line: 7, section: "plugin.tabs", message: "invalid value `yes` for `broken-bool`; the key keeps its default"),
                ConfigIssue(line: 8, section: "plugin.tabs", message: "invalid value `4.5` for `broken-int`; the key keeps its default"),
                ConfigIssue(line: 9, section: "plugin.tabs", message: "invalid value `nan` for `broken-double`; the key keeps its default"),
                ConfigIssue(line: 10, section: "plugin.tabs", message: "invalid value `kitty` for `broken-string`; the key keeps its default"),
                ConfigIssue(line: 11, section: "plugin.tabs", message: "invalid value `a b` for `broken-array`; the key keeps its default"),
            ],
            "a malformed value records one issue at the line the daemon gave for the key"
        )
        check(
            settings.read == ["on", "count", "gap", "name", "hosts", "broken-bool", "broken-int", "broken-double",
                              "broken-string", "broken-array"]
                && settings.unread == ["never-read"],
            "every accessor marks its key read, malformed or not, and the rest of the section is unread"
        )

        settings.fail("width", "= -1 is below 0; the panel is 320 wide")
        check(
            settings.issues.last == ConfigIssue(
                line: 13, section: "plugin.tabs", message: "= -1 is below 0; the panel is 320 wide"
            ),
            "a plugin's own fail records an issue at the key's line"
        )
    }
}

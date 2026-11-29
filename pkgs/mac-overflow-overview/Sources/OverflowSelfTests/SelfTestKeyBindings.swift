@testable import OverflowKit
import CoreGraphics
import Foundation

enum DefaultChordFixture {
    static let rows: [(chord: String, flags: CGEventFlags, keyCode: UInt16, request: Ipc.Request)] = [
        ("cmd+h", .maskCommand, 4, Ipc.Request(command: "focus", args: ["left"])),
        ("cmd+l", .maskCommand, 37, Ipc.Request(command: "focus", args: ["right"])),
        ("cmd+k", .maskCommand, 40, Ipc.Request(command: "focus", args: ["up"])),
        ("cmd+j", .maskCommand, 38, Ipc.Request(command: "focus", args: ["down"])),
        ("cmd+left", .maskCommand, 123, Ipc.Request(command: "focus", args: ["left"])),
        ("cmd+right", .maskCommand, 124, Ipc.Request(command: "focus", args: ["right"])),
        ("cmd+up", .maskCommand, 126, Ipc.Request(command: "focus", args: ["up"])),
        ("cmd+down", .maskCommand, 125, Ipc.Request(command: "focus", args: ["down"])),
        ("cmd+shift+h", [.maskCommand, .maskShift], 4, Ipc.Request(command: "move", args: ["left"])),
        ("cmd+shift+l", [.maskCommand, .maskShift], 37, Ipc.Request(command: "move", args: ["right"])),
        ("cmd+shift+k", [.maskCommand, .maskShift], 40, Ipc.Request(command: "move", args: ["up"])),
        ("cmd+shift+j", [.maskCommand, .maskShift], 38, Ipc.Request(command: "move", args: ["down"])),
        ("cmd+shift+left", [.maskCommand, .maskShift], 123, Ipc.Request(command: "move", args: ["left"])),
        ("cmd+shift+right", [.maskCommand, .maskShift], 124, Ipc.Request(command: "move", args: ["right"])),
        ("cmd+shift+up", [.maskCommand, .maskShift], 126, Ipc.Request(command: "move", args: ["up"])),
        ("cmd+shift+down", [.maskCommand, .maskShift], 125, Ipc.Request(command: "move", args: ["down"])),
        ("opt+left", .maskAlternate, 123, Ipc.Request(command: "workspace", args: ["prev"])),
        ("opt+right", .maskAlternate, 124, Ipc.Request(command: "workspace", args: ["next"])),
        ("opt+shift+left", [.maskAlternate, .maskShift], 123, Ipc.Request(command: "move-node-to-workspace", args: ["prev", "--follow"])),
        ("opt+shift+right", [.maskAlternate, .maskShift], 124, Ipc.Request(command: "move-node-to-workspace", args: ["next", "--follow"])),
        ("cmd+tab", .maskCommand, 48, Ipc.Request(command: "overview", args: ["toggle"])),
        ("cmd+q", .maskCommand, 12, Ipc.Request(command: "close")),
        ("opt+f", .maskAlternate, 3, Ipc.Request(command: "fullscreen", args: ["toggle"])),
        ("opt+z", .maskAlternate, 6, Ipc.Request(command: "zen", args: ["toggle"])),
        ("cmd+1", .maskCommand, 18, Ipc.Request(command: "workspace", args: ["1"])),
        ("cmd+2", .maskCommand, 19, Ipc.Request(command: "workspace", args: ["2"])),
        ("cmd+3", .maskCommand, 20, Ipc.Request(command: "workspace", args: ["3"])),
        ("cmd+4", .maskCommand, 21, Ipc.Request(command: "workspace", args: ["4"])),
        ("cmd+5", .maskCommand, 23, Ipc.Request(command: "workspace", args: ["5"])),
        ("cmd+6", .maskCommand, 22, Ipc.Request(command: "workspace", args: ["6"])),
        ("cmd+7", .maskCommand, 26, Ipc.Request(command: "workspace", args: ["7"])),
        ("cmd+8", .maskCommand, 28, Ipc.Request(command: "workspace", args: ["8"])),
        ("cmd+9", .maskCommand, 25, Ipc.Request(command: "workspace", args: ["9"])),
        ("cmd+0", .maskCommand, 29, Ipc.Request(command: "workspace", args: ["10"])),
        ("opt+1", .maskAlternate, 18, Ipc.Request(command: "workspace", args: ["1"])),
        ("opt+2", .maskAlternate, 19, Ipc.Request(command: "workspace", args: ["2"])),
        ("opt+3", .maskAlternate, 20, Ipc.Request(command: "workspace", args: ["3"])),
        ("opt+4", .maskAlternate, 21, Ipc.Request(command: "workspace", args: ["4"])),
        ("opt+5", .maskAlternate, 23, Ipc.Request(command: "workspace", args: ["5"])),
        ("opt+6", .maskAlternate, 22, Ipc.Request(command: "workspace", args: ["6"])),
        ("opt+7", .maskAlternate, 26, Ipc.Request(command: "workspace", args: ["7"])),
        ("opt+8", .maskAlternate, 28, Ipc.Request(command: "workspace", args: ["8"])),
        ("opt+9", .maskAlternate, 25, Ipc.Request(command: "workspace", args: ["9"])),
        ("opt+0", .maskAlternate, 29, Ipc.Request(command: "workspace", args: ["10"])),
        ("cmd+ctrl+1", [.maskCommand, .maskControl], 18, Ipc.Request(command: "move-node-to-workspace", args: ["1"])),
        ("cmd+ctrl+2", [.maskCommand, .maskControl], 19, Ipc.Request(command: "move-node-to-workspace", args: ["2"])),
        ("cmd+ctrl+3", [.maskCommand, .maskControl], 20, Ipc.Request(command: "move-node-to-workspace", args: ["3"])),
        ("cmd+ctrl+4", [.maskCommand, .maskControl], 21, Ipc.Request(command: "move-node-to-workspace", args: ["4"])),
        ("cmd+ctrl+5", [.maskCommand, .maskControl], 23, Ipc.Request(command: "move-node-to-workspace", args: ["5"])),
        ("cmd+ctrl+6", [.maskCommand, .maskControl], 22, Ipc.Request(command: "move-node-to-workspace", args: ["6"])),
        ("cmd+ctrl+7", [.maskCommand, .maskControl], 26, Ipc.Request(command: "move-node-to-workspace", args: ["7"])),
        ("cmd+ctrl+8", [.maskCommand, .maskControl], 28, Ipc.Request(command: "move-node-to-workspace", args: ["8"])),
        ("cmd+ctrl+9", [.maskCommand, .maskControl], 25, Ipc.Request(command: "move-node-to-workspace", args: ["9"])),
        ("cmd+ctrl+0", [.maskCommand, .maskControl], 29, Ipc.Request(command: "move-node-to-workspace", args: ["10"])),
        ("ctrl+opt+1", [.maskControl, .maskAlternate], 18, Ipc.Request(command: "move-node-to-workspace", args: ["1"])),
        ("ctrl+opt+2", [.maskControl, .maskAlternate], 19, Ipc.Request(command: "move-node-to-workspace", args: ["2"])),
        ("ctrl+opt+3", [.maskControl, .maskAlternate], 20, Ipc.Request(command: "move-node-to-workspace", args: ["3"])),
        ("ctrl+opt+4", [.maskControl, .maskAlternate], 21, Ipc.Request(command: "move-node-to-workspace", args: ["4"])),
        ("ctrl+opt+5", [.maskControl, .maskAlternate], 23, Ipc.Request(command: "move-node-to-workspace", args: ["5"])),
        ("ctrl+opt+6", [.maskControl, .maskAlternate], 22, Ipc.Request(command: "move-node-to-workspace", args: ["6"])),
        ("ctrl+opt+7", [.maskControl, .maskAlternate], 26, Ipc.Request(command: "move-node-to-workspace", args: ["7"])),
        ("ctrl+opt+8", [.maskControl, .maskAlternate], 28, Ipc.Request(command: "move-node-to-workspace", args: ["8"])),
        ("ctrl+opt+9", [.maskControl, .maskAlternate], 25, Ipc.Request(command: "move-node-to-workspace", args: ["9"])),
        ("ctrl+opt+0", [.maskControl, .maskAlternate], 29, Ipc.Request(command: "move-node-to-workspace", args: ["10"])),
        ("cmd+opt+2", [.maskCommand, .maskAlternate], 19, Ipc.Request(command: "columns", args: ["2"])),
        ("cmd+opt+3", [.maskCommand, .maskAlternate], 20, Ipc.Request(command: "columns", args: ["3"])),
        ("cmd+opt+4", [.maskCommand, .maskAlternate], 21, Ipc.Request(command: "columns", args: ["4"])),
    ]

    static func chord(_ row: (chord: String, flags: CGEventFlags, keyCode: UInt16, request: Ipc.Request)) -> Chord {
        Chord(modifiers: ChordModifiers(flags: row.flags), keyCode: row.keyCode)
    }
}

extension SelfTest {
    mutating func keyBindings() {
        modifierFlagsAreTheFourMasks()
        keyNamesAreDistinct()
        chordTextsParseAndPrint()
        defaultBindingsMatchTheFixture()
        configKeepsBindsInFileOrder()
        bindsResolveAgainstTheInstalledCommands()
        keyMapLooksUpUserThenPluginThenDefault()
    }

    mutating func modifierFlagsAreTheFourMasks() {
        check(
            ChordModifiers(flags: [.maskCommand, .maskSecondaryFn, .maskAlphaShift, .maskNumericPad]) == .command
                && ChordModifiers(flags: [.maskAlternate, .maskControl, .maskShift]) == [.alternate, .control, .shift]
                && ChordModifiers(flags: []) == [],
            "a chord takes the four modifiers cmd, opt, ctrl and shift from event flags and no other bit"
        )
    }

    mutating func keyNamesAreDistinct() {
        let codes = KeyNames.all.compactMap(KeyNames.keyCode)
        check(
            KeyNames.all.count == 83 && codes.count == 83 && Set(codes).count == 83 && codes.allSatisfy { $0 < 128 },
            "every key name maps to a distinct key code below 128"
        )
        check(
            KeyNames.keyCode("a") == 0 && KeyNames.keyCode("f20") == 90 && KeyNames.keyCode("f21") == nil
                && KeyNames.keyCode("H") == nil && KeyNames.keyCode("hyper") == nil
                && KeyNames.keyCode("code:0") == 0 && KeyNames.keyCode("code:102") == 102
                && KeyNames.keyCode("code:65535") == 65535 && KeyNames.keyCode("code:65536") == nil
                && KeyNames.keyCode("code:x") == nil && KeyNames.keyCode("code:") == nil
                && KeyNames.keyCode("code:+5") == nil && KeyNames.keyCode("code: 5") == nil
                && KeyNames.name(of: 57) == "caps-lock" && KeyNames.name(of: 102) == "code:102",
            "key names are the lowercase positional names, and code:<n> names any other key"
        )
    }

    mutating func chordTextsParseAndPrint() {
        func parsed(_ text: String) -> Chord? {
            KeyBindings.parseChord(text)
        }
        check(
            parsed("cmd+h") == Chord(modifiers: .command, keyCode: 4)
                && parsed("shift + cmd + h") == Chord(modifiers: [.command, .shift], keyCode: 4)
                && parsed("ctrl+opt+delete") == Chord(modifiers: [.alternate, .control], keyCode: 51)
                && parsed("caps-lock") == Chord(modifiers: [], keyCode: 57)
                && parsed("code:57") == Chord(modifiers: [], keyCode: 57)
                && parsed("cmd+code:102") == Chord(modifiers: .command, keyCode: 102)
                && parsed("opt+shift+cmd+ctrl+space")
                    == Chord(modifiers: [.command, .alternate, .control, .shift], keyCode: 49),
            "a chord text is cmd, opt, ctrl and shift in any order, joined by + to one key name, with or without spaces"
        )
        check(
            ["", "cmd", "+h", "cmd++h", "cmd+cmd+h", "hyper+h", "fn+h", "alt+h", "option+h", "cmd+H", "cmd+F1", "cmd+code:", "cmd+code:x"]
                .allSatisfy { parsed($0) == nil },
            "a text with no key, an unknown modifier, a repeated modifier or an unknown key name is no chord"
        )
        check(
            KeyBindings.text(Chord(modifiers: [.shift, .command], keyCode: 4)) == "cmd+shift+h"
                && KeyBindings.text(Chord(modifiers: [], keyCode: 57)) == "caps-lock"
                && KeyBindings.text(Chord(modifiers: .alternate, keyCode: 102)) == "opt+code:102",
            "a chord prints its modifiers in the order cmd, ctrl, opt, shift, then its key"
        )
    }

    mutating func defaultBindingsMatchTheFixture() {
        check(
            KeyBindings.default.count == DefaultChordFixture.rows.count,
            "the default table holds exactly the fixture's chords"
        )
        for row in DefaultChordFixture.rows {
            let chord = DefaultChordFixture.chord(row)
            let command = ([row.request.command] + row.request.args).joined(separator: " ")
            check(
                KeyBindings.default[chord] == row.request && KeyBindings.text(chord) == row.chord,
                "the default table binds \(row.chord) to \(command)"
            )
        }
    }

    mutating func configKeepsBindsInFileOrder() {
        let load = Config.parse(
            """
            [binds]
            cmd+shift+h = "move left"
            "cmd+h" = none
            cmd+q = focus left   # a comment
            cmd+shift+h = close
            nonsense
            """
        )
        check(
            load.binds == [
                ConfigLoad.BindLine(line: 2, chord: "cmd+shift+h", command: "\"move left\""),
                ConfigLoad.BindLine(line: 3, chord: "\"cmd+h\"", command: "none"),
                ConfigLoad.BindLine(line: 4, chord: "cmd+q", command: "focus left"),
                ConfigLoad.BindLine(line: 5, chord: "cmd+shift+h", command: "close"),
            ],
            "[binds] is kept as the lines written: in file order, text as written, repeats included"
        )
        check(
            load.issues == [ConfigIssue(line: 6, section: "binds", message: "cannot parse `nonsense` as `key = value`")]
                && load.sections["binds"] == ["cmd+shift+h": "close", "\"cmd+h\"": "none", "cmd+q": "focus left"],
            "a line of [binds] that is not key = value is one issue at its line, and the dictionary keeps the last value of a repeated key"
        )
        check(Config.parse("visible-columns = 3").binds.isEmpty, "a document without [binds] has no binding lines")
    }

    mutating func bindsResolveAgainstTheInstalledCommands() {
        let load = Config.parse(
            """
            [binds]
            "cmd+shift+h" = "move left"
            cmd+q = none
            caps-lock = "caps-overlay:toggle"
            cmd+w = "wallpaper:toggle"
            hyper+x = focus left
            cmd+l = focuss left
            cmd+x = "no-such-plugin:toggle"
            cmd+h = fullscreen
            cmd+h = close
            cmd+y = none extra
            """
        )
        let resolved = KeyBindings.resolve(load.binds, pluginCommands: ["caps-overlay:toggle", "wallpaper:toggle"])
        check(
            resolved.table == [
                Chord(modifiers: [.command, .shift], keyCode: 4): Ipc.Request(command: "move", args: ["left"]),
                Chord(modifiers: .command, keyCode: 12): nil,
                Chord(modifiers: [], keyCode: 57): Ipc.Request(command: "caps-overlay:toggle"),
                Chord(modifiers: .command, keyCode: 13): Ipc.Request(command: "wallpaper:toggle"),
                Chord(modifiers: .command, keyCode: 4): Ipc.Request(command: "close"),
            ],
            "a binding is quoted or bare, none unbinds the chord, an installed plugin's command binds with or without a chord of its own, and the last of two lines wins"
        )
        check(
            resolved.issues.map(\.description) == [
                "line 6, [binds]: `hyper+x` cannot be parsed as a chord (cmd, ctrl, opt and shift joined by + to one key name); the line is skipped",
                "line 7, [binds]: `focuss left` is an unknown command; the line is skipped",
                "line 8, [binds]: `no-such-plugin:toggle` is an unknown command; the line is skipped",
                "line 10, [binds]: `cmd+h` is bound twice (first at line 9); the last line wins",
                "line 11, [binds]: `none extra` is an unknown command; the line is skipped",
            ],
            "a chord that does not parse, a command nobody installed and a chord bound twice are each one issue at its line, naming the first of the two lines"
        )
        let map = KeyMap(user: resolved.table, plugins: PluginChords())
        check(
            map.request(keyCode: 37, modifiers: .command) == Ipc.Request(command: "focus", args: ["right"])
                && map.request(keyCode: 13, modifiers: .command) == Ipc.Request(command: "wallpaper:toggle"),
            "a dropped line leaves the default for its chord, and a bound plugin command answers from the user table"
        )
        let empty = KeyBindings.resolve(Config.parse("visible-columns = 3").binds, pluginCommands: [])
        check(empty.table.isEmpty && empty.issues.isEmpty, "no [binds] lines resolve to no user bindings and no issue")
    }

    mutating func keyMapLooksUpUserThenPluginThenDefault() {
        let plugins = PluginChords()
        var enabled = true
        let toggle = Ipc.Request(command: "caps-overlay:toggle")
        plugins.add(
            PluginChordSpec(keyCode: 57, modifiers: [], request: toggle, isEnabled: { enabled }), owner: "caps-overlay"
        )
        let binds = KeyBindings.resolve(
            Config.parse("[binds]\ncmd+h = \"move left\"\ncmd+q = none").binds, pluginCommands: []
        ).table
        let map = KeyMap(user: binds, plugins: plugins)
        check(
            map.request(keyCode: 4, modifiers: .command) == Ipc.Request(command: "move", args: ["left"])
                && map.request(keyCode: 12, modifiers: .command) == nil,
            "a user binding answers before the default, and a user binding of none ends the lookup with no request"
        )
        check(
            map.request(keyCode: 37, modifiers: .command) == Ipc.Request(command: "focus", args: ["right"])
                && map.request(keyCode: 9, modifiers: .command) == nil,
            "a chord nobody bound answers from the default table, and a chord nobody bound or tabled answers nothing"
        )
        check(map.request(keyCode: 57, modifiers: []) == toggle, "a plugin's chord answers where the default table has nothing")
        enabled = false
        check(map.request(keyCode: 57, modifiers: []) == nil, "a plugin's chord whose plugin is disabled answers nothing")
        enabled = true
        let silenced = KeyBindings.resolve(Config.parse("[binds]\ncaps-lock = none").binds, pluginCommands: []).table
        check(
            KeyMap(user: silenced, plugins: plugins).request(keyCode: 57, modifiers: []) == nil,
            "a user binding of none silences a plugin's chord too"
        )
        let rebound = KeyBindings.resolve(
            Config.parse("[binds]\ncaps-lock = \"focus left\"").binds, pluginCommands: []
        ).table
        check(
            KeyMap(user: rebound, plugins: plugins).request(keyCode: 57, modifiers: [])
                == Ipc.Request(command: "focus", args: ["left"])
                && KeyBindings.default[Chord(modifiers: [], keyCode: 57)] == nil,
            "for one chord with a user binding and a plugin's chord the user binding answers, and the default table holds nothing for it"
        )
    }
}

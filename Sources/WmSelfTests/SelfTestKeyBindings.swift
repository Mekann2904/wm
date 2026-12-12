@testable import WmCore
import CoreGraphics
import Foundation
@testable import WmKernel

extension SelfTest {
    mutating func keyBindings() {
        modifierFlagsAreTheFourMasks()
        keyNamesAreDistinct()
        chordTextsParseAndPrint()
        configKeepsBindsInFileOrder()
        bindsResolveAgainstTheInstalledCommands()
        keyMapLooksUpUserThenPlugin()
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
            Chord(modifiers: [.shift, .command], keyCode: 4).text == "cmd+shift+h"
                && Chord(modifiers: [], keyCode: 57).text == "caps-lock"
                && Chord(modifiers: .alternate, keyCode: 102).text == "opt+code:102",
            "a chord prints its modifiers in the order cmd, ctrl, opt, shift, then its key"
        )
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
        let resolved = KeyBindings.resolve(load.binds, registry: CommandRegistry(accepting: ["caps-overlay:toggle", "fullscreen", "wallpaper:toggle"]))
        check(
            resolved.table == [
                Chord(modifiers: [.command, .shift], keyCode: 4): Ipc.Request(command: "move", args: ["left"]),
                Chord(modifiers: .command, keyCode: 12): nil,
                Chord(modifiers: [], keyCode: 57): Ipc.Request(command: "caps-overlay:toggle"),
                Chord(modifiers: .command, keyCode: 13): Ipc.Request(command: "wallpaper:toggle"),
                Chord(modifiers: .command, keyCode: 4): Ipc.Request(command: "close"),
            ],
            "a binding is quoted or bare, none unbinds the chord, an installed plugin's command (under its moved core name too) binds, and the last of two lines wins"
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
            map.request(keyCode: 37, modifiers: .command) == nil
                && map.request(keyCode: 13, modifiers: .command) == Ipc.Request(command: "wallpaper:toggle"),
            "a dropped line leaves its chord unbound because core binds nothing of its own, and a bound plugin command answers from the user table"
        )
        let empty = KeyBindings.resolve(Config.parse("visible-columns = 3").binds, registry: CommandRegistry())
        check(empty.table.isEmpty && empty.issues.isEmpty, "no [binds] lines resolve to no user bindings and no issue")
    }

    mutating func keyMapLooksUpUserThenPlugin() {
        let plugins = PluginChords()
        var enabled = true
        let toggle = Ipc.Request(command: "caps-overlay:toggle")
        plugins.add(
            PluginChordSpec(keyCode: 57, modifiers: [], request: toggle, isEnabled: { enabled }), owner: "caps-overlay"
        )
        let binds = KeyBindings.resolve(
            Config.parse("[binds]\ncmd+h = \"move left\"\ncmd+q = none").binds, registry: CommandRegistry()
        ).table
        let map = KeyMap(user: binds, plugins: plugins)
        check(
            map.request(keyCode: 4, modifiers: .command) == Ipc.Request(command: "move", args: ["left"])
                && map.request(keyCode: 12, modifiers: .command) == nil,
            "a user binding answers before a plugin's chord, and a user binding of none ends the lookup with no request"
        )
        check(
            map.request(keyCode: 37, modifiers: .command) == nil
                && map.request(keyCode: 9, modifiers: .command) == nil,
            "a chord nobody bound answers nothing"
        )
        check(map.request(keyCode: 57, modifiers: []) == toggle, "a plugin's chord answers where no user binding exists")
        enabled = false
        check(map.request(keyCode: 57, modifiers: []) == nil, "a plugin's chord whose plugin is disabled answers nothing")
        enabled = true
        let silenced = KeyBindings.resolve(Config.parse("[binds]\ncaps-lock = none").binds, registry: CommandRegistry()).table
        check(
            KeyMap(user: silenced, plugins: plugins).request(keyCode: 57, modifiers: []) == nil,
            "a user binding of none silences a plugin's chord too"
        )
        let rebound = KeyBindings.resolve(
            Config.parse("[binds]\ncaps-lock = \"focus left\"").binds, registry: CommandRegistry()
        ).table
        check(
            KeyMap(user: rebound, plugins: plugins).request(keyCode: 57, modifiers: [])
                == Ipc.Request(command: "focus", args: ["left"]),
            "for one chord with a user binding and a plugin's chord the user binding answers"
        )
    }
}

@testable import WmCore
import CoreGraphics
import Foundation
@testable import WmKernel

extension SelfTest {
    mutating func pluginChords() {
        let registry = PluginChords()
        var enabled = true
        let caps = PluginChordSpec(
            keyCode: 57, modifiers: [], request: Ipc.Request(command: "caps-overlay:toggle"), isEnabled: { enabled }
        )
        let toggle = PluginChordSpec(
            keyCode: 57, modifiers: [], request: Ipc.Request(command: "wallpaper:toggle"), isEnabled: { true }
        )
        var accepted = true
        let lines = capturedStderr { accepted = registry.add(caps, owner: "caps-overlay") }
        check(
            accepted && lines.isEmpty,
            "a plugin registers a chord under its name without a line"
        )
        check(
            registry.request(keyCode: 57, modifiers: []) == caps.request
                && registry.entry(for: Chord(modifiers: [], keyCode: 57))?.owner == "caps-overlay",
            "a registered chord answers its request and remembers its owner"
        )
        enabled = false
        check(registry.request(keyCode: 57, modifiers: []) == nil, "a chord whose plugin reports it disabled answers nothing")
        enabled = true
        check(
            registry.request(keyCode: 57, modifiers: .command) == nil && registry.request(keyCode: 56, modifiers: []) == nil,
            "a chord matches one key code under exactly its modifiers"
        )

        let cmdH = PluginChordSpec(
            keyCode: 4, modifiers: .command, request: Ipc.Request(command: "wallpaper:toggle"), isEnabled: { true }
        )
        var tookAShippedChord = true
        let shippedLines = capturedStderr { tookAShippedChord = registry.add(cmdH, owner: "wallpaper") }
        check(
            tookAShippedChord && shippedLines.isEmpty
                && registry.request(keyCode: 4, modifiers: .command) == cmdH.request,
            "a chord a shipped table binds is a plugin's to take: core holds no default table to refuse it"
        )

        var tookTwice = true
        let twiceLines = capturedStderr { tookTwice = registry.add(toggle, owner: "wallpaper") }
        check(
            !tookTwice && registry.entry(for: Chord(modifiers: [], keyCode: 57))?.owner == "caps-overlay",
            "a second owner of a chord is refused and the first owner keeps it"
        )
        check(
            twiceLines == [
                "[wm] plugin wallpaper: chord caps-lock refused: "
                    + "plugin caps-overlay registered it first (caps-overlay:toggle)",
            ],
            "that refusal names both owners and both commands"
        )

        let eisu = PluginChordSpec(
            keyCode: 102, modifiers: [], request: Ipc.Request(command: "wallpaper:toggle"), isEnabled: { true }
        )
        var tookEisu = true
        let eisuLines = capturedStderr { tookEisu = registry.add(eisu, owner: "wallpaper") }
        var tookEisuCommand = true
        let eisuCommandLines = capturedStderr {
            tookEisuCommand = registry.add(
                PluginChordSpec(keyCode: 102, modifiers: .command, request: eisu.request, isEnabled: { true }),
                owner: "wallpaper"
            )
        }
        check(
            !tookEisu && !tookEisuCommand && registry.entry(for: Chord(modifiers: [], keyCode: 102)) == nil
                && registry.entry(for: Chord(modifiers: .command, keyCode: 102)) == nil,
            "the eisu key is refused for a plugin, alone or under modifiers, and leaves the table as it was"
        )
        check(
            eisuLines == [
                "[wm] plugin wallpaper: chord code:102 refused: the eisu key (code 102) is a hold key, not a chord",
            ] && eisuCommandLines == [
                "[wm] plugin wallpaper: chord cmd+code:102 refused: the eisu key (code 102) is a hold key, not a chord",
            ],
            "that refusal names the owner and the chord"
        )

        let engine = Self.isolatedEngine(config: Config(), monitors: [])
        var outside = true
        let outsideLines = capturedStderr { outside = engine.add(chord: caps) }
        check(
            !outside && outsideLines == [
                "[wm] chord caps-lock refused: a plugin registers its chords while it is constructed",
            ],
            "a chord added outside the plugin's construction is refused with one line"
        )
        var inside = false
        let served = engine.serving("caps-overlay") { () -> String? in
            inside = engine.add(chord: caps)
            return engine.pluginBeingServed
        }
        check(
            inside && served == "caps-overlay" && engine.pluginBeingServed == nil
                && engine.chords.request(keyCode: 57, modifiers: []) == caps.request,
            "inside engine.serving the chord is registered for that plugin, and no plugin is served afterwards"
        )
    }
}

extension SelfTest {
    mutating func pluginHoldsAndPointers() {
        let hold = PluginHoldSpec(keyCode: 5, window: 0.25, request: { _ in nil })
        let holds = PluginHolds()
        var accepted = true
        let lines = capturedStderr { accepted = holds.add(hold, owner: "caps-overlay") }
        check(
            accepted && lines.isEmpty && holds.spec?.keyCode == 5 && holds.spec?.window == 0.25,
            "a plugin registers its hold under its name without a line"
        )
        var tookTwice = true
        let twiceLines = capturedStderr {
            tookTwice = holds.add(
                PluginHoldSpec(keyCode: 6, window: 0.1, request: { _ in nil }), owner: "wallpaper"
            )
        }
        check(
            !tookTwice && holds.spec?.keyCode == 5,
            "a second owner of the hold is refused and the first owner keeps it"
        )
        check(
            twiceLines == [
                "[wm] plugin wallpaper: hold z refused: plugin caps-overlay registered it first",
            ],
            "that refusal names the owner, the key and the first owner"
        )

        let engine = Self.isolatedEngine(config: Config(), monitors: [])
        var outsideHold = true
        let outsideHoldLines = capturedStderr { outsideHold = engine.add(hold: hold) }
        check(
            !outsideHold
                && outsideHoldLines == ["[wm] hold g refused: a plugin registers its hold while it is constructed"]
                && engine.holds.spec == nil,
            "a hold added outside the plugin's construction is refused with one line"
        )
        var inside = false
        _ = engine.serving("caps-overlay") { () -> Bool in
            inside = engine.add(hold: hold)
            return inside
        }
        check(
            inside && engine.holds.spec?.keyCode == 5,
            "inside engine.serving the hold is registered for that plugin"
        )
    }
}

@testable import OverflowKit
import CoreGraphics
import Foundation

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
        var tookDefault = true
        let defaultLines = capturedStderr { tookDefault = registry.add(cmdH, owner: "wallpaper") }
        check(
            !tookDefault && registry.entry(for: Chord(modifiers: .command, keyCode: 4)) == nil,
            "a default chord is refused and leaves the table as it was"
        )
        check(
            defaultLines == ["[mac-overflow-overview] plugin wallpaper: chord cmd+h refused: it is a default binding (focus left)"],
            "that refusal names the owner, the chord and the default command"
        )

        var tookTwice = true
        let twiceLines = capturedStderr { tookTwice = registry.add(toggle, owner: "wallpaper") }
        check(
            !tookTwice && registry.entry(for: Chord(modifiers: [], keyCode: 57))?.owner == "caps-overlay",
            "a second owner of a chord is refused and the first owner keeps it"
        )
        check(
            twiceLines == [
                "[mac-overflow-overview] plugin wallpaper: chord caps-lock refused: "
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
                "[mac-overflow-overview] plugin wallpaper: chord code:102 refused: the eisu key (code 102) is core's modal layer",
            ] && eisuCommandLines == [
                "[mac-overflow-overview] plugin wallpaper: chord cmd+code:102 refused: the eisu key (code 102) is core's modal layer",
            ],
            "that refusal names the owner and the chord"
        )

        let engine = Self.isolatedEngine(config: Config(), monitors: [])
        var outside = true
        let outsideLines = capturedStderr { outside = engine.add(chord: caps) }
        check(
            !outside && outsideLines == [
                "[mac-overflow-overview] chord caps-lock refused: a plugin registers its chords while it is constructed",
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

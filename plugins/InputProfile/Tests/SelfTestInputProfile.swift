@testable import InputProfile
import CoreGraphics
import Foundation
import WmCore
import WmSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in chordTable(&test) },
        { test in holdLayer(&test) },
    ]
}

/// The table this build ships with, written out as the operator reads it: the
/// chord text, the event flags and key code a keydown carries, and the request
/// that must fire.
private let chordFixture: [(chord: String, flags: CGEventFlags, keyCode: UInt16, request: Ipc.Request)] = [
    ("cmd+q", .maskCommand, 12, Ipc.Request(command: "close")),
    ("opt+f", .maskAlternate, 3, Ipc.Request(command: "fullscreen", args: ["toggle"])),
    ("opt+z", .maskAlternate, 6, Ipc.Request(command: "zen", args: ["toggle"])),
]

func chordTable(_ test: inout SelfTest) {
    test.check(
        ProfileChords.rows.count == chordFixture.count && ProfileChords.rows.count == 3,
        "the plugin's table holds exactly the fixture's 3 chords"
    )
    for row in chordFixture {
        let chord = Chord(modifiers: ChordModifiers(flags: row.flags), keyCode: row.keyCode)
        let command = ([row.request.command] + row.request.args).joined(separator: " ")
        test.check(
            ProfileChords.rows.contains { $0.chord == chord && $0.request == row.request }
                && chord.text == row.chord,
            "the plugin binds \(row.chord) to \(command)"
        )
    }
    let chords = ProfileChords.rows.map(\.chord)
    test.check(
        Set(chords).count == chords.count,
        "no chord is in the table twice, so no row silently replaces another"
    )
    test.check(
        !chords.contains { $0.keyCode == KeyNames.eisuKeyCode },
        "the table leaves the eisu key to the hold layer instead of binding it as a chord"
    )
}

func holdLayer(_ test: inout SelfTest) {
    let host = FakePluginHost()
    _ = Feature(context: PluginContext(
        config: Config(), host: host, settings: .fixture([:], plugin: "input-profile"),
        stateDirectory: FileManager.default.temporaryDirectory
    ))
    test.check(host.chords.count == chordFixture.count && chordFixture.allSatisfy { expected in
        host.chords.contains {
            $0.keyCode == expected.keyCode && $0.modifiers == ChordModifiers(flags: expected.flags)
                && $0.request == expected.request && $0.isEnabled()
        }
    }, "initialization registers all enabled profile chords")
    guard host.holds.count == 1, let spec = host.holds.first else {
        test.check(false, "initialization registers exactly one hold layer")
        return
    }
    test.check(Set(Feature.commands.map(\.name)).isSuperset(of: ["input-profile:cmd-w", "input-profile:finder"]),
               "both hold-layer plugin commands are registered")
    test.check(
        spec.keyCode == KeyNames.eisuKeyCode && spec.keyCode == 102 && spec.window == 0.3,
        "the hold is the JIS Eisu key (code 102) with a 0.3 s window"
    )
    test.check(
        spec.request(spec.keyCode) == nil,
        "the hold key answers no request of its own"
    )
    for (keyCode, request, label) in [
        (12, Ipc.Request(command: "close"), "Q closes like Command-Q"),
        (13, Ipc.Request(command: "input-profile:cmd-w"), "W sends Command-W to the app"),
        (14, Ipc.Request(command: "input-profile:finder"), "E opens Finder"),
        (15, Ipc.Request(command: "reload-config"), "R reloads the configuration"),
        (0, Ipc.Request(command: "pan", args: ["-1"]), "A pans left"),
        (3, Ipc.Request(command: "pan", args: ["+1"]), "F pans right"),
        (1, Ipc.Request(command: "workspace", args: ["prev"]), "S switches to the previous workspace (上)"),
        (2, Ipc.Request(command: "workspace", args: ["next"]), "D switches to the next workspace (下)"),
        (19, Ipc.Request(command: "columns", args: ["2"]), "2 shows two columns"),
        (20, Ipc.Request(command: "columns", args: ["3"]), "3 shows three columns"),
        (21, Ipc.Request(command: "columns", args: ["4"]), "4 shows four columns"),
        (5, Ipc.Request(command: "focus", args: ["game"]), "G switches between the game and the last app"),
        (48, Ipc.Request(command: "overview", args: ["toggle"]), "Tab toggles the overview"),
    ] {
        test.check(spec.request(UInt16(keyCode)) == request, "eisu: \(label)")
    }
    test.check(
        spec.request(4) == nil,
        "eisu: keys outside the chord table pass through to the app"
    )
    test.check(
        spec.singlePressKeys == [12, 13, 14, 15] && ProfileHold.panKeys.count == 2
            && ProfileHold.workspaceKeys.count == 2 && ProfileHold.columnKeys.count == 3
            && ProfileHold.overviewKey == 48,
        "the maps hold four single-press actions, two pans, two workspaces, three column counts and Tab"
    )
}

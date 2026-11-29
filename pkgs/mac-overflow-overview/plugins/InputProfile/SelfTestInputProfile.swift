import CoreGraphics
import Foundation
import OverflowKit
import OverflowSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in chordTable(&test) },
        { test in holdLayer(&test) },
        { test in pointerLayer(&test) },
    ]
}

/// The table this build ships with, written out as the operator reads it: the
/// chord text, the event flags and key code a keydown carries, and the request
/// that must fire.
private let chordFixture: [(chord: String, flags: CGEventFlags, keyCode: UInt16, request: Ipc.Request)] = [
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

func chordTable(_ test: inout SelfTest) {
    test.check(
        ProfileChords.rows.count == chordFixture.count && ProfileChords.rows.count == 67,
        "the plugin's table holds exactly the fixture's 67 chords"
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
    let spec = ProfileHold.makeSpec()
    test.check(
        spec.keyCode == KeyNames.eisuKeyCode && spec.keyCode == 102 && spec.window == 0.3,
        "the hold is the JIS Eisu key (code 102) with a 0.3 s window"
    )
    test.check(
        spec.request(spec.keyCode) == nil,
        "the hold key answers no request of its own, so pressing it alone switches the input source on release"
    )
    for (keyCode, request, label) in [
        (12, Ipc.Request(command: "move", args: ["left"]), "Q moves left"),
        (13, Ipc.Request(command: "move", args: ["up"]), "W moves up"),
        (14, Ipc.Request(command: "move", args: ["down"]), "E moves down"),
        (15, Ipc.Request(command: "move", args: ["right"]), "R moves right"),
        (0, Ipc.Request(command: "pan", args: ["-1"]), "A pans left"),
        (3, Ipc.Request(command: "pan", args: ["+1"]), "F pans right"),
        (1, Ipc.Request(command: "workspace", args: ["prev"]), "S switches to the previous workspace (上)"),
        (2, Ipc.Request(command: "workspace", args: ["next"]), "D switches to the next workspace (下)"),
    ] {
        test.check(spec.request(UInt16(keyCode)) == request, "eisu: \(label)")
    }
    test.check(
        spec.request(5) == nil,
        "eisu: keys outside the chord table pass through to the app"
    )
    test.check(
        ProfileHold.moveKeys.count == 4 && ProfileHold.panKeys.count == 2 && ProfileHold.workspaceKeys.count == 2,
        "the three maps hold the four moves, two pans and two workspaces and nothing else"
    )
}

func pointerLayer(_ test: inout SelfTest) {
    let spec = ProfilePointer.makeSpec()
    test.check(
        spec.modifiers == .alternate && !spec.wheelAllowsShift && spec.clickAllowsShift,
        "the pointer chords are Option alone, Shift is not the pan chord but Shift+click still moves a window"
    )
    test.check(
        spec.wheel(2) == Ipc.Request(command: "pan", args: ["+2"])
            && spec.wheel(-3) == Ipc.Request(command: "pan", args: ["-3"]),
        "wheel: a forward batch pans forward by its step count and a backward batch pans back"
    )
    test.check(spec.wheel(0) == nil, "wheel: a batch of no steps sends nothing")
    test.check(
        spec.click(true, false) == Ipc.Request(command: "workspace", args: ["next"]),
        "click: Option+right goes to the next workspace"
    )
    test.check(
        spec.click(false, false) == Ipc.Request(command: "workspace", args: ["prev"]),
        "click: Option+left goes to the previous workspace"
    )
    test.check(
        spec.click(false, true) == Ipc.Request(command: "move-node-to-workspace", args: ["prev", "--follow"]),
        "click: Option+Shift+left moves the window back with follow"
    )
    test.check(
        spec.click(true, true) == Ipc.Request(command: "move-node-to-workspace", args: ["next", "--follow"]),
        "click: Option+Shift+right moves the window forward with follow"
    )
}

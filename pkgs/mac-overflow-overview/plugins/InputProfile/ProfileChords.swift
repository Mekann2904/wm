import Carbon.HIToolbox
import OverflowKit

/// The chord table this build ships with. Core binds nothing of its own, so
/// every row here is the `input-profile` plugin's policy and every one of them
/// can be replaced through `[binds]`.
enum ProfileChords {
    static let rows: [(chord: Chord, request: Ipc.Request)] = [
        (chord(kVK_ANSI_H, [.command]), request("focus", ["left"])),
        (chord(kVK_ANSI_L, [.command]), request("focus", ["right"])),
        (chord(kVK_ANSI_K, [.command]), request("focus", ["up"])),
        (chord(kVK_ANSI_J, [.command]), request("focus", ["down"])),
        (chord(kVK_LeftArrow, [.command]), request("focus", ["left"])),
        (chord(kVK_RightArrow, [.command]), request("focus", ["right"])),
        (chord(kVK_UpArrow, [.command]), request("focus", ["up"])),
        (chord(kVK_DownArrow, [.command]), request("focus", ["down"])),
        (chord(kVK_ANSI_H, [.command, .shift]), request("move", ["left"])),
        (chord(kVK_ANSI_L, [.command, .shift]), request("move", ["right"])),
        (chord(kVK_ANSI_K, [.command, .shift]), request("move", ["up"])),
        (chord(kVK_ANSI_J, [.command, .shift]), request("move", ["down"])),
        (chord(kVK_LeftArrow, [.command, .shift]), request("move", ["left"])),
        (chord(kVK_RightArrow, [.command, .shift]), request("move", ["right"])),
        (chord(kVK_UpArrow, [.command, .shift]), request("move", ["up"])),
        (chord(kVK_DownArrow, [.command, .shift]), request("move", ["down"])),
        (chord(kVK_LeftArrow, [.alternate]), request("workspace", ["prev"])),
        (chord(kVK_RightArrow, [.alternate]), request("workspace", ["next"])),
        (chord(kVK_LeftArrow, [.alternate, .shift]), request("move-node-to-workspace", ["prev", "--follow"])),
        (chord(kVK_RightArrow, [.alternate, .shift]), request("move-node-to-workspace", ["next", "--follow"])),
        (chord(kVK_Tab, [.command]), request("overview", ["toggle"])),
        (chord(kVK_ANSI_Q, [.command]), request("close")),
        (chord(kVK_ANSI_F, [.alternate]), request("fullscreen", ["toggle"])),
        (chord(kVK_ANSI_Z, [.alternate]), request("zen", ["toggle"])),
        (chord(kVK_ANSI_1, [.command]), request("workspace", ["1"])),
        (chord(kVK_ANSI_1, [.alternate]), request("workspace", ["1"])),
        (chord(kVK_ANSI_2, [.command]), request("workspace", ["2"])),
        (chord(kVK_ANSI_2, [.alternate]), request("workspace", ["2"])),
        (chord(kVK_ANSI_3, [.command]), request("workspace", ["3"])),
        (chord(kVK_ANSI_3, [.alternate]), request("workspace", ["3"])),
        (chord(kVK_ANSI_4, [.command]), request("workspace", ["4"])),
        (chord(kVK_ANSI_4, [.alternate]), request("workspace", ["4"])),
        (chord(kVK_ANSI_5, [.command]), request("workspace", ["5"])),
        (chord(kVK_ANSI_5, [.alternate]), request("workspace", ["5"])),
        (chord(kVK_ANSI_6, [.command]), request("workspace", ["6"])),
        (chord(kVK_ANSI_6, [.alternate]), request("workspace", ["6"])),
        (chord(kVK_ANSI_7, [.command]), request("workspace", ["7"])),
        (chord(kVK_ANSI_7, [.alternate]), request("workspace", ["7"])),
        (chord(kVK_ANSI_8, [.command]), request("workspace", ["8"])),
        (chord(kVK_ANSI_8, [.alternate]), request("workspace", ["8"])),
        (chord(kVK_ANSI_9, [.command]), request("workspace", ["9"])),
        (chord(kVK_ANSI_9, [.alternate]), request("workspace", ["9"])),
        (chord(kVK_ANSI_0, [.command]), request("workspace", ["10"])),
        (chord(kVK_ANSI_0, [.alternate]), request("workspace", ["10"])),
        (chord(kVK_ANSI_1, [.command, .control]), request("move-node-to-workspace", ["1"])),
        (chord(kVK_ANSI_1, [.alternate, .control]), request("move-node-to-workspace", ["1"])),
        (chord(kVK_ANSI_2, [.command, .control]), request("move-node-to-workspace", ["2"])),
        (chord(kVK_ANSI_2, [.alternate, .control]), request("move-node-to-workspace", ["2"])),
        (chord(kVK_ANSI_3, [.command, .control]), request("move-node-to-workspace", ["3"])),
        (chord(kVK_ANSI_3, [.alternate, .control]), request("move-node-to-workspace", ["3"])),
        (chord(kVK_ANSI_4, [.command, .control]), request("move-node-to-workspace", ["4"])),
        (chord(kVK_ANSI_4, [.alternate, .control]), request("move-node-to-workspace", ["4"])),
        (chord(kVK_ANSI_5, [.command, .control]), request("move-node-to-workspace", ["5"])),
        (chord(kVK_ANSI_5, [.alternate, .control]), request("move-node-to-workspace", ["5"])),
        (chord(kVK_ANSI_6, [.command, .control]), request("move-node-to-workspace", ["6"])),
        (chord(kVK_ANSI_6, [.alternate, .control]), request("move-node-to-workspace", ["6"])),
        (chord(kVK_ANSI_7, [.command, .control]), request("move-node-to-workspace", ["7"])),
        (chord(kVK_ANSI_7, [.alternate, .control]), request("move-node-to-workspace", ["7"])),
        (chord(kVK_ANSI_8, [.command, .control]), request("move-node-to-workspace", ["8"])),
        (chord(kVK_ANSI_8, [.alternate, .control]), request("move-node-to-workspace", ["8"])),
        (chord(kVK_ANSI_9, [.command, .control]), request("move-node-to-workspace", ["9"])),
        (chord(kVK_ANSI_9, [.alternate, .control]), request("move-node-to-workspace", ["9"])),
        (chord(kVK_ANSI_0, [.command, .control]), request("move-node-to-workspace", ["10"])),
        (chord(kVK_ANSI_0, [.alternate, .control]), request("move-node-to-workspace", ["10"])),
        (chord(kVK_ANSI_2, [.command, .alternate]), request("columns", ["2"])),
        (chord(kVK_ANSI_3, [.command, .alternate]), request("columns", ["3"])),
        (chord(kVK_ANSI_4, [.command, .alternate]), request("columns", ["4"])),
    ]

    static func register(on host: any PluginHost) {
        for row in rows {
            host.add(
                chord: PluginChordSpec(
                    keyCode: row.chord.keyCode,
                    modifiers: row.chord.modifiers,
                    request: row.request,
                    isEnabled: { true }
                )
            )
        }
    }

    private static func chord(_ keyCode: Int, _ modifiers: ChordModifiers) -> Chord {
        Chord(modifiers: modifiers, keyCode: UInt16(keyCode))
    }

    private static func request(_ command: String, _ args: [String] = []) -> Ipc.Request {
        Ipc.Request(command: command, args: args)
    }
}

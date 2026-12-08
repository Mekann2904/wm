import Carbon.HIToolbox
import WmCore

/// The chord table this build ships with. Core binds nothing of its own, so
/// every row here is the `input-profile` plugin's policy and every one of them
/// can be replaced through `[binds]`. Everything modal lives in the Eisu hold
/// layer beside this file.
enum ProfileChords {
    static let rows: [(chord: Chord, request: Ipc.Request)] = [
        (chord(kVK_ANSI_Q, [.command]), request("close")),
        (chord(kVK_ANSI_F, [.alternate]), request("fullscreen", ["toggle"])),
        (chord(kVK_ANSI_Z, [.alternate]), request("zen", ["toggle"])),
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

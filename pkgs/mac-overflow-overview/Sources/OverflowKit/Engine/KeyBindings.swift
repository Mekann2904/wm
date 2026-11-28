import Carbon.HIToolbox
import Foundation

enum KeyNames {
    static let eisuKeyCode = UInt16(kVK_JIS_Eisu)

    private static let codes: [String: Int] = [
        "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E,
        "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J,
        "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O,
        "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
        "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y,
        "z": kVK_ANSI_Z, "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
        "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8,
        "9": kVK_ANSI_9, "space": kVK_Space, "tab": kVK_Tab, "return": kVK_Return, "delete": kVK_Delete,
        "escape": kVK_Escape, "help": kVK_Help, "home": kVK_Home, "end": kVK_End, "page-up": kVK_PageUp,
        "page-down": kVK_PageDown, "forward-delete": kVK_ForwardDelete, "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow,
        "down": kVK_DownArrow, "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4,
        "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9,
        "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12, "f13": kVK_F13, "f14": kVK_F14,
        "f15": kVK_F15, "f16": kVK_F16, "f17": kVK_F17, "f18": kVK_F18, "f19": kVK_F19,
        "f20": kVK_F20, "grave": kVK_ANSI_Grave, "minus": kVK_ANSI_Minus, "equal": kVK_ANSI_Equal, "left-bracket": kVK_ANSI_LeftBracket,
        "right-bracket": kVK_ANSI_RightBracket, "backslash": kVK_ANSI_Backslash, "semicolon": kVK_ANSI_Semicolon, "quote": kVK_ANSI_Quote, "comma": kVK_ANSI_Comma,
        "period": kVK_ANSI_Period, "slash": kVK_ANSI_Slash, "caps-lock": kVK_CapsLock,
    ]
    static let all = codes.keys.sorted()
    private static let names: [UInt16: String] = Dictionary(
        codes.map { (UInt16($0.value), $0.key) }, uniquingKeysWith: { first, _ in first }
    )

    static func keyCode(_ name: String) -> UInt16? {
        if let code = codes[name] { return UInt16(code) }
        guard name.hasPrefix("code:") else { return nil }
        let digits = name.dropFirst("code:".count)
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }), let code = UInt16(digits) else { return nil }
        return code
    }

    static func name(of keyCode: UInt16) -> String {
        names[keyCode] ?? "code:\(keyCode)"
    }
}

enum KeyBindings {
    struct Resolved {
        var table: [Chord: Ipc.Request?] = [:]
        var issues: [ConfigIssue] = []
    }

    static let `default`: [Chord: Ipc.Request] = [
chord(kVK_ANSI_H, [.command]): request("focus", ["left"]),
        chord(kVK_ANSI_L, [.command]): request("focus", ["right"]),
        chord(kVK_ANSI_K, [.command]): request("focus", ["up"]),
        chord(kVK_ANSI_J, [.command]): request("focus", ["down"]),
        chord(kVK_LeftArrow, [.command]): request("focus", ["left"]),
        chord(kVK_RightArrow, [.command]): request("focus", ["right"]),
        chord(kVK_UpArrow, [.command]): request("focus", ["up"]),
        chord(kVK_DownArrow, [.command]): request("focus", ["down"]),
        chord(kVK_ANSI_H, [.command, .shift]): request("move", ["left"]),
        chord(kVK_ANSI_L, [.command, .shift]): request("move", ["right"]),
        chord(kVK_ANSI_K, [.command, .shift]): request("move", ["up"]),
        chord(kVK_ANSI_J, [.command, .shift]): request("move", ["down"]),
        chord(kVK_LeftArrow, [.command, .shift]): request("move", ["left"]),
        chord(kVK_RightArrow, [.command, .shift]): request("move", ["right"]),
        chord(kVK_UpArrow, [.command, .shift]): request("move", ["up"]),
        chord(kVK_DownArrow, [.command, .shift]): request("move", ["down"]),
        chord(kVK_LeftArrow, [.alternate]): request("workspace", ["prev"]),
        chord(kVK_RightArrow, [.alternate]): request("workspace", ["next"]),
        chord(kVK_LeftArrow, [.alternate, .shift]): request("move-node-to-workspace", ["prev", "--follow"]),
        chord(kVK_RightArrow, [.alternate, .shift]): request("move-node-to-workspace", ["next", "--follow"]),
        chord(kVK_Tab, [.command]): request("overview", ["toggle"]),
        chord(kVK_ANSI_Q, [.command]): request("close"),
        chord(kVK_ANSI_F, [.alternate]): request("fullscreen", ["toggle"]),
        chord(kVK_ANSI_Z, [.alternate]): request("zen", ["toggle"]),
        chord(kVK_ANSI_1, [.command]): request("workspace", ["1"]),
        chord(kVK_ANSI_1, [.alternate]): request("workspace", ["1"]),
        chord(kVK_ANSI_2, [.command]): request("workspace", ["2"]),
        chord(kVK_ANSI_2, [.alternate]): request("workspace", ["2"]),
        chord(kVK_ANSI_3, [.command]): request("workspace", ["3"]),
        chord(kVK_ANSI_3, [.alternate]): request("workspace", ["3"]),
        chord(kVK_ANSI_4, [.command]): request("workspace", ["4"]),
        chord(kVK_ANSI_4, [.alternate]): request("workspace", ["4"]),
        chord(kVK_ANSI_5, [.command]): request("workspace", ["5"]),
        chord(kVK_ANSI_5, [.alternate]): request("workspace", ["5"]),
        chord(kVK_ANSI_6, [.command]): request("workspace", ["6"]),
        chord(kVK_ANSI_6, [.alternate]): request("workspace", ["6"]),
        chord(kVK_ANSI_7, [.command]): request("workspace", ["7"]),
        chord(kVK_ANSI_7, [.alternate]): request("workspace", ["7"]),
        chord(kVK_ANSI_8, [.command]): request("workspace", ["8"]),
        chord(kVK_ANSI_8, [.alternate]): request("workspace", ["8"]),
        chord(kVK_ANSI_9, [.command]): request("workspace", ["9"]),
        chord(kVK_ANSI_9, [.alternate]): request("workspace", ["9"]),
        chord(kVK_ANSI_0, [.command]): request("workspace", ["10"]),
        chord(kVK_ANSI_0, [.alternate]): request("workspace", ["10"]),
        chord(kVK_ANSI_1, [.command, .control]): request("move-node-to-workspace", ["1"]),
        chord(kVK_ANSI_1, [.alternate, .control]): request("move-node-to-workspace", ["1"]),
        chord(kVK_ANSI_2, [.command, .control]): request("move-node-to-workspace", ["2"]),
        chord(kVK_ANSI_2, [.alternate, .control]): request("move-node-to-workspace", ["2"]),
        chord(kVK_ANSI_3, [.command, .control]): request("move-node-to-workspace", ["3"]),
        chord(kVK_ANSI_3, [.alternate, .control]): request("move-node-to-workspace", ["3"]),
        chord(kVK_ANSI_4, [.command, .control]): request("move-node-to-workspace", ["4"]),
        chord(kVK_ANSI_4, [.alternate, .control]): request("move-node-to-workspace", ["4"]),
        chord(kVK_ANSI_5, [.command, .control]): request("move-node-to-workspace", ["5"]),
        chord(kVK_ANSI_5, [.alternate, .control]): request("move-node-to-workspace", ["5"]),
        chord(kVK_ANSI_6, [.command, .control]): request("move-node-to-workspace", ["6"]),
        chord(kVK_ANSI_6, [.alternate, .control]): request("move-node-to-workspace", ["6"]),
        chord(kVK_ANSI_7, [.command, .control]): request("move-node-to-workspace", ["7"]),
        chord(kVK_ANSI_7, [.alternate, .control]): request("move-node-to-workspace", ["7"]),
        chord(kVK_ANSI_8, [.command, .control]): request("move-node-to-workspace", ["8"]),
        chord(kVK_ANSI_8, [.alternate, .control]): request("move-node-to-workspace", ["8"]),
        chord(kVK_ANSI_9, [.command, .control]): request("move-node-to-workspace", ["9"]),
        chord(kVK_ANSI_9, [.alternate, .control]): request("move-node-to-workspace", ["9"]),
        chord(kVK_ANSI_0, [.command, .control]): request("move-node-to-workspace", ["10"]),
        chord(kVK_ANSI_0, [.alternate, .control]): request("move-node-to-workspace", ["10"]),
        chord(kVK_ANSI_2, [.command, .alternate]): request("columns", ["2"]),
        chord(kVK_ANSI_3, [.command, .alternate]): request("columns", ["3"]),
        chord(kVK_ANSI_4, [.command, .alternate]): request("columns", ["4"]),
    ]

    private static let modifiers: [(name: String, set: ChordModifiers)] = [
        ("cmd", .command), ("ctrl", .control), ("opt", .alternate), ("shift", .shift),
    ]

    private static func chord(_ keyCode: Int, _ modifiers: ChordModifiers) -> Chord {
        Chord(modifiers: modifiers, keyCode: UInt16(keyCode))
    }

    private static func request(_ command: String, _ args: [String] = []) -> Ipc.Request {
        Ipc.Request(command: command, args: args)
    }

    static func text(_ chord: Chord) -> String {
        (modifiers.filter { chord.modifiers.contains($0.set) }.map(\.name) + [KeyNames.name(of: chord.keyCode)])
            .joined(separator: "+")
    }

    static func parseChord(_ text: String) -> Chord? {
        let parts = text.split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let keyCode = KeyNames.keyCode(parts[parts.count - 1]) else { return nil }
        var modifiers: ChordModifiers = []
        for part in parts.dropLast() {
            guard let modifier = Self.modifiers.first(where: { $0.name == part })?.set, !modifiers.contains(modifier) else {
                return nil
            }
            modifiers.insert(modifier)
        }
        return Chord(modifiers: modifiers, keyCode: keyCode)
    }

    static func resolve(_ binds: [ConfigLoad.BindLine], pluginCommands: Set<String>) -> Resolved {
        var resolved = Resolved()
        var firstLines: [Chord: Int] = [:]
        for bind in binds {
            let chordText = Config.unquoted(bind.chord) ?? bind.chord
            let command = Config.unquoted(bind.command) ?? bind.command
            func drop(_ message: String) {
                resolved.issues.append(ConfigIssue(line: bind.line, section: "binds", message: message))
            }
            guard let chord = parseChord(chordText) else {
                drop("`\(chordText)` cannot be parsed as a chord (cmd, ctrl, opt and shift joined by + to one key name); "
                    + "the line is skipped")
                continue
            }
            let request: Ipc.Request?
            if command == "none" {
                request = nil
            } else {
                guard let parsed = Ipc.parseArguments(
                    command.split(separator: " ").map(String.init), pluginCommands: pluginCommands
                ) else {
                    drop("`\(command)` is an unknown command; the line is skipped")
                    continue
                }
                request = parsed
            }
            if let first = firstLines[chord] {
                drop("`\(chordText)` is bound twice (first at line \(first)); the last line wins")
            } else {
                firstLines[chord] = bind.line
            }
            resolved.table[chord] = request
        }
        return resolved
    }
}

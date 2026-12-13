import Carbon.HIToolbox
import Foundation

/// The text form of a chord: the names `[binds]` writes for keys, and the
/// modifiers in the order a chord prints them.
public enum KeyNames {
    public static let eisuKeyCode = UInt16(kVK_JIS_Eisu)

    package static let modifierNames: [(name: String, set: ChordModifiers)] = [
        ("cmd", .command), ("ctrl", .control), ("opt", .alternate), ("shift", .shift),
    ]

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
    package static let all = codes.keys.sorted()
    private static let names: [UInt16: String] = Dictionary(
        codes.map { (UInt16($0.value), $0.key) }, uniquingKeysWith: { first, _ in first }
    )

    package static func keyCode(_ name: String) -> UInt16? {
        if let code = codes[name] { return UInt16(code) }
        guard name.hasPrefix("code:") else { return nil }
        let digits = name.dropFirst("code:".count)
        guard digits.allSatisfy({ $0.isASCII && $0.isNumber }), let code = UInt16(digits) else { return nil }
        return code
    }

    package static func name(of keyCode: UInt16) -> String {
        names[keyCode] ?? "code:\(keyCode)"
    }
}

public extension Chord {
    /// The chord as `[binds]` writes it: its modifiers in the order cmd, ctrl,
    /// opt, shift, then the name of its key.
    var text: String {
        (KeyNames.modifierNames.filter { modifiers.contains($0.set) }.map(\.name) + [KeyNames.name(of: keyCode)])
            .joined(separator: "+")
    }
}

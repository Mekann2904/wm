import CoreGraphics

public struct ChordModifiers: OptionSet, Hashable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let shift = ChordModifiers(rawValue: 1)
    public static let alternate = ChordModifiers(rawValue: 2)
    public static let control = ChordModifiers(rawValue: 4)
    public static let command = ChordModifiers(rawValue: 8)

    public init(flags: CGEventFlags) {
        self = []
        if flags.contains(.maskCommand) { insert(.command) }
        if flags.contains(.maskAlternate) { insert(.alternate) }
        if flags.contains(.maskControl) { insert(.control) }
        if flags.contains(.maskShift) { insert(.shift) }
    }
}

public struct Chord: Hashable {
    public let modifiers: ChordModifiers
    public let keyCode: UInt16

    public init(modifiers: ChordModifiers, keyCode: UInt16) {
        self.modifiers = modifiers
        self.keyCode = keyCode
    }
}

public struct PluginTapSpec {
    public let count: Int
    public let request: Ipc.Request
    public let isEnabled: () -> Bool

    public init(count: Int, request: Ipc.Request, isEnabled: @escaping () -> Bool) {
        self.count = count
        self.request = request
        self.isEnabled = isEnabled
    }
}

public struct PluginChordSpec {
    public let keyCode: UInt16
    public let modifiers: ChordModifiers
    public let request: Ipc.Request
    public let isEnabled: () -> Bool

    public init(
        keyCode: UInt16,
        modifiers: ChordModifiers,
        request: Ipc.Request,
        isEnabled: @escaping () -> Bool
    ) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.request = request
        self.isEnabled = isEnabled
    }
}

import Carbon.HIToolbox
import WmCore

/// A tap without a chord still switches the input method.
enum ProfileHold {
    static let window: Double = 0.3
    static let singlePress: [UInt16: Ipc.Request] = [
        UInt16(kVK_ANSI_Q): Ipc.Request(command: "close"),
        UInt16(kVK_ANSI_W): Ipc.Request(command: "input-profile:cmd-w"),
        UInt16(kVK_ANSI_E): Ipc.Request(command: "input-profile:finder"),
        UInt16(kVK_ANSI_R): Ipc.Request(command: "reload-config"),
    ]
    static let panKeys: [UInt16: String] = [0: "-1", 3: "+1"]
    static let workspaceKeys: [UInt16: String] = [1: "prev", 2: "next"]
    static let columnKeys: [UInt16: String] = [19: "2", 20: "3", 21: "4"]
    static let overviewKey: UInt16 = 48
    static let gameKey: UInt16 = 5

    static func request(_ keyCode: UInt16) -> Ipc.Request? {
        if let action = singlePress[keyCode] { return action }
        if let pan = panKeys[keyCode] {
            return Ipc.Request(command: "pan", args: [pan])
        }
        if let workspace = workspaceKeys[keyCode] {
            return Ipc.Request(command: "workspace", args: [workspace])
        }
        if let columns = columnKeys[keyCode] {
            return Ipc.Request(command: "columns", args: [columns])
        }
        if keyCode == gameKey {
            return Ipc.Request(command: "focus", args: ["game"])
        }
        if keyCode == overviewKey {
            return Ipc.Request(command: "overview", args: ["toggle"])
        }
        return nil
    }

    static func makeSpec() -> PluginHoldSpec {
        PluginHoldSpec(
            keyCode: KeyNames.eisuKeyCode, window: window, singlePressKeys: Set(singlePress.keys), request: request
        )
    }
}

import OverflowKit

/// The JIS Eisu modal layer: hold 英数 with no modifier and the home row moves
/// windows, pans and switches workspaces. A hold that uses no key re-posts the
/// tap so the input-method switch still fires.
enum ProfileHold {
    static let window: Double = 0.3
    static let moveKeys: [UInt16: String] = [12: "left", 13: "up", 14: "down", 15: "right"]
    static let panKeys: [UInt16: String] = [0: "-1", 3: "+1"]
    static let workspaceKeys: [UInt16: String] = [1: "prev", 2: "next"]

    static func request(_ keyCode: UInt16) -> Ipc.Request? {
        if let direction = moveKeys[keyCode] {
            return Ipc.Request(command: "move", args: [direction])
        }
        if let pan = panKeys[keyCode] {
            return Ipc.Request(command: "pan", args: [pan])
        }
        if let workspace = workspaceKeys[keyCode] {
            return Ipc.Request(command: "workspace", args: [workspace])
        }
        return nil
    }

    static func makeSpec() -> PluginHoldSpec {
        PluginHoldSpec(keyCode: KeyNames.eisuKeyCode, window: window, request: request)
    }
}

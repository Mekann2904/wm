import OverflowKit

extension SelfTest {
    mutating func requestInitializesOutsideTheKit() {
        let bare = Ipc.Request(command: "fullscreen")
        let withArgs = Ipc.Request(command: "fullscreen", args: ["off"])
        check(bare.command == "fullscreen" && bare.args.isEmpty, "a plugin constructs a request without args")
        check(withArgs.command == "fullscreen" && withArgs.args == ["off"], "a plugin constructs a request with args")
    }
}

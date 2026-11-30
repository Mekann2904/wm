import OverflowKit

/// Option is the mouse chord modifier: Option+wheel pans a monitor, Option+click
/// switches workspace and Option+Shift+click carries the focused window along.
enum ProfilePointer {
    static let modifiers: ChordModifiers = [.alternate]

    static func wheel(_ steps: Int) -> Ipc.Request? {
        guard steps != 0 else { return nil }
        return Ipc.Request(command: "pan", args: [steps > 0 ? "+\(steps)" : "-\(abs(steps))"])
    }

    static func click(_ right: Bool, _ shift: Bool) -> Ipc.Request? {
        if shift {
            return Ipc.Request(
                command: "move-node-to-workspace",
                args: [right ? "next" : "prev", "--follow"]
            )
        }
        return Ipc.Request(command: "workspace", args: [right ? "next" : "prev"])
    }

    static func makeSpec() -> PluginPointerSpec {
        PluginPointerSpec(
            modifiers: modifiers,
            wheelAllowsShift: false,
            clickAllowsShift: true,
            wheel: wheel,
            click: click
        )
    }
}

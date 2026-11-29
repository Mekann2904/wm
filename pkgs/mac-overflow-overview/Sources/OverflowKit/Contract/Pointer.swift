import CoreGraphics
import Foundation

/// The pointer actions a plugin owns. An event is consumed only when exactly
/// `modifiers` are active, plus Shift where the wheel or the click allows it.
/// `wheel` takes the accumulated step count of one batch, positive forward; a
/// nil answer consumes the event and sends nothing.
public struct PluginPointerSpec {
    public let modifiers: ChordModifiers
    public let wheelAllowsShift: Bool
    public let clickAllowsShift: Bool
    public let wheel: (Int) -> Ipc.Request?
    public let click: (_ right: Bool, _ shift: Bool) -> Ipc.Request?

    public init(
        modifiers: ChordModifiers,
        wheelAllowsShift: Bool,
        clickAllowsShift: Bool,
        wheel: @escaping (Int) -> Ipc.Request?,
        click: @escaping (_ right: Bool, _ shift: Bool) -> Ipc.Request?
    ) {
        self.modifiers = modifiers
        self.wheelAllowsShift = wheelAllowsShift
        self.clickAllowsShift = clickAllowsShift
        self.wheel = wheel
        self.click = click
    }
}

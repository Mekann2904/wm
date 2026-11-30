import Foundation

/// One tiled window a `LayoutOverride` takes out of the column layout of its
/// workspace: maximized to the tiling area, centered in zen, or however the
/// provider frames it. The engine keeps the invariants of a pin whatever it
/// means to its owner: it is never parked, focus in its workspace lands on
/// it, a drag or a resize of it changes nothing, and the window leaving its
/// workspace releases the pin.
public struct LayoutPin: Equatable {
    public let window: WindowId
    /// Whether every other tiled window of the workspace parks while the pin stands.
    public let solitary: Bool
    /// Whether a pan releases the pin instead of scrolling the columns.
    public let releasedByPan: Bool

    public init(window: WindowId, solitary: Bool, releasedByPan: Bool) {
        self.window = window
        self.solitary = solitary
        self.releasedByPan = releasedByPan
    }
}

/// What `fullscreen` asks of a pin's owner.
public enum FillAction {
    case on, off, toggle
}

/// The port a plugin registers to pin windows out of the column layout.
/// Providers answer in order of descending `precedence`; the first pin in a
/// workspace is the effective one and the engine asks the providers below it
/// to release theirs there. The engine calls every method on the main thread.
public protocol LayoutOverride: AnyObject {
    var precedence: Int { get }

    /// The pin in `workspace` on `monitor`; nil when the columns rule alone.
    /// The engine releases a pin whose window is not a live tiled member of
    /// the workspace before it reports it.
    func pin(in workspace: Workspace, monitor: MonitorInfo) -> LayoutPin?

    /// The frame the pin takes; `area` is the tiling area as the engine resolved it.
    func frame(for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo, area: Box) -> Box

    /// `fullscreen` reached `pin`: the owner toggles what filling means to it.
    /// A maximize releases itself on `.off`; a centered pin widens to the area.
    func setFill(_ action: FillAction, for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo)

    /// The pin is released: a pan, a displacement by a provider above, or the
    /// engine ending it.
    func release(_ pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo)

    /// The pinned `window` left the workspace at `from` for the one at `to` on
    /// `monitor` (the default releases it; a maximize carries it along).
    func carry(_ pin: LayoutPin, from: Workspace, to: Workspace, monitor: MonitorInfo)

    /// A click selected `window` in the workspace it pins; true when the
    /// provider handled it (a centered pin swaps its target), false when the
    /// engine should treat the selection as any other.
    func selected(_ window: WindowId, pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) -> Bool
    /// The user selected `window` into a workspace the provider does not pin while
    /// browsing one it does (an overview click); true when the provider pins
    /// `window` there now, so the selection continues into the new pin.
    func followsSelection(_ window: WindowId, into workspace: Workspace, monitor: MonitorInfo) -> Bool
}

public extension LayoutOverride {
    func carry(_ pin: LayoutPin, from: Workspace, to: Workspace, monitor: MonitorInfo) {
        release(pin, in: from, monitor: monitor)
    }

    func selected(_ window: WindowId, pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) -> Bool {
        false
    }

    func followsSelection(_ window: WindowId, into workspace: Workspace, monitor: MonitorInfo) -> Bool {
        false
    }
}

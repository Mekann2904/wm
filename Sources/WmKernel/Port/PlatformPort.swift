import CoreGraphics
import Foundation
import WmCore

/// One surface the window server lists on screen, front to back: a window, a menu or the Dock.
package struct ScreenSurface {
    package let id: WindowId
    package let pid: Int
    package let layer: Int
    package let frame: Box

    package init(id: WindowId, pid: Int, layer: Int, frame: Box) {
        self.id = id
        self.pid = pid
        self.layer = layer
        self.frame = frame
    }
}

/// What the kernel reads of the machine, as values. A method answers from what the window server, the
/// accessibility tree and the session publish, and the protocol names no element. `DarwinPlatform`
/// answers from the machine and the kit's `ScriptedPlatform` from tables; the kernel decides what an
/// answer means.
package protocol PlatformPort: AnyObject {
    // The session.
    /// True when nothing of the user's session can be asked: the screen is locked or the user is away.
    var sessionIsBlind: Bool { get }
    /// The window-server session the Spaces belong to, or nil when it cannot be read.
    var nativeSpaceSession: String? { get }
    /// Whether the process may use accessibility; `prompt` lets the system ask the user.
    func accessibilityTrusted(prompt: Bool) -> Bool

    // The machine.
    func monitors() -> [MonitorInfo]
    /// The Spaces of `monitors`, or nil when the window server does not answer.
    func spaceSnapshot(for monitors: [MonitorInfo]) -> SpaceSight.Snapshot?
    var activeSpaceID: Int? { get }
    var frontmostPID: pid_t? { get }
    /// The pointer, origin at the top-left corner of the main display.
    var pointerLocation: Point? { get }
    var mouseButtonDown: Bool { get }
    /// True for the process through which the system picks a window itself (the Dock).
    func isSystemPicker(pid: pid_t) -> Bool

    // The window server, as values.
    /// Every window the server lists, for the kernel's scan; nil when it does not answer.
    func windowList() -> [CGWindowSnapshot]?
    /// The windows on screen, the desktop elements left out.
    func onScreenWindowList() -> [CGWindowSnapshot]?
    /// The on-screen surfaces front to back, for focus by pointer position.
    func onScreenSurfacesFrontToBack() -> [ScreenSurface]
    /// What the server says of one window; nil when it lists none.
    func windowServerInfo(_ id: WindowId) -> CGWindowSnapshot?
    /// The frames the server lists for `ids`.
    func windowServerFrames(_ ids: Set<WindowId>) -> [WindowId: Box]
    func windowCornerRadius(_ id: WindowId) -> Double?
}

/// What a caller hands the kernel: the ports it asks.
package struct KernelPorts {
    package let platform: any PlatformPort

    package init(platform: any PlatformPort) {
        self.platform = platform
    }
}

import CoreGraphics
import Foundation
import WmCore
import WmKernel

/// The machine as a suite writes it: every answer `PlatformPort` asks for is a table here, and a
/// kit engine starts from the tables' defaults, which answer nothing of the session. A suite sets
/// what a test is about; the rest stays silent.
package final class ScriptedPlatform {
    package var blind = false
    package var session: String? = "self-test"
    package var trust = true
    package var monitorList: [MonitorInfo] = []
    package var spaces: ([MonitorInfo]) -> SpaceSight.Snapshot? = { _ in nil }
    package var activeSpace: Int?
    package var frontmost: () -> pid_t? = { nil }
    package var pointer: (() -> Point?)?
    package var mouseDown: () -> Bool = { false }
    package var systemPicker: (pid_t) -> Bool = { _ in false }
    package var windows: () -> [CGWindowSnapshot]? = { nil }
    package var onScreen: () -> [CGWindowSnapshot]? = { nil }
    package var surfaces: () -> [ScreenSurface] = { [] }
    package var info: (WindowId) -> CGWindowSnapshot? = { _ in nil }
    package var frames: (Set<WindowId>) -> [WindowId: Box] = { _ in [:] }
    package var radius: (WindowId) -> Double? = { _ in nil }

    package init() {}

    /// Lists through `list` the windows `engine` holds at the read, as a fixture world does.
    package func listKnownWindows(
        of engine: Engine, through list: @escaping (Set<WindowId>) -> [CGWindowSnapshot]?
    ) {
        windows = { [weak engine] in list(Set(engine?.catalog.records.keys ?? [:].keys)) }
    }
}

extension ScriptedPlatform: PlatformPort {
    package var sessionIsBlind: Bool { blind }
    package var nativeSpaceSession: String? { session }
    package func accessibilityTrusted(prompt: Bool) -> Bool { trust }
    package func monitors() -> [MonitorInfo] { monitorList }
    package func spaceSnapshot(for monitors: [MonitorInfo]) -> SpaceSight.Snapshot? { spaces(monitors) }
    package var activeSpaceID: Int? { activeSpace }
    package var frontmostPID: pid_t? { frontmost() }
    package var pointerLocation: Point? { pointer?() }
    package var mouseButtonDown: Bool { mouseDown() }
    package func isSystemPicker(pid: pid_t) -> Bool { systemPicker(pid) }
    package func windowList() -> [CGWindowSnapshot]? { windows() }
    package func onScreenWindowList() -> [CGWindowSnapshot]? { onScreen() }
    package func onScreenSurfacesFrontToBack() -> [ScreenSurface] { surfaces() }
    package func windowServerInfo(_ id: WindowId) -> CGWindowSnapshot? { info(id) }
    package func windowServerFrames(_ ids: Set<WindowId>) -> [WindowId: Box] { frames(ids) }
    package func windowCornerRadius(_ id: WindowId) -> Double? { radius(id) }
}

extension SelfTest {
    /// The tables of a kit-built engine. Every engine the kit builds answers from a `ScriptedPlatform`;
    /// asking for those of the real machine's engine is a trap.
    package static func scriptedPlatform(of engine: Engine) -> ScriptedPlatform {
        guard let platform = engine.platform as? ScriptedPlatform else {
            preconditionFailure("only a kit-built engine answers from tables")
        }
        return platform
    }
}

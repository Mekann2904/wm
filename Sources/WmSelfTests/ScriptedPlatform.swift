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
    /// The session asked of the machine at each question, as the daemon's platform answers it;
    /// nil keeps the table. A bench sets them to measure a tick that costs what the daemon's does.
    package var sessionBlind: (() -> Bool)?
    package var spaceSession: (() -> String?)?
    package var activeSpaceRead: (() -> Int?)?
    package var activeSpace: Int?
    package var frontmost: () -> pid_t? = { nil }
    package var pointer: (() -> Point?)?
    package var mouseDown: () -> Bool = { false }
    package var systemPicker: (pid_t) -> Bool = { _ in false }
    /// The listing the scan reads; nil when the window server does not answer.
    package var windows: () -> [CGWindowSnapshot]? = { nil }
    package var knownWindows: ((Set<WindowId>) -> [CGWindowSnapshot]?)?
    /// A scan's whole answer when a test writes it; nil lets the scan list through `windows`. No
    /// application is asked either way: a fixture world's applications have no elements.
    package var readScan: ((Set<WindowId>, Set<WindowId>) -> CatalogScan)?
    package var onScreen: () -> [CGWindowSnapshot]? = { nil }
    package var surfaces: () -> [ScreenSurface] = { [] }
    package var info: (WindowId) -> CGWindowSnapshot? = { _ in nil }
    package var frames: (Set<WindowId>) -> [WindowId: Box] = { _ in [:] }
    package var radius: (WindowId) -> Double? = { _ in nil }

    // Applications, asked on their lanes. A table is read on `lane`, off the main thread, and its
    // answer reaches the engine on the main queue, as the machine's does; a table may hold a read by
    // blocking. The defaults say the application cannot answer.
    package let lane = DispatchQueue(label: "wm.self-test.lane", qos: .userInteractive)
    package var title: (WindowRecord) -> String? = { _ in nil }
    package var minimized: (WindowRecord) -> Bool = { _ in false }
    package var nativeFullscreen: (WindowRecord) -> Bool? = { _ in nil }
    package var focusedWindow: (WindowRecord) -> WindowId? = { _ in nil }
    package var launchedWindows: (pid_t) -> LaunchScanResult = { _ in
        LaunchScanResult(drafts: [], needsAnotherProbe: false)
    }
    package var reportedFrame: (WindowRecord) -> Box? = { _ in nil }
    /// Read where the caller stands. No fixture application is running and none names a focused window
    /// until a suite says so. The table is not named `isApplicationRunning`: a call of that name with an
    /// unlabelled argument would find the conformance, which calls the table, and never return.
    package var runningApplication: (pid_t) -> Bool = { _ in false }
    package var focusedWindowID: (pid_t) -> WindowId? = { _ in nil }
    package var applicationWindowIDs: (pid_t) -> Set<WindowId>? = { _ in nil }
    package var terminableApplication: (pid_t) -> Bool = { _ in true }
    package var systemPrompt: (pid_t) -> Bool = { _ in false }
    package var brokerPath: String?
    package var missingPermissionLine: (PermissionBroker.Permission) -> String = {
        PermissionBroker.line(for: $0)
    }

    package init() {}

    /// Lists through `list` the windows the scan is told the engine holds, as a fixture world
    /// does. The scan hands that set in, taken on the caller's thread, so nothing of the engine
    /// is read on the scan queue.
    package func listKnownWindows(through list: @escaping (Set<WindowId>) -> [CGWindowSnapshot]?) {
        knownWindows = list
    }
}

extension ScriptedPlatform: PlatformPort {
    package var sessionIsBlind: Bool { sessionBlind?() ?? blind }
    package var nativeSpaceSession: String? { spaceSession?() ?? session }
    package func accessibilityTrusted(prompt: Bool) -> Bool { trust }
    package func monitors() -> [MonitorInfo] { monitorList }
    package func spaceSnapshot(for monitors: [MonitorInfo]) -> SpaceSight.Snapshot? { spaces(monitors) }
    package var activeSpaceID: Int? { activeSpaceRead?() ?? activeSpace }
    package var frontmostPID: pid_t? { frontmost() }
    package var pointerLocation: Point? { pointer?() }
    package var mouseButtonDown: Bool { mouseDown() }
    package func isSystemPicker(pid: pid_t) -> Bool { systemPicker(pid) }
    package func onScreenWindowList() -> [CGWindowSnapshot]? { onScreen() }
    package func onScreenSurfacesFrontToBack() -> [ScreenSurface] { surfaces() }
    package func scanWindows(known: Set<WindowId>, frames: [WindowId: Box], floating: Set<WindowId>) -> CatalogScan {
        if let readScan { return readScan(known, floating) }
        let observedAt = CFAbsoluteTimeGetCurrent()
        guard let list = knownWindows?(known) ?? windows()
        else { return CatalogScan(knownAtScanStart: known, observedAt: observedAt) }
        return WindowScan.listing(
            list, known: known, frames: frames, remembered: [:], observedAt: observedAt).scan
    }
    package func windowServerInfo(_ id: WindowId, caller: String = #function) -> CGWindowSnapshot? { info(id) }
    package func windowServerFrames(_ ids: Set<WindowId>) -> [WindowId: Box] { frames(ids) }
    package func windowCornerRadius(_ id: WindowId) -> Double? { radius(id) }
    package func title(of record: WindowRecord, then: @escaping (String?) -> Void) {
        onLane({ self.title(record) }, then: then)
    }
    package func isMinimized(_ record: WindowRecord, then: @escaping (Bool) -> Void) {
        onLane({ self.minimized(record) }, then: then)
    }
    package func isNativeFullscreen(of record: WindowRecord, then: @escaping (Bool?) -> Void) {
        onLane({ self.nativeFullscreen(record) }, then: then)
    }
    package func focusedWindow(of record: WindowRecord, then: @escaping (WindowId?) -> Void) {
        onLane({ self.focusedWindow(record) }, then: then)
    }
    package func launchedWindows(ofApplication pid: pid_t, then: @escaping (LaunchScanResult) -> Void) {
        onLane({ self.launchedWindows(pid) }, then: then)
    }
    package func reportedFrame(of record: WindowRecord) -> Box? { reportedFrame(record) }
    package func isApplicationRunning(_ pid: pid_t) -> Bool { runningApplication(pid) }
    package func focusedWindowID(ofApplication pid: pid_t) -> WindowId? { focusedWindowID(pid) }
    package func applicationWindowIDs(ofApplication pid: pid_t) -> Set<WindowId>? { applicationWindowIDs(pid) }
    package func canTerminateOnLastWindowClose(pid: pid_t) -> Bool { terminableApplication(pid) }
    package func isSystemPrompt(pid: pid_t) -> Bool { systemPrompt(pid) }
    package var permissionBrokerPath: String? { brokerPath }
    package func permissionMissingLine(for permission: PermissionBroker.Permission) -> String {
        missingPermissionLine(permission)
    }

    private func onLane<T>(_ read: @escaping () -> T, then: @escaping (T) -> Void) {
        lane.async {
            let answer = read()
            DispatchQueue.main.async { then(answer) }
        }
    }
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

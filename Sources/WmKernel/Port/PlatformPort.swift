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

/// What one walk of the machine found, to be judged against the windows the ledger held when it began.
package struct CatalogScan {
    package var knownAtScanStart: Set<WindowId>
    package var seen: Set<WindowId>
    package var frameUpdates: [WindowId: Box]
    /// The records met for the first time.
    package var discovered: [WindowRecord]
    package var observedAt: CFAbsoluteTime
    package var offScreen: Set<WindowId>
    /// The windows the listing named; nil when the window server did not answer.
    package var listed: Set<WindowId>?
    package var ownerPIDs: [WindowId: pid_t]

    /// A walk at which nothing answered: no window is seen and none is missing.
    package init(knownAtScanStart: Set<WindowId>, observedAt: CFAbsoluteTime) {
        self.init(
            knownAtScanStart: knownAtScanStart, seen: [], frameUpdates: [:], discovered: [],
            observedAt: observedAt, offScreen: [], listed: nil, ownerPIDs: [:])
    }

    package init(
        knownAtScanStart: Set<WindowId>,
        seen: Set<WindowId>,
        frameUpdates: [WindowId: Box],
        discovered: [WindowRecord],
        observedAt: CFAbsoluteTime,
        offScreen: Set<WindowId>,
        listed: Set<WindowId>? = [],
        ownerPIDs: [WindowId: pid_t] = [:]
    ) {
        self.knownAtScanStart = knownAtScanStart
        self.seen = seen
        self.frameUpdates = frameUpdates
        self.discovered = discovered
        self.observedAt = observedAt
        self.offScreen = offScreen
        self.listed = listed
        self.ownerPIDs = ownerPIDs
    }
}

/// What a probe of a launched application found: its windows so far, and whether another probe is due
/// because the application was not ready to list them.
package struct LaunchScanResult {
    package let drafts: [NewWindowDraft]
    package let needsAnotherProbe: Bool

    package init(drafts: [NewWindowDraft], needsAnotherProbe: Bool) {
        self.drafts = drafts
        self.needsAnotherProbe = needsAnotherProbe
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
    /// The app that holds the daemon's grants in place of the daemon, or nil when there is none.
    var permissionBrokerPath: String? { get }
    /// What to tell the user about a missing `permission`: the pane to open, and the app to add
    /// when the grants are held by one.
    func permissionMissingLine(for permission: PermissionBroker.Permission) -> String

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
    /// True for the process behind one of the system's prompts; stacking keeps its windows above
    /// the tiled ones, so a prompt never ends up under the window it is about.
    func isSystemPrompt(pid: pid_t) -> Bool

    // The window server, as values.
    /// Walks the machine for what changed since the ledger held `known` with `frames`, on the caller's
    /// thread: the listing first, then every application whose windows are new. `floating` names the
    /// windows a plugin claims, which a tiled window stays out of.
    func scanWindows(known: Set<WindowId>, frames: [WindowId: Box], floating: Set<WindowId>) -> CatalogScan
    /// The windows on screen, the desktop elements left out.
    func onScreenWindowList() -> [CGWindowSnapshot]?
    /// The on-screen surfaces front to back, for focus by pointer position.
    func onScreenSurfacesFrontToBack() -> [ScreenSurface]
    /// What the server says of one window; nil when it lists none. The caller's name rides along
    /// to the trace, so a slow read is attributed to the site that made it.
    func windowServerInfo(_ id: WindowId, caller: String) -> CGWindowSnapshot?
    /// The frames the server lists for `ids`.
    func windowServerFrames(_ ids: Set<WindowId>) -> [WindowId: Box]
    func windowCornerRadius(_ id: WindowId) -> Double?

    // Applications, asked on their own lanes. Each call hops to the lane, reads, and answers on the
    // main queue; the kernel decides what an answer means and whether the record is still the one it
    // asked about.
    /// The title of the window `record` holds, as its application spells it; nil when it cannot be read.
    func title(of record: WindowRecord, then: @escaping (String?) -> Void)
    /// Whether the window `record` holds is minimized.
    func isMinimized(_ record: WindowRecord, then: @escaping (Bool) -> Void)
    /// Whether the window `record` holds is in its application's own fullscreen; nil when the
    /// application cannot say.
    func isNativeFullscreen(of record: WindowRecord, then: @escaping (Bool?) -> Void)
    /// The window the application of `record` has focused; nil when it names none.
    func focusedWindow(of record: WindowRecord, then: @escaping (WindowId?) -> Void)
    /// The windows the application `pid` lists, for a probe after its launch.
    func launchedWindows(ofApplication pid: pid_t, then: @escaping (LaunchScanResult) -> Void)
    /// The frame the window `record` holds reports to its application, read where the caller stands.
    func reportedFrame(of record: WindowRecord) -> Box?
    /// True while the application `pid` is running.
    func isApplicationRunning(_ pid: pid_t) -> Bool
    /// The window the application `pid` names focused, read where the caller stands; nil when it names none.
    func focusedWindowID(ofApplication pid: pid_t) -> WindowId?
    /// The real window IDs the application `pid` currently lists on its accessibility tree, read where
    /// the caller stands; nil when the application could not be queried.
    func applicationWindowIDs(ofApplication pid: pid_t) -> Set<WindowId>?
    /// Whether the application `pid` may be terminated when closing its last window (regular desktop
    /// applications outside keep-alive processes such as Finder).
    func canTerminateOnLastWindowClose(pid: pid_t) -> Bool
}


extension PlatformPort {
    func windowServerInfo(_ id: WindowId) -> CGWindowSnapshot? { windowServerInfo(id, caller: "windowServerInfo") }
}

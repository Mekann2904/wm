import AppKit
import CoreGraphics
import Foundation

/// The kernel's outlet to the overview, whichever feature shows it. The kernel asks; an ask
/// nested in an ask (an outlet that calls the kernel back from inside one) is dropped.
public protocol OverviewPresenting: AnyObject {
    var isOpen: Bool { get }
    var openedAt: CFAbsoluteTime? { get }
    var lastReveal: OverviewReveal? { get }
    func close(immediate: Bool)
    /// The windows, the workspaces or the capture slots changed while open.
    func refresh()
    func contextWillChange(on monitor: MonitorId)
    func workspaceChanged(monitorID: MonitorId)
    /// A frame of `id`'s capture arrived; a frame the image gate refused was requested.
    func captureFrameArrived(id: WindowId)
    func captureImageRefused()
}

public extension OverviewPresenting {
    var openedAt: CFAbsoluteTime? { nil }
    var lastReveal: OverviewReveal? { nil }
    func captureFrameArrived(id: WindowId) {}
    func captureImageRefused() {}
}

/// How one reveal of the overview went.
public struct OverviewReveal: Codable {
    public var monitor: MonitorId
    public var afterMs: Double
    public var timedOut: Bool
    public var activeReady: Int
    public var activeTotal: Int
    public var ready: Int
    public var wanted: Int

    public init(
        monitor: MonitorId, afterMs: Double, timedOut: Bool,
        activeReady: Int, activeTotal: Int, ready: Int, wanted: Int
    ) {
        self.monitor = monitor
        self.afterMs = afterMs
        self.timedOut = timedOut
        self.activeReady = activeReady
        self.activeTotal = activeTotal
        self.ready = ready
        self.wanted = wanted
    }
}

/// One workspace as the overview shows it: the kernel's snapshot of its card.
public struct OverviewWorkspace {
    public let workspaceIndex: Int
    public let address: WorkspaceAddress
    public let workspaceID: Int
    public let active: Bool
    /// The window a layout override pins out of the columns, at its pinned frame in `tiledBoxes`.
    public let pinned: WindowId?
    public let tiledBoxes: [WindowId: Box]
    public let floatingBoxes: [WindowId: Box]
    public let contentWidth: Double

    public init(
        workspaceIndex: Int,
        address: WorkspaceAddress? = nil,
        workspaceID: Int,
        active: Bool,
        pinned: WindowId?,
        tiledBoxes: [WindowId: Box],
        floatingBoxes: [WindowId: Box],
        contentWidth: Double
    ) {
        self.workspaceIndex = workspaceIndex
        self.address = address
            ?? WorkspaceAddress(monitor: 0, workspaceID: workspaceID)
        self.workspaceID = workspaceID
        self.active = active
        self.pinned = pinned
        self.tiledBoxes = tiledBoxes
        self.floatingBoxes = floatingBoxes
        self.contentWidth = contentWidth
    }
}

/// One workspace of the store as the overview reads it: its id, its layout and its floats.
public struct OverviewWorkspaceState {
    public let id: Int
    public let state: WorkspaceState
    public let floating: [WindowId: Box]

    public init(id: Int, state: WorkspaceState, floating: [WindowId: Box]) {
        self.id = id
        self.state = state
        self.floating = floating
    }
}

/// The kernel's handle on a live claim of the overview: the claim ends when its plugin resigns.
package protocol OverviewClaim: AnyObject {
    func end()
}

/// What only an overview reads of the kernel and asks of it. Everything another plugin
/// reads too it reads through its host: the monitors, the records, the pointer, the
/// assignment, the effective pin, the desktop picture, and the config.
public protocol OverviewSource: AnyObject {
    // Topology
    func activeWorkspace(on monitor: MonitorId) -> OverviewWorkspaceState?
    func workspaceState(monitor: MonitorId, index: Int) -> WorkspaceState?
    func tilingArea(for monitor: MonitorInfo) -> Box
    func overviewWorkspaces(monitorID: MonitorId) -> (monitor: MonitorInfo, workspaces: [OverviewWorkspace])?

    // Focus
    func inputMonitorID() -> MonitorId

    // Windows
    func isPinned(_ id: WindowId) -> Bool
    func modelPolicy(on monitor: MonitorId?) -> LayoutPolicy
    func cornerRadius(for id: WindowId?) -> Double

    // Placement
    func floatingDropContentBox(
        of id: WindowId, monitor: MonitorInfo, contentPoint: Point, contentWidth: Double
    ) -> Box?
    func planOverviewDrop(id: WindowId, into address: WorkspaceAddress, contentPoint: Point) -> WorkspaceState?
    func layoutGeometry(_ state: WorkspaceState, monitor: MonitorInfo) -> Geometry
    func pinnedFrame(monitor: MonitorId, workspaceIndex: Int) -> (pin: LayoutPin, frame: Box)?

    // Pictures
    /// The windows the kernel wants a capture of while the overview is open.
    var captureWanted: Set<WindowId> { get }
    /// The windows whose picture the image gate refused.
    var captureRefused: Set<WindowId> { get }
    /// The windows whose capture has delivered a frame.
    func captureReady() -> Set<WindowId>
    /// The windows whose picture this open took. A seed is a snapshot of an earlier time: the
    /// cards of the shown workspace would draw the windows as they were.
    func captureFresh() -> Set<WindowId>
    func capture(of id: WindowId) -> (any OverviewCapture)?

    // Asks
    /// Opens or closes the kernel's overview state for the monitor; the kernel starts and
    /// stops the captures.
    func setOverview(open: Bool, monitorID: MonitorId?)
    func commitOverviewSelection(_ id: WindowId)
    // Transitions
    /// Whether the kernel holds a live workspace switch on the monitor, one whose cover is
    /// taken or showing.
    func switchInFlight(on monitor: MonitorId) -> Bool
    /// Whether the cover of the switch on the monitor is on screen. An overlay that asked for
    /// the switch leaves once it is: before, it would show the workspace being left.
    func coverPresented(on monitor: MonitorId) -> Bool
    /// Switches the monitor to the workspace of that id, as a click on its card does.
    func switchToWorkspace(id: Int, monitorID: MonitorId?)
    @discardableResult func overviewDrop(id: WindowId, into address: WorkspaceAddress, contentPoint: Point) -> Bool
}

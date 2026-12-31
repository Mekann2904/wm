import Foundation
import WmCore

/// The source a claim of the overview answers: the kernel's reads at any time, and its
/// asks while the claim lives. `PluginHostHandle.resign()` ends it.
final class ClaimedOverviewSource: OverviewSource, OverviewClaim {
    private unowned let engine: Engine
    private var live = true

    init(engine: Engine) {
        self.engine = engine
    }

    func end() {
        live = false
    }

    private func ask(_ body: (Engine) -> Void) {
        guard live else {
            Trace.log("overview ask dropped: the plugin's claim has ended")
            return
        }
        body(engine)
    }

    private func asked<T>(_ fallback: T, _ body: (Engine) -> T) -> T {
        guard live else {
            Trace.log("overview ask dropped: the plugin's claim has ended")
            return fallback
        }
        return body(engine)
    }

    func activeWorkspace(on monitor: MonitorId) -> OverviewWorkspaceState? {
        engine.activeWorkspace(on: monitor)
    }

    func workspaceState(monitor: MonitorId, index: Int) -> WorkspaceState? {
        engine.workspaceState(monitor: monitor, index: index)
    }

    func tilingArea(for monitor: MonitorInfo) -> Box {
        engine.tilingArea(for: monitor)
    }

    func overviewWorkspaces(monitorID: MonitorId) -> (monitor: MonitorInfo, workspaces: [OverviewWorkspace])? {
        engine.overviewWorkspaces(monitorID: monitorID)
    }

    func inputMonitorID() -> MonitorId {
        engine.inputMonitorID()
    }

    func isPinned(_ id: WindowId) -> Bool {
        engine.isPinned(id)
    }

    func modelPolicy(on monitor: MonitorId?) -> LayoutPolicy {
        engine.modelPolicy(on: monitor)
    }

    func cornerRadius(for id: WindowId?) -> Double {
        engine.cornerRadius(for: id)
    }

    func floatingDropContentBox(
        of id: WindowId, monitor: MonitorInfo, contentPoint: Point, contentWidth: Double
    ) -> Box? {
        engine.floatingDropContentBox(of: id, monitor: monitor, contentPoint: contentPoint, contentWidth: contentWidth)
    }

    func planOverviewDrop(id: WindowId, into address: WorkspaceAddress, contentPoint: Point) -> WorkspaceState? {
        engine.planOverviewDrop(id: id, into: address, contentPoint: contentPoint)
    }

    func layoutGeometry(_ state: WorkspaceState, monitor: MonitorInfo) -> Geometry {
        engine.layoutGeometry(state, monitor: monitor)
    }

    func pinnedFrame(monitor: MonitorId, workspaceIndex: Int) -> (pin: LayoutPin, frame: Box)? {
        engine.pinnedFrame(monitor: monitor, workspaceIndex: workspaceIndex)
    }

    var captureWanted: Set<WindowId> {
        engine.captureWanted
    }

    var captureRefused: Set<WindowId> {
        engine.captureRefused
    }

    func captureReady() -> Set<WindowId> {
        engine.captureReady()
    }

    func captureFresh() -> Set<WindowId> {
        engine.captureFresh()
    }

    func capture(of id: WindowId) -> (any OverviewCapture)? {
        engine.capture(of: id)
    }

    func setOverview(open: Bool, monitorID: MonitorId?) {
        ask { $0.setOverview(open: open, monitorID: monitorID) }
    }

    func commitOverviewSelection(_ id: WindowId) {
        ask { $0.commitOverviewSelection(id) }
    }

    func switchToWorkspace(id: Int, monitorID: MonitorId?) {
        ask { $0.switchToWorkspace(id: id, monitorID: monitorID) }
    }

    func switchInFlight(on monitor: MonitorId) -> Bool {
        asked(false) { $0.switchInFlight(on: monitor) }
    }

    func coverPresented(on monitor: MonitorId) -> Bool {
        asked(false) { $0.coverPresented(on: monitor) }
    }

    @discardableResult func overviewDrop(
        id: WindowId, into address: WorkspaceAddress, contentPoint: Point
    ) -> Bool {
        asked(false) { $0.overviewDrop(id: id, into: address, contentPoint: contentPoint) }
    }
}

extension Engine {
    /// Claims the overview for `outlet` and answers the source its panels read through: the
    /// kernel while the claim lives, refused once it ends. Nil outside the plugin's
    /// construction and when another feature holds the overview.
    public func claim(overview outlet: any OverviewPresenting) -> (any OverviewSource)? {
        guard duringConstruction("\(type(of: outlet)) cannot claim the overview") else { return nil }
        guard overlay == nil else {
            FileHandle.standardError.write(
                Data("[wm] \(type(of: outlet)) cannot claim the overview; it has an owner\n".utf8)
            )
            return nil
        }
        overlay = outlet
        let source = ClaimedOverviewSource(engine: self)
        overviewClaim = source
        return source
    }

    /// Ends the claim of `outlet` while it is the owner, and the source it was answered.
    package func release(overview outlet: any OverviewPresenting) {
        guard overlay === outlet else { return }
        overlay = nil
        overviewClaim?.end()
        overviewClaim = nil
        // Nobody is left to close what the outlet opened.
        if overviewOpenMonitorID != nil { setOverview(open: false, monitorID: nil) }
    }

}

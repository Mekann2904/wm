import Foundation
@testable import WmCore

/// A kernel for a plugin suite: one isolated display with a workspace of a tiled and a
/// floating window and a second workspace of a tiled one, and the host handle a plugin gets,
/// so that a replacement
/// overview claims the role and runs against the real engine on the public API alone. The
/// engine itself is not exposed: a suite sees what a plugin sees, and the methods below are
/// the kernel's own asks, made the way the engine makes them.
public final class OverviewKernelFixture {
    public let host: any PluginHost
    public let monitor: MonitorInfo
    public let windows: [WindowId]

    let engine: Engine

    public init() {
        let monitor = SelfTest.isolatedDisplay(929, x: 107_000)
        let engine = SelfTest.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 8
        engine.spaceOfDisplay = [monitor.id: 8]
        engine.applier.onWrite = { _, _, _ in true }
        let windows = (0..<3).map { WindowId(999_601 + UInt64($0)) }
        for id in windows {
            let record = SelfTest.isolatedRecord(id, on: monitor, space: 8, pid: 999_601)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[windows[0]]], focused: windows[0])
        engine.focusedWindowID = windows[0]
        engine.store.ensureWorkspace(id: 2, for: monitor.id)!.state = WorkspaceState(columns: [[windows[2]]])
        engine.relayout(monitor: monitor, animated: false)
        engine.catalog.records[windows[1]]!.tilingMode = .userFloating
        engine.anchorFloatingWindow(engine.catalog.records[windows[1]]!)
        self.engine = engine
        host = PluginHostHandle(engine: engine, owner: "fixture")
        self.monitor = monitor
        self.windows = windows
    }

    /// Claims the overview for `outlet` the way a plugin's `init` does.
    @discardableResult public func claim(_ outlet: any OverviewPresenting) -> (any OverviewSource)? {
        host.claim(overview: outlet)
    }

    /// The id of the display's active workspace.
    public func activeWorkspaceID() -> Int {
        engine.store.activeWorkspace(for: monitor.id)!.id
    }

    /// The kernel asks its outlet that the active workspace of the display changed.
    public func switchWorkspace(to id: Int) {
        engine.switchToWorkspace(target: .id(id), monitorID: monitor.id)
    }

    /// The kernel asks its outlet that the context of the display's windows will change, as a
    /// rebuild of the display does.
    public func rebuildContext() {
        engine.closeContextWork(on: monitor.id, windowIDs: Set(windows))
    }

    /// The kernel asks its outlet to close and to redraw nothing else, as a reload of the
    /// configuration does.
    public func reloadConfiguration() {
        engine.reloadConfig(engine.config)
    }

    /// A window left the display: the kernel asks its outlet to redraw once the workspace it
    /// emptied is pruned.
    public func lose(_ window: WindowId) {
        engine.windowDestroyedNow(window)
    }

    /// The kernel asks its outlet to close at once, as a restore at shutdown does.
    public func restore() {
        engine.shutdownRestore()
    }

    /// A frame of `id`'s capture arrived at the kernel's capture manager.
    public func captureFrameArrives(_ id: WindowId) {
        engine.capture.onFrameArrival?(id)
    }
}

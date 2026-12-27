import Foundation
import WmCore
import WmKernel
import WmRuntime

/// A kernel for a plugin suite: isolated displays, each showing a workspace of tiled windows,
/// and the host handle a plugin gets, so that an overview claims the role and runs against
/// the real engine on the public API alone. The engine itself is not exposed: a suite sees
/// what a plugin sees, and the methods below are the kernel's own changes, made the way the
/// daemon makes them.
public final class OverviewKernelFixture {
    public let host: any PluginHost
    /// The first display.
    public let monitor: MonitorInfo
    public let monitors: [MonitorInfo]
    public private(set) var windows: [WindowId]

    let engine: Engine
    private let handle: PluginHostHandle
    private var input: InputController?

    /// One display with a workspace of a tiled and a floating window and a second workspace
    /// of a tiled one: enough for a replacement overview to read the store and hear the asks.
    public convenience init() {
        let monitor = SelfTest.isolatedDisplay(929, x: 107_000)
        self.init(displays: [(monitor, [[999_601]])], pointer: Point(x: 100, y: 100))
        let extra = [WindowId(999_602), WindowId(999_603)]
        for id in extra {
            let record = SelfTest.isolatedRecord(id, on: monitor, space: 8, pid: 999_601)
            record.offScreen = false
            engine.catalog.register(record)
        }
        engine.store.ensureWorkspace(id: 2, for: monitor.id)!.state = WorkspaceState(columns: [[extra[1]]])
        engine.store.activeWorkspace(for: monitor.id)!.state.focused = 999_601
        engine.focusedWindowID = 999_601
        engine.relayout(monitor: monitor, animated: false)
        engine.catalog.records[extra[0]]!.tilingMode = .userFloating
        engine.anchorFloatingWindow(engine.catalog.records[extra[0]]!)
        windows += extra
    }

    /// A display per entry, each showing one workspace with the given columns of tiled
    /// windows, and the pointer at `pointer`.
    public init(displays: [(info: MonitorInfo, columns: [[WindowId]])], pointer: Point) {
        let engine = SelfTest.isolatedEngine(config: Config(), monitors: displays.map(\.info))
        engine.stateWriter = StateWriter { _ in true }
        engine.activeSpaceID = 8
        engine.spaceOfDisplay = Dictionary(uniqueKeysWithValues: displays.map { ($0.info.id, 8) })
        for entry in displays {
            let workspace = engine.store.activeWorkspace(for: entry.info.id)!
            workspace.state = WorkspaceState(columns: entry.columns, nextGroupId: 1)
            for id in entry.columns.flatMap({ $0 }) {
                let record = SelfTest.isolatedRecord(id, on: entry.info, space: 8, pid: 999_650)
                record.offScreen = false
                engine.catalog.register(record)
            }
        }
        SelfTest.scriptedPlatform(of: engine).pointer = { pointer }
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        self.engine = engine
        let handle = PluginHostHandle(engine: engine, owner: "fixture")
        self.handle = handle
        host = handle
        monitor = displays[0].info
        monitors = displays.map(\.info)
        windows = displays.flatMap { $0.columns.flatMap { $0 } }
    }

    /// Claims the overview for `outlet` the way a plugin's `init` does.
    @discardableResult public func claim(_ outlet: any OverviewPresenting) -> (any OverviewSource)? {
        construct { host.claim(overview: outlet) }
    }

    /// Runs `body` as the plugin's construction: the window in which it claims and registers.
    public func construct<T>(_ body: () -> T) -> T {
        engine.serving("fixture", body)
    }

    /// The kernel's configuration as it is now.
    public var configuration: Config { engine.config }

    /// A display left the session, as a detach: the kernel rebuilds its display contexts.
    public func detach(_ display: MonitorInfo) {
        _ = engine.updateDisplayContexts(to: monitors.filter { $0.id != display.id })
    }

    /// A tiled window closed: it leaves its display's columns, which then focus `focus`, and
    /// the kernel forgets it.
    public func closeTiled(_ window: WindowId, focusing focus: WindowId?) {
        for display in monitors {
            let workspace = engine.store.activeWorkspace(for: display.id)!
            guard workspace.state.columns.flatMap({ $0 }).contains(window) else { continue }
            Model.remove(&workspace.state, window, policy: LayoutPolicy(visibleColumns: 2))
            workspace.state.focused = focus
        }
        engine.catalog.forget(window)
    }

    /// The configuration changed, as a reload of it does.
    public func reload(_ config: Config) {
        engine.reloadConfig(config)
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

    /// A frame of `id`'s capture arrived at the kernel's pictures, carrying pixels.
    public func captureFrameArrives(_ id: WindowId) {
        SelfTest.scriptedPictures(of: engine).frameArrives(id, SelfTest.plainImage(width: 40, height: 30))
    }

    /// Starts counting the asks for `id`'s picture, and answers the count since the start.
    public func resetPictureAsks(_ id: WindowId) {
        let picture = SelfTest.scriptedPictures(of: engine).picture(id) as? ScriptedPicture
        picture?.resetAsks()
    }

    public func pictureAsks(_ id: WindowId) -> Int {
        (SelfTest.scriptedPictures(of: engine).picture(id) as? ScriptedPicture)?.asks ?? 0
    }

    /// The transition port holds a snapshot of `window` at the size the window has: the kernel
    /// hands it to the overview as the card's seed.
    public func holdSnapshot(of window: WindowId) {
        if scriptedTransitions == nil { installScriptedTransitions() }
        let frame = engine.lastApplied[window] ?? engine.catalog.records[window]!.frame
        scriptedTransitions?.snapshots[window] = SelfTest.plainImage(
            width: Int(frame.width), height: Int(frame.height))
    }

    /// Gives this kernel the input controller the daemon installs: a plugin can claim the
    /// input extension from here on.
    public func installInput() {
        if input == nil {
            let controller = InputController()
            controller.engine = engine
            engine.input = controller
            input = controller
        }
    }

    /// The kernel's transition provider, as the daemon installs it: switches cover and glides
    /// animate from then on, and nothing lands until the test says so.
    public func installScriptedTransitions() {
        engine.transitionExtension = ScriptedTransitions()
    }

    /// The cover of the switch on the display is on screen, as a provider's is once it captured
    /// the display.
    public func presentCover(on display: MonitorId? = nil) {
        scriptedTransitions?.presentCover(on: display ?? monitor.id)
    }

    /// The cover of the switch on the display lands now, as the kernel asks a cover that must end.
    public func landCover(on display: MonitorId? = nil) {
        engine.landCover(on: display ?? monitor.id)
    }

    private var scriptedTransitions: ScriptedTransitions? {
        engine.transitionExtension as? ScriptedTransitions
    }

    /// The kernel published every display's layout at once, as it does while nothing animates.
    public func publishLayouts() {
        for display in monitors {
            engine.relayout(monitor: display, animated: false)
        }
    }

    /// The pointer is at each of `points` in turn, one read each, and stays at the last: a pointer
    /// that crossed a display's edge between two reads the kernel makes back to back.
    public func pointerReads(_ points: Point...) {
        let lock = NSLock()
        var remaining = points
        SelfTest.scriptedPlatform(of: engine).pointer = {
            lock.lock()
            defer { lock.unlock() }
            guard let point = remaining.first else { return nil }
            if remaining.count > 1 { remaining.removeFirst() }
            return point
        }
    }

    /// One tick of the daemon's stationary pointer tracking at `point`.
    public func pointerTick(at point: Point, buttonsDown: Bool = false) {
        guard let input else { return }
        SelfTest.scriptedPlatform(of: engine).pointer = { point }
        SelfTest.scriptedPlatform(of: engine).mouseDown = { buttonsDown }
        let timer = input.startPointerTracking(engine: engine)
        timer.fire()
        timer.invalidate()
    }

    /// A mouse button went down at `point`, as the daemon's event tap delivers it.
    public func mouseDown(at point: Point) {
        input?.noteClick(at: point)
    }

    /// A window appeared on the first display: registered and adopted, as the daemon does.
    public func newcomer(_ id: WindowId) {
        let record = SelfTest.isolatedRecord(id, on: monitor, space: 8, pid: 999_650)
        record.offScreen = false
        engine.catalog.register(record)
        engine.adoptCreatedWindow(record)
    }

    /// A click at `point`: the kernel's focus-by-click path, with no screen surfaces to read.
    @discardableResult public func click(at point: Point) -> WindowId? {
        engine.focusWindow(at: point)
    }

    /// The kernel's grid on the first display's active workspace.
    public func setGrid(on: Bool) {
        _ = engine.setGrid(on ? .on : .off, monitorID: monitor.id)
    }

    /// The frame the kernel last wrote for `window`, if it has written one.
    public func frame(of window: WindowId) -> Box? {
        engine.lastApplied[window]
    }
}

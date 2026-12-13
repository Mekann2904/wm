import Foundation
import WmCore
import WmKernel

/// A kernel for a plugin suite: one isolated display with three tiled windows, the pointer
/// where a test puts it, and the host handle a plugin gets, so that drop feedback runs
/// against the real engine on the public API alone. The engine itself is not exposed: a
/// suite sees what a plugin sees.
public final class DropTargetKernelFixture {
    public let host: any PluginHost
    public let monitor: MonitorInfo
    public let windows: [WindowId]

    /// The engine, for the kernel's own suite; a plugin suite has the host alone.
    let engine: Engine

    public init() {
        let monitor = SelfTest.isolatedDisplay(906, x: 105_000)
        let engine = SelfTest.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        // Every frame write answers at once: a window the display cannot write is demoted to
        // floating after repeated failures, on the lanes' own time.
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let windows = (0..<3).map { WindowId(998_501 + UInt64($0)) }
        for id in windows {
            let record = SelfTest.isolatedRecord(id, on: monitor, space: 7, pid: 998_501)
            record.offScreen = false
            engine.catalog.register(record)
        }
        // The first window alone on the left, the other two stacked on the right.
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[windows[0]], [windows[1], windows[2]]], focused: windows[0])
        engine.focusedWindowID = windows[0]
        engine.relayout(monitor: monitor, animated: false)
        self.engine = engine
        host = PluginHostHandle(engine: engine, owner: "fixture")
        self.monitor = monitor
        self.windows = windows
    }

    /// Builds a plugin on this kernel the way the daemon does: inside its construction window.
    public func construct<T>(_ body: () -> T) -> T {
        engine.serving("fixture", body)
    }

    /// Lays the windows out in these columns, each alone in its column unless it shares one.
    public func layout(_ columns: [[WindowId]]) {
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: columns, focused: columns.first?.first)
        engine.relayout(monitor: monitor, animated: false)
    }

    /// Puts the pointer at the center of the window's slot.
    public func point(at window: WindowId) -> Point {
        let frame = engine.lastApplied[window]!
        return Point(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
    }

    /// A point no display holds.
    public var offScreen: Point { Point(x: 9_000_000, y: 9_000_000) }

    /// The pointer, in the engine's screen coordinates; nil when it cannot be read.
    public func movePointer(to point: Point?) {
        SelfTest.scriptedPlatform(of: engine).pointer = { point }
    }

    /// Starts dragging `window` if it is not dragged yet, and previews it on the active
    /// workspace: the kernel lays the other windows out as if it were lifted and reports
    /// where it would land.
    public func drag(_ window: WindowId) {
        engine.changes.beginDrag(window)
        engine.dragPreview(id: window, at: SelfTest.workspaceAddress(engine, monitor.id, 0))
    }

    /// Lets go: the window's body is where the pointer is, and the kernel lands it where the
    /// pointer judges.
    public func drop(_ window: WindowId) {
        if let point = SelfTest.scriptedPlatform(of: engine).pointer?() {
            engine.catalog.records[window]?.frame = Box(x: point.x - 200, y: point.y - 150, width: 400, height: 300)
        }
        engine.changes.interpretUserDrag(window)
    }

    /// Cancels every drag on the display.
    public func cancel() {
        engine.changes.cancelContext(on: monitor.id)
    }

    /// The frames the engine last wrote, per window.
    public func frames() -> [WindowId: Box] {
        windows.reduce(into: [:]) { $0[$1] = engine.lastApplied[$1] }
    }
}

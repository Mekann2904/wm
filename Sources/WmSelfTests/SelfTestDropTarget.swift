import Foundation
import WmCore
import WmKernel

/// The kernel's drop reports: what a plugin that asked to hear them gets for a drag, and
/// what the kernel does when a body misbehaves.
extension SelfTest {
    /// The last report, with the optional-of-optional flattened.
    private func last(_ reports: [DropTarget?]) -> DropTarget? { reports.last ?? nil }

    private mutating func resizingEndsTheDropPreview() {
        let monitor = Self.isolatedDisplay(906, x: 0)
        var now = CFAbsoluteTimeGetCurrent()
        let engine = Self.engineFixture(monitors: [monitor], clock: { now })
        let platform = Self.scriptedPlatform(of: engine)
        for id: WindowId in 1...2 {
            let record = Self.isolatedRecord(id, on: monitor, space: 0, createdAt: 0)
            record.offScreen = false
            engine.catalog.register(record)
        }
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[1], [2]], focused: 2)
        Self.scriptedWriter(of: engine).write = { _, _, _ in true }
        engine.relayout(monitor: monitor, animated: false)
        Self.scriptedWriter(of: engine).lane(for: 993_001).sync {}
        now += 5
        let second = engine.lastApplied[2]!
        platform.pointer = { Point(x: second.x + 10, y: second.y + 10) }
        platform.mouseDown = { true }
        platform.reportedFrame = { _ in Box(x: 100, y: 100, width: 370, height: 410) }
        var reports: [DropTarget?] = []
        engine.dropTargets.add { reports.append($0) }
        engine.changes.beginDrag(1)
        engine.dragPreview(id: 1, at: Self.workspaceAddress(engine, monitor.id, 0))
        check(last(reports)?.window == 1, "fixture: the moving window has a drop target")
        engine.tell(.resized(1))
        Self.pumpRunLoop { !engine.changes.isDragging(1) }
        check(!engine.changes.isDragging(1) && engine.changes.hasActiveDrags,
              "the move became a resize while the mouse stayed down")
        check(last(reports) == nil, "a move reclassified as a resize clears its drop target")
        engine.changes.cancelContext(on: monitor.id)
    }

    mutating func dropTargetRules() {
        resizingEndsTheDropPreview()
        let kernel = DropTargetKernelFixture()
        let engine = kernel.engine
        let windows = kernel.windows
        let monitor = kernel.monitor
        var reports: [DropTarget?] = []
        engine.dropTargets.add { reports.append($0) }

        let pointer = kernel.point(at: windows[2])
        kernel.movePointer(to: pointer)
        kernel.drag(windows[0])
        let target = last(reports)
        check(target?.window == windows[0] && target?.monitor == monitor.id,
              "a preview reports the dragged window on its monitor")
        check(reports.count == 1, "one preview, one report")
        check(target?.slot.contains(pointer) == true,
              "the reported slot covers the point the pointer is over")

        kernel.movePointer(to: nil)
        kernel.drag(windows[0])
        check(reports.count == 2 && last(reports) == nil, "a pointer that cannot be read reports no target")

        kernel.movePointer(to: kernel.offScreen)
        kernel.drag(windows[0])
        check(reports.count == 3 && last(reports) == nil, "a pointer no display holds reports no target")

        kernel.movePointer(to: kernel.point(at: windows[2]))
        kernel.drag(windows[0])
        let beforeDrop = last(reports)
        check(beforeDrop != nil, "a pointer back over a slot reports a target again")
        kernel.drop(windows[0])
        check(last(reports) == nil, "the drop itself reports no target")
        let landed = kernel.frames()[windows[0]]
        check(landed != nil && beforeDrop.map { abs($0.slot.x - landed!.x) < 0.01 && abs($0.slot.y - landed!.y) < 0.01
            && abs($0.slot.width - landed!.width) < 0.01 && abs($0.slot.height - landed!.height) < 0.01 } == true,
              "the slot reported before the drop is the frame the drop gives, to within a rounding step")

        kernel.movePointer(to: kernel.point(at: windows[1]))
        kernel.drag(windows[0])
        check(last(reports)?.window == windows[0], "another drag reports its own window")
        kernel.cancel()
        check(last(reports) == nil, "a cancelled drag reports no target")

        kernel.layout([[windows[0]], [windows[1]], [windows[2]]])
        let second = kernel.frames()[windows[1]]!
        kernel.movePointer(to: Point(x: second.x + second.width - 12, y: second.y + second.height - 12))
        kernel.drag(windows[0])
        let turned = last(reports)
        kernel.drop(windows[0])
        let afterTurn = kernel.frames()[windows[0]]
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        check(turned != nil && afterTurn.map { monitor.workArea.contains(Point(x: $0.x + 1, y: $0.y + 1)) } == true
            && turned.map { abs($0.slot.x - afterTurn!.x) < 0.01 && abs($0.slot.y - afterTurn!.y) < 0.01 } == true,
            "a drop that turns the page is reported where it will stand, on the display (got reported \(String(describing: turned?.slot)), landed \(String(describing: afterTurn)), columns \(workspace.state.columns), viewport \(workspace.state.viewport), focused \(String(describing: engine.focusedWindowID)))")

        kernel.cancel()
        kernel.movePointer(to: kernel.point(at: windows[1]))
        kernel.drag(windows[0])
        check(last(reports)?.window == windows[0], "fixture: the drag previews before a transition")
        engine.transitionExtension = ScriptedTransitions()
        _ = Self.holdTransition([windows[1]], on: monitor.id, in: engine)
        kernel.drag(windows[0])
        check(last(reports) == nil, "a preview during a live transition reports no target")
        engine.stopTransitions(on: monitor.id)

        kernel.movePointer(to: kernel.point(at: windows[1]))
        kernel.drag(windows[0])
        engine.forgetWindow(windows[2])
        check(last(reports)?.window == windows[0], "removing an unrelated window keeps the drag preview")
        engine.forgetWindow(windows[0])
        check(last(reports) == nil, "removing the dragged window clears its drop indicator")

        dropTargetBodiesCannotReenterTheReport()
        aBodyAddedDuringAReportWaitsForTheNext()
    }

    /// A drag that began on one display and is judged over another: the indicator judges against
    /// the display the pointer is over. The interpreter previews the drag on the workspace it began
    /// on, and that preview's targets were taken for the other display's when both displays showed
    /// the workspace of the same index: the parameter `monitor` was shadowed before the comparison
    /// (Dec 19).
    mutating func aDragFromAnotherDisplayIsJudgedOnTheDisplayItIsOver() {
        let home = SelfTest.isolatedDisplay(921, x: 105_000)
        let away = SelfTest.isolatedDisplay(922, x: 106_500)
        let engine = SelfTest.isolatedEngine(config: Config(), monitors: [home, away])
        engine.activeSpaceID = 31
        engine.spaceOfDisplay = [home.id: 31, away.id: 32]
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let dragged = WindowId(998_601), left = WindowId(998_602), right = WindowId(998_603)
        for (id, monitor, space, pid) in [(dragged, home, 31, 998_601), (left, away, 32, 998_602),
                                          (right, away, 32, 998_603)] as [(WindowId, MonitorInfo, Int, pid_t)] {
            let record = SelfTest.isolatedRecord(id, on: monitor, space: space, pid: pid)
            record.offScreen = false
            engine.catalog.register(record)
        }
        engine.store.activeWorkspace(for: home.id)!.state =
            WorkspaceState(columns: [[dragged]], focused: dragged)
        // The window under the pointer alone on the right of the other display.
        engine.store.activeWorkspace(for: away.id)!.state =
            WorkspaceState(columns: [[left], [right]], focused: left)
        engine.relayout(monitor: home, animated: false)
        engine.relayout(monitor: away, animated: false)
        var reports: [DropTarget?] = []
        engine.dropTargets.add { reports.append($0) }
        let column = engine.lastApplied[right]!
        SelfTest.scriptedPlatform(of: engine).pointer = {
            Point(x: column.x + column.width / 2, y: column.y + column.height * 0.1)
        }
        engine.changes.beginDrag(dragged)
        engine.dragPreview(id: dragged, at: SelfTest.workspaceAddress(engine, home.id, 0))
        let target = reports.last ?? nil
        check(target?.window == dragged && target?.monitor == away.id,
              "a drag begun on another display reports its window on the display the pointer is over (got \(target.map { "monitor \($0.monitor)" } ?? "nil"))")
        check(target.map { $0.slot.x == column.x && $0.slot.width == column.width } == true,
              "the slot lies in the column the pointer is over on that display (got \(target.map { "slot \($0.slot)" } ?? "nil"), column \(column))")
        engine.changes.cancelContext(on: home.id)
        engine.changes.cancelContext(on: away.id)
    }

    /// A body that starts a drag inside its own report must not report inside that report.
    private mutating func dropTargetBodiesCannotReenterTheReport() {
        let kernel = DropTargetKernelFixture()
        let engine = kernel.engine
        let windows = kernel.windows
        var reports: [DropTarget?] = []
        var nested = 0
        engine.dropTargets.add { reports.append($0) }
        engine.dropTargets.add { _ in
            nested += 1
            kernel.drag(windows[1])
        }
        kernel.movePointer(to: kernel.point(at: windows[2]))
        kernel.drag(windows[0])
        check(nested == 1, "the body ran once: the drag it started inside its report did not reach it")
        check(reports.count == 1 && last(reports)?.window == windows[0],
              "the nested preview reported nothing; the outer one reported once")
        kernel.cancel()
    }

    /// The kernel iterates the bodies it had when the report began.
    private mutating func aBodyAddedDuringAReportWaitsForTheNext() {
        let kernel = DropTargetKernelFixture()
        let engine = kernel.engine
        let windows = kernel.windows
        var late = 0
        var added = false
        var reports = 0
        engine.dropTargets.add { _ in reports += 1 }
        engine.dropTargets.add { _ in
            guard !added else { return }
            added = true
            engine.dropTargets.add { _ in late += 1 }
        }
        kernel.movePointer(to: kernel.point(at: windows[2]))
        kernel.drag(windows[0])
        check(added && reports == 1 && late == 0, "a body added during a report is not called by it")
        kernel.drag(windows[0])
        check(reports == 2 && late == 1, "the next report calls it once")
        kernel.cancel()
    }
}

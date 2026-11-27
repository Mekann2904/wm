@testable import OverflowKit
import Foundation

final class SelfTestRefreshCounter: OverviewPresenting {
    var isOpen = false
    var refreshes = 0

    func close(immediate _: Bool) {}
    func refresh() { refreshes += 1 }
    func contextWillChange(on _: MonitorId) {}
    func workspaceChanged(monitorID _: MonitorId) {}
}

extension SelfTest {
    mutating func faultsEngine() {
        rollbackRestoresTheExactOriginWhenNothingElseMoved()
        dragRollbackKeepsAnotherWindowsMove()
        rollbackAfterACommittedMoveIsANoOp()
        overviewDropTargetsByIDAfterAPrune()
        prunedWorkspaceRefreshesTheOverlayOnce()
    }

    static func workspaceAddress(
        _ engine: Engine,
        _ monitor: MonitorId,
        _ index: Int
    ) -> WorkspaceAddress {
        let list = engine.store.workspaces(for: monitor)
        guard list.indices.contains(index) else {
            return WorkspaceAddress(monitor: monitor, workspaceID: 0)
        }
        return WorkspaceAddress(monitor: monitor, workspaceID: list[index].id)
    }

    private func dragFixture(
        _ monitor: MonitorInfo,
        _ dragged: WindowId,
        _ other: WindowId,
        pid: pid_t
    ) -> Engine {
        let engine = Self.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 3
        engine.spaceOfDisplay = [monitor.id: 3]
        for id in [dragged, other] {
            let record = Self.isolatedRecord(id, on: monitor, space: 3, pid: pid)
            record.presumedMinimized = false
            engine.catalog.register(record)
        }
        _ = engine.store.ensureWorkspace(id: 4, for: monitor.id)
        return engine
    }

    private func lift(_ engine: Engine, _ id: WindowId, on monitor: MonitorInfo, workspace: Int) {
        engine.changes.beginDrag(id)
        engine.dragPreview(id: id, at: Self.workspaceAddress(engine, monitor.id, workspace))
    }

    mutating func rollbackRestoresTheExactOriginWhenNothingElseMoved() {
        let monitor = Self.isolatedDisplay(944, x: 970_000)
        let engine = dragFixture(monitor, 944_801, 944_802, pid: 995_801)
        let workspace = engine.store.ensureWorkspace(id: 2, for: monitor.id)!

        let index = engine.store.index(ofWorkspace: 2, for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[944_801, 944_802]])
        engine.focusedWindowID = 944_801
        lift(engine, 944_801, on: monitor, workspace: index)
        check(
            workspace.state.columns == [[944_802]],
            "H8 fixture: the drag preview lifts the window out of its column"
        )
        engine.changes.cancelContext(on: monitor.id)
        check(
            workspace.state.columns == [[944_801, 944_802]],
            "H8: a window that shared its column returns to its exact slot"
        )

        workspace.state = WorkspaceState(columns: [[944_801], [944_802]])
        engine.focusedWindowID = 944_801
        lift(engine, 944_801, on: monitor, workspace: index)
        engine.changes.cancelContext(on: monitor.id)
        check(
            workspace.state.columns == [[944_801], [944_802]],
            "H8: a window alone in its column returns as that column"
        )

        workspace.state = WorkspaceState(columns: [[944_802], [944_801]])
        engine.focusedWindowID = 944_801
        lift(engine, 944_801, on: monitor, workspace: index)
        engine.changes.cancelContext(on: monitor.id)
        check(
            workspace.state.columns == [[944_802], [944_801]],
            "H8: a window alone in the last column returns as the last column"
        )

        let floating = engine.catalog.records[944_802]!
        floating.tilingMode = .userFloating
        workspace.floating[944_802] = floating.frame
        workspace.state = WorkspaceState(columns: [[944_801]])
        engine.focusedWindowID = 944_802
        engine.changes.beginDrag(944_802)
        engine.changes.cancelContext(on: monitor.id)
        check(
            workspace.floating[944_802] == floating.frame,
            "H8: cancelling a floating drag leaves its frame intact"
        )
        check(
            workspace.state.columns == [[944_801]],
            "H8: a floating drag never writes the tiled columns"
        )
    }

    mutating func dragRollbackKeepsAnotherWindowsMove() {
        let monitor = Self.isolatedDisplay(945, x: 971_000)
        let engine = dragFixture(monitor, 945_801, 945_802, pid: 995_802)
        let second = engine.store.ensureWorkspace(id: 2, for: monitor.id)!
        second.state = WorkspaceState(columns: [[945_801], [945_802]], focused: 945_801)
        engine.focusedWindowID = 945_801
        engine.changes.beginDrag(945_801)
        engine.focusedWindowID = 945_802
        _ = engine.moveNodeToWorkspace(target: .id(4), follow: false)
        engine.changes.cancelContext(on: monitor.id)
        check(
            !engine.store.audit().contains { $0.invariant == .windowInTwoWorkspaces },
            "H8: a rollback never resurrects a window another move already took away"
        )
        check(
            engine.assignments[945_802]?.index == engine.store.index(ofWorkspace: 4, for: monitor.id),
            "H8: the interleaved move keeps its destination"
        )
        check(
            StatePersistence.isValid(engine.snapshotForPersistence()),
            "H8: the snapshot stays saveable after a rollback that overlaps another move"
        )
        check(
            second.state.columns.contains { $0.contains(945_801) }
                && !second.state.columns.contains { $0.contains(945_802) },
            "H8: the dragged window returns to its workspace and the mover does not"
        )
    }

    mutating func rollbackAfterACommittedMoveIsANoOp() {
        let monitor = Self.isolatedDisplay(946, x: 972_000)
        let engine = dragFixture(monitor, 946_801, 946_802, pid: 995_803)
        let second = engine.store.ensureWorkspace(id: 2, for: monitor.id)!
        second.state = WorkspaceState(columns: [[946_801], [946_802]], focused: 946_801)
        engine.focusedWindowID = 946_801
        engine.changes.beginDrag(946_801)
        _ = engine.moveNodeToWorkspace(target: .id(4), follow: false)
        let fourth = engine.store.workspace(id: 4, for: monitor.id)!
        let committed = fourth.state
        engine.changes.cancelContext(on: monitor.id)
        check(
            fourth.state == committed,
            "H8: a rollback after the dragged window's own move is committed changes nothing"
        )
        check(
            engine.assignments[946_801]?.index == engine.store.index(ofWorkspace: 4, for: monitor.id),
            "H8: the committed destination survives the rollback"
        )
        check(
            !second.state.columns.contains { $0.contains(946_801) },
            "H8: a committed move is never undone by the drag's origin"
        )
    }

    mutating func overviewDropTargetsByIDAfterAPrune() {
        let monitor = Self.isolatedDisplay(947, x: 973_000)
        let engine = Self.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 3
        engine.spaceOfDisplay = [monitor.id: 3]
        let dragged = Self.isolatedRecord(947_801, on: monitor, space: 3, pid: 995_804)
        let middle = Self.isolatedRecord(947_802, on: monitor, space: 3, pid: 995_805)
        let holder = Self.isolatedRecord(947_803, on: monitor, space: 3, pid: 995_806)
        for record in [dragged, middle, holder] {
            record.presumedMinimized = false
            engine.catalog.register(record)
        }
        let first = engine.store.workspaces(for: monitor.id)[0]
        first.state = WorkspaceState(columns: [[dragged.windowID]], focused: dragged.windowID)
        let second = engine.store.ensureWorkspace(id: 2, for: monitor.id)!
        second.state = WorkspaceState(columns: [[middle.windowID]])
        let third = engine.store.ensureWorkspace(id: 3, for: monitor.id)!
        third.state = WorkspaceState(columns: [[holder.windowID]])
        engine.focusedWindowID = dragged.windowID
        guard let plan = engine.overviewWorkspaces(monitorID: monitor.id) else {
            check(false, "H25 fixture: the monitor publishes an overview plan")
            return
        }
        check(plan.workspaces.count == 3, "H25 fixture: three workspace cards")
        let prunedCard = plan.workspaces[1]
        let thirdCard = plan.workspaces[2]
        engine.windowDestroyedNow(middle.windowID)
        check(
            engine.store.workspaces(for: monitor.id).count == 2,
            "H25 fixture: emptying the middle workspace prunes it"
        )
        check(
            !engine.overviewDrop(
                id: dragged.windowID,
                into: prunedCard.address,
                contentPoint: Point(x: 200, y: 200)
            ),
            "H25: a drop onto the card of a pruned workspace moves nothing"
        )
        check(
            engine.assignment(of: dragged.windowID)?.index
                == engine.store.index(ofWorkspace: first.id, for: monitor.id),
            "H25: the rejected drop leaves the window in its own workspace"
        )
        check(
            engine.overviewDrop(
                id: dragged.windowID,
                into: thirdCard.address,
                contentPoint: Point(x: 200, y: 200)
            ),
            "H25: a drop onto a surviving card is accepted"
        )
        let landed = engine.assignment(of: dragged.windowID).flatMap {
            engine.workspaceContext(monitorID: $0.monitor, index: $0.index)?.workspace.id
        }
        check(
            landed == thirdCard.workspaceID,
            "H25: the drop lands in the workspace the card held, not the one that slid into its index"
        )
        check(
            !engine.store.audit().contains { $0.invariant == .windowInTwoWorkspaces },
            "H25: an overview drop never leaves a window in two workspaces"
        )
    }

    mutating func prunedWorkspaceRefreshesTheOverlayOnce() {
        let monitor = Self.isolatedDisplay(948, x: 974_000)
        let engine = Self.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 3
        engine.spaceOfDisplay = [monitor.id: 3]
        let counter = SelfTestRefreshCounter()
        engine.overlay = counter
        let middle = Self.isolatedRecord(948_801, on: monitor, space: 3, pid: 995_807)
        let keeper = Self.isolatedRecord(948_802, on: monitor, space: 3, pid: 995_808)
        for record in [middle, keeper] {
            record.presumedMinimized = false
            engine.catalog.register(record)
        }
        let first = engine.store.workspaces(for: monitor.id)[0]
        first.state = WorkspaceState(columns: [[keeper.windowID]], focused: keeper.windowID)
        let second = engine.store.ensureWorkspace(id: 2, for: monitor.id)!
        second.state = WorkspaceState(columns: [[middle.windowID]])
        engine.windowDestroyedNow(middle.windowID)
        check(
            engine.store.workspace(id: 2, for: monitor.id) == nil,
            "H25 fixture: the emptied inactive workspace is pruned"
        )
        check(
            counter.refreshes == 1,
            "H25: a prune refreshes the overview exactly once"
        )
        engine.windowDestroyedNow(keeper.windowID)
        check(
            counter.refreshes == 1,
            "H25: a destroy that prunes nothing does not refresh the overview"
        )
    }
}

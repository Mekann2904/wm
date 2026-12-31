import Foundation
import WmCore
import WmKernel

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
        rollbackKeepsThePageSplitTheDragStartedFrom()
        dragRollbackKeepsAnotherWindowsMove()
        rollbackAfterACommittedMoveIsANoOp()
        overviewDropTargetsByIDAfterAPrune()
        overviewDropToAHiddenCardLeavesTheFocusOnTheShownWorkspace()
        statusListsFloatsByNumber()
        overviewDropParksTheDestinationAfterAPrune()
        prunedWorkspaceRefreshesTheOverlayOnce()
        modelMembershipRules()
        suspendedCauseRules()
        rawPageWriteIsNormalized()
        destroyedPinnedWindowLeavesASaveableSnapshot()
        staleTitleReadDoesNotWriteTheNewRecord()
        blindPidMemoDiesWithItsLastRecord()
        lateWriteCompletionCannotDemoteANewRecord()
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
            record.offScreen = false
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

    mutating func rollbackKeepsThePageSplitTheDragStartedFrom() {
        let monitor = Self.isolatedDisplay(944, x: 970_000)
        let engine = dragFixture(monitor, 944_801, 944_802, pid: 995_801)
        let workspace = engine.store.ensureWorkspace(id: 2, for: monitor.id)!
        let index = engine.store.index(ofWorkspace: 2, for: monitor.id)!

        workspace.state = WorkspaceState(columns: [[944_801], [944_802]], nextGroupId: 2)
        workspace.state.pageGroups = [
            PageGroup(id: 1, firstColumn: 0, columnShares: [0.7, 0.3], rowShares: [[1], [1]])
        ]
        engine.focusedWindowID = 944_801
        lift(engine, 944_801, on: monitor, workspace: index)
        engine.changes.cancelContext(on: monitor.id)
        check(
            workspace.state.columns == [[944_801], [944_802]]
                && workspace.state.pageGroups.map(\.columnShares) == [[0.7, 0.3]],
            "H8: a cancelled drag gives the columns back the split it started with (got \(workspace.state.pageGroups.map(\.columnShares)))"
        )

        workspace.state = WorkspaceState(columns: [[944_801, 944_802]], nextGroupId: 2)
        workspace.state.pageGroups = [
            PageGroup(id: 1, firstColumn: 0, columnShares: [1], rowShares: [[0.7, 0.3]])
        ]
        engine.focusedWindowID = 944_802
        lift(engine, 944_802, on: monitor, workspace: index)
        engine.changes.cancelContext(on: monitor.id)
        check(
            workspace.state.columns == [[944_801, 944_802]]
                && workspace.state.pageGroups.map(\.rowShares) == [[[0.7, 0.3]]],
            "H8: a cancelled drag gives the rows back the split it started with (got \(workspace.state.pageGroups.map(\.rowShares)))"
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
            engine.tiledAssignment(of: 945_802)?.index == engine.store.index(ofWorkspace: 4, for: monitor.id),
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
            engine.tiledAssignment(of: 946_801)?.index == engine.store.index(ofWorkspace: 4, for: monitor.id),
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
            record.offScreen = false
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

    /// A drop onto a card that is not shown leaves the keyboard focus on the shown workspace, as
    /// a move without follow does.
    mutating func overviewDropToAHiddenCardLeavesTheFocusOnTheShownWorkspace() {
        let monitor = Self.isolatedDisplay(946, x: 972_000)
        let engine = Self.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 3
        engine.spaceOfDisplay = [monitor.id: 3]
        let dragged = Self.isolatedRecord(946_801, on: monitor, space: 3, pid: 995_804)
        let mate = Self.isolatedRecord(946_802, on: monitor, space: 3, pid: 995_805)
        let holder = Self.isolatedRecord(946_803, on: monitor, space: 3, pid: 995_806)
        for record in [dragged, mate, holder] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        let first = engine.store.workspaces(for: monitor.id)[0]
        first.state = WorkspaceState(columns: [[dragged.windowID], [mate.windowID]], focused: dragged.windowID)
        engine.store.ensureWorkspace(id: 3, for: monitor.id)!.state = WorkspaceState(columns: [[holder.windowID]])
        engine.focusedWindowID = dragged.windowID
        engine.relayout(monitor: monitor, animated: false)
        let card = engine.overviewWorkspaces(monitorID: monitor.id)!.workspaces.last!
        check(
            engine.overviewDrop(id: dragged.windowID, into: card.address, contentPoint: Point(x: 200, y: 200)),
            "the drop onto the hidden card is accepted"
        )
        let focus = engine.focusedWindowID.flatMap { engine.assignment(of: $0) }
        check(
            focus?.index == 0 && engine.focusedWindowID == mate.windowID
                && engine.focusReportIsVisible(mate.windowID),
            "the keyboard focus stays on the shown workspace"
        )
    }

    /// The status lists a workspace's floats by number, whatever order they came in.
    mutating func statusListsFloatsByNumber() {
        var floats: [[UInt64]] = []
        let orders: [(Int, [Int])] = [(0, [946_811, 946_812, 946_813]), (1, [946_813, 946_811, 946_812])]
        for (offset, ids) in orders {
            let monitor = Self.isolatedDisplay(MonitorId(950 + offset), x: 976_000 + Double(offset) * 10_000)
            let engine = Self.engineFixture(monitors: [monitor])
            let workspace = engine.store.activeWorkspace(for: monitor.id)!
            for id in ids {
                let record = Self.isolatedRecord(WindowId(id), on: monitor, space: 0, pid: 995_804)
                record.tilingMode = .userFloating
                engine.catalog.register(record)
                workspace.floating[record.windowID] = Box(x: 10, y: 10, width: 300, height: 200)
            }
            let json = try? JSONSerialization.jsonObject(with: Data(engine.statusJSON().utf8)) as? [String: Any]
            let shown = json?["monitors"] as? [[String: Any]]
            let workspaces = shown?.first?["workspaces"] as? [[String: Any]]
            floats.append((workspaces?.first?["floating"] as? [NSNumber])?.map(\.uint64Value) ?? [])
        }
        check(floats.count == 2 && !floats[0].isEmpty && floats[0] == floats[1]
              && floats[0] == [946_811, 946_812, 946_813] as [UInt64],
              "the floats read by number in both statuses (got \(floats))")
    }

    /// A drop whose relayout prunes workspaces parks the destination under its new index.
    mutating func overviewDropParksTheDestinationAfterAPrune() {
        let monitor = Self.isolatedDisplay(951, x: 977_000)
        let engine = Self.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 3
        engine.spaceOfDisplay = [monitor.id: 3]
        let dragged = Self.isolatedRecord(951_801, on: monitor, space: 3, pid: 995_804)
        let holder = Self.isolatedRecord(951_802, on: monitor, space: 3, pid: 995_805)
        let active = Self.isolatedRecord(951_803, on: monitor, space: 3, pid: 995_806)
        for record in [dragged, holder, active] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        engine.store.ensureWorkspace(id: 2, for: monitor.id)!.state = WorkspaceState(columns: [[dragged.windowID]])
        let destination = engine.store.ensureWorkspace(id: 3, for: monitor.id)!
        destination.state = WorkspaceState(columns: [[holder.windowID]])
        engine.store.ensureWorkspace(id: 4, for: monitor.id)!.state = WorkspaceState(columns: [[active.windowID]])
        engine.store.setActiveWorkspace(index: 3, for: monitor.id)
        engine.focusedWindowID = active.windowID
        engine.relayout(monitor: monitor, animated: false)
        guard let plan = engine.overviewWorkspaces(monitorID: monitor.id),
              plan.workspaces.count == 4
        else {
            check(false, "fixture: four cards, the last one shown")
            return
        }
        engine.deferred.prunes.insert(monitor.id)
        check(
            engine.overviewDrop(
                id: dragged.windowID,
                into: plan.workspaces[2].address,
                contentPoint: Point(x: 200, y: 200)
            ),
            "the drop onto the third card is accepted"
        )
        check(
            engine.store.workspaces(for: monitor.id).map(\.id) == [3, 4],
            "the prunes removed the two workspaces the drop left empty"
        )
        check(
            engine.lastApplied[holder.windowID] == engine.parkFrame(for: holder, monitor: monitor),
            "the destination's window is parked at its layout size"
        )
    }

    mutating func prunedWorkspaceRefreshesTheOverlayOnce() {
        let monitor = Self.isolatedDisplay(948, x: 974_000)
        let engine = Self.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 3
        engine.spaceOfDisplay = [monitor.id: 3]
        let counter = SelfTestRefreshCounter()
        _ = engine.serving("counter") { engine.claim(overview: counter) }
        let middle = Self.isolatedRecord(948_801, on: monitor, space: 3, pid: 995_807)
        let keeper = Self.isolatedRecord(948_802, on: monitor, space: 3, pid: 995_808)
        for record in [middle, keeper] {
            record.offScreen = false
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

    mutating func destroyedPinnedWindowLeavesASaveableSnapshot() {
        let monitor = Self.isolatedDisplay(950, x: 976_000)
        let engine = Self.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 3
        engine.spaceOfDisplay = [monitor.id: 3]
        let zen = Self.isolatedRecord(950_801, on: monitor, space: 3, pid: 995_811)
        let spare = Self.isolatedRecord(950_802, on: monitor, space: 3, pid: 995_812)
        for record in [zen, spare] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[zen.windowID], [spare.windowID]])
        let pins = StaticLayoutPins(precedence: 1)
        pins.workspace = workspace
        pins.pin = LayoutPin(window: zen.windowID, solitary: true, releasedByPan: true)
        engine.pins.add(pins)
        engine.forgetWindow(zen.windowID)
        check(pins.pin == nil, "H14: forgetting the pinned window releases the pin")
        check(
            !engine.audit().contains { $0.invariant == .pinNotMember },
            "H14: the forgotten zen window leaves no dangling zen rule"
        )
        check(
            StatePersistence.isValid(engine.snapshotForPersistence()),
            "H14: the snapshot stays saveable after the zen window is forgotten"
        )
        var listed: Set<WindowId> = []
        let scanned = Self.isolatedEngine(
            config: Config(),
            monitors: [monitor],
            windowList: { _ in
                listed.map {
                    CGWindowSnapshot(
                        id: $0, pid: -1, layer: 0, ownerName: nil, bounds: nil, onScreen: true
                    )
                }
            }
        )
        scanned.stateWriter = StateWriter { _ in true }
        Self.scriptedPlatform(of: scanned).pointer = { nil }
        scanned.activeSpaceID = 3
        scanned.spaceOfDisplay = [monitor.id: 3]
        let stale = Self.isolatedRecord(950_803, on: monitor, space: 3, pid: 995_811)
        let survivor = Self.isolatedRecord(950_804, on: monitor, space: 3, pid: 995_811)
        for record in [stale, survivor] {
            record.offScreen = false
            scanned.catalog.register(record)
        }
        let scanWorkspace = scanned.store.activeWorkspace(for: monitor.id)!
        scanWorkspace.state = WorkspaceState(columns: [[survivor.windowID]])
        listed = [survivor.windowID]
        scanned.catalog.refresh()
        scanWorkspace.state = WorkspaceState(columns: [[stale.windowID], [survivor.windowID]])
        let scanPins = StaticLayoutPins(precedence: 1)
        scanPins.workspace = scanWorkspace
        scanPins.pin = LayoutPin(window: stale.windowID, solitary: true, releasedByPan: true)
        scanned.pins.add(scanPins)
        scanned.catalog.forget(stale.windowID)
        scanned.healModel(
            monitorID: monitor.id,
            workspaceIndex: scanned.store.activeWorkspaceIndex(for: monitor.id)
        )
        check(
            !scanWorkspace.state.columns.contains { $0.contains(stale.windowID) },
            "H14 fixture: the heal drops the row of the record the listing no longer knows"
        )
        check(scanPins.pin == nil, "H14: a stale pin dies with the row that held it")
        check(
            StatePersistence.isValid(scanned.snapshotForPersistence()),
            "H14: healing a stale pin leaves a saveable snapshot"
        )
    }

    mutating func staleTitleReadDoesNotWriteTheNewRecord() {
        let monitor = Self.isolatedDisplay(951, x: 977_000)
        let engine = Self.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 3
        engine.spaceOfDisplay = [monitor.id: 3]
        let pid: pid_t = 995_813
        let id: WindowId = 951_801
        let stale = Self.isolatedRecord(id, on: monitor, space: 3, pid: pid)
        stale.offScreen = false
        stale.title = "old"
        engine.catalog.register(stale)
        engine.store.activeWorkspace(for: monitor.id)!.state =
            WorkspaceState(columns: [[id]], focused: id)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        SelfTest.scriptedPlatform(of: engine).title = { _ in
            entered.signal()
            release.wait()
            return "old"
        }
        defer {
            release.signal()
            ApplicationLane.of(pid: pid).sync {}
            ApplicationLane.retire(pid: pid)
        }
        engine.tell(.titleChanged(id))
        check(entered.wait(timeout: .now() + 2) == .success, "H17 fixture: the title read owns the app lane")
        engine.focusedWindowID = nil
        engine.windowDestroyedNow(id)
        let fresh = Self.isolatedRecord(id, on: monitor, space: 3, pid: pid)
        fresh.offScreen = false
        fresh.title = "new"
        engine.catalog.register(fresh)
        release.signal()
        SelfTest.scriptedPlatform(of: engine).lane.sync {}
        Self.drainMainQueue()
        check(engine.catalog.records[id] === fresh, "H17: the recreated record keeps its identity")
        check(fresh.title == "new", "H17: a stale title read never writes the recreated record")
        check(engine.titleReads[id] == nil, "H17: forgetting a window retires its title read")
    }

    mutating func blindPidMemoDiesWithItsLastRecord() {
        let monitor = Self.isolatedDisplay(952, x: 978_000)
        let engine = Self.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 3
        engine.spaceOfDisplay = [monitor.id: 3]
        let pid: pid_t = 995_814
        let dead = Self.isolatedRecord(952_801, on: monitor, space: 3, pid: pid)
        dead.offScreen = false
        engine.catalog.register(dead)
        engine.store.activeWorkspace(for: monitor.id)!.state =
            WorkspaceState(columns: [[dead.windowID]])
        engine.nativeFullscreenBlindPids.insert(pid)
        engine.probeNativeFullscreen(id: dead.windowID)
        check(
            !engine.nativeFullscreenProbes.contains(dead.windowID),
            "H18 fixture: the pid's blind memo blocks the probe"
        )
        engine.focusedWindowID = nil
        engine.windowDestroyedNow(dead.windowID)
        check(!engine.nativeFullscreenBlindPids.contains(pid), "H18: the blind memo dies with the pid's last record")
        let fresh = Self.isolatedRecord(952_802, on: monitor, space: 3, pid: pid)
        fresh.offScreen = false
        engine.catalog.register(fresh)
        engine.probeNativeFullscreen(id: fresh.windowID)
        check(
            engine.nativeFullscreenProbes.contains(fresh.windowID),
            "H18: a new window of the same pid is probed again"
        )
    }

    mutating func lateWriteCompletionCannotDemoteANewRecord() {
        let monitor = Self.isolatedDisplay(953, x: 979_000)
        let engine = Self.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 3
        engine.spaceOfDisplay = [monitor.id: 3]
        let old = Self.isolatedRecord(953_801, on: monitor, space: 3, pid: 995_815)
        old.offScreen = false
        engine.catalog.register(old)
        engine.store.activeWorkspace(for: monitor.id)!.state =
            WorkspaceState(columns: [[old.windowID]])
        engine.focusedWindowID = nil
        engine.forgetWindow(old.windowID)
        let fresh = Self.isolatedRecord(953_801, on: monitor, space: 3, pid: 995_815)
        fresh.offScreen = false
        engine.catalog.register(fresh)
        engine.store.activeWorkspace(for: monitor.id)!.state =
            WorkspaceState(columns: [[fresh.windowID]])
        for _ in 0..<3 {
            engine.applier.onWriteResults?([], [old])
        }
        check(
            fresh.writeFailures == 0,
            "H17: a late write completion cannot charge a recreated record"
        )
        check(
            fresh.tilingMode == .tiled,
            "H17: a late write completion cannot demote a recreated record"
        )
        check(
            engine.tiledAssignment(of: fresh.windowID) != nil,
            "H17: a late write completion cannot take the recreated record's row away"
        )
        check(
            !engine.gaveUpWrites.contains(fresh.windowID),
            "H17: a late failure never reports the recreated record as given up"
        )
    }

    mutating func rawPageWriteIsNormalized() {
        let monitor = Self.isolatedDisplay(954, x: 980_000)
        let engine = Self.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 3
        engine.spaceOfDisplay = [monitor.id: 3]
        let ids: [WindowId] = [954_801, 954_802, 954_803]
        for id in ids {
            let record = Self.isolatedRecord(id, on: monitor, space: 3, pid: 995_816)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let index = engine.store.activeWorkspaceIndex(for: monitor.id)
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: ids.map { [$0] })
        engine.focusedWindowID = ids[0]
        let policy = engine.modelPolicy(on: monitor.id)
        let raw = DisplayedPage(anchorWindow: ids[2], columnCount: policy.visibleColumns)
        workspace.state.displayedPage = raw
        check(
            !Model.displayedPageValid(workspace.state, policy: policy),
            "H12 fixture: the raw page runs past the last column"
        )
        _ = engine.selectPage(raw, workspace: workspace, monitor: monitor)
        check(
            workspace.state.displayedPage == nil,
            "H12: a page write the policy cannot show is normalized away"
        )
        workspace.state.displayedPage = DisplayedPage(anchorWindow: ids[0], columnCount: 2)
        _ = engine.selectPage(workspace.state.displayedPage, workspace: workspace, monitor: monitor)
        check(
            workspace.state.displayedPage == DisplayedPage(anchorWindow: ids[0], columnCount: 2),
            "H12: the normalizer keeps a page the policy can show"
        )
        engine.setDisplayedPage(raw, on: monitor.id, index: index)
        check(
            workspace.state.displayedPage == nil,
            "H12: the single page write point normalizes every caller"
        )
        check(
            workspace.state.audit(policy).isEmpty,
            "H12: a normalized page leaves no audit finding"
        )
    }
}

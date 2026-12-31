import AppKit
import Foundation
import WmCore
import WmKernel

extension SelfTest {
    mutating func gridOffCascadeSizesEveryWindowAlikeAndStairsThemFromTheTopLeft() {
        let area = Box(x: 100, y: 50, width: 1000, height: 700)
        let columns: [[WindowId]] = [[1, 2], [3, 4], [5, 6]]
        let landing = Engine.gridOffCascade(members: columns, focused: 4, area: area)
        check(
            landing.count == 6
                && landing.values.allSatisfy { $0.width == 600 && $0.height == 420 },
            "every window of the cascade takes one size, 60% of the tiling area"
        )

        let order: [WindowId] = [1, 2, 3, 5, 6, 4]
        check(
            Engine.cascadeOrder(members: columns, focused: 4) == order,
            "the stack follows the column order, each column top to bottom, with the focused window last"
        )
        func box(_ id: WindowId) -> Box { landing[id] ?? Box() }
        check(
            zip(order.dropFirst(), order).allSatisfy {
                box($0).x - box($1).x == Engine.cascadeStep
                    && box($0).y - box($1).y == Engine.cascadeStep
            },
            "each window sits 32 points right and down from the one before it"
        )
        check(
            box(4).x == landing.values.map(\.x).max()
                && box(4).y == landing.values.map(\.y).max(),
            "the focused window is the last of the stack, so it is on top and fully visible"
        )

        let left = landing.values.map(\.x).min() ?? 0
        let right = landing.values.map { $0.x + $0.width }.max() ?? 0
        let top = landing.values.map(\.y).min() ?? 0
        let bottom = landing.values.map { $0.y + $0.height }.max() ?? 0
        check(
            left - area.x == area.x + area.width - right
                && top - area.y == area.y + area.height - bottom,
            "the whole stack is centred in the tiling area"
        )
        check(
            landing.values.allSatisfy {
                $0.x >= area.x && $0.y >= area.y
                    && $0.x + $0.width <= area.x + area.width
                    && $0.y + $0.height <= area.y + area.height
            },
            "every frame of the cascade is inside the tiling area"
        )
        check(
            landing[1] == Box(x: 220, y: 110, width: 600, height: 420),
            "the stack starts where the centring puts its first window (got \(String(describing: landing[1])))"
        )

        check(
            Engine.gridOffCascade(members: [[9]], focused: 9, area: area)[9]
                == Box(x: area.x + 200, y: area.y + 140, width: 600, height: 420),
            "a single window sits centred in the tiling area"
        )
        check(
            Engine.gridOffCascade(members: [], focused: nil, area: area).isEmpty,
            "a workspace with no member stacks nothing"
        )
        check(
            Engine.cascadeOrder(members: columns, focused: 99) == [1, 2, 3, 4, 5, 6],
            "a focus on a window that is no column leaves the column order as it is"
        )
    }

    mutating func gridOffCascadeShrinksItsStepWhenTheStackWouldNotFit() {
        let area = Box(x: 100, y: 50, width: 1000, height: 700)
        let columns = (1...40).map { [WindowId($0)] }
        let landing = Engine.gridOffCascade(members: columns, focused: 40, area: area)
        check(landing.count == 40, "every one of forty windows lands in the cascade")
        let xs = landing.values.map(\.x).sorted()
        let step = xs[1] - xs[0]
        check(
            step == 7,
            "forty windows close the step to 7 points, the largest whole number at which the stack fits (got \(step))"
        )
        let ys = landing.values.map(\.y).sorted()
        check(
            Set(zip(xs.dropFirst(), xs).map { $0 - $1 }) == [step]
                && Set(zip(ys.dropFirst(), ys).map { $0 - $1 }) == [step],
            "every window keeps that one step right and down from the one before it"
        )
        check(
            xs.last! + 600 <= area.x + area.width && ys.last! + 420 <= area.y + area.height,
            "the last window of the stack is inside the tiling area"
        )
    }

    mutating func aFloatingWindowOffTheGridKeepsAStripOnTheDisplay() {
        let display = Box(x: 0, y: 0, width: 1000, height: 800)
        let hangingLeft = Box(x: -480, y: -380, width: 500, height: 400).hangingInside(display, strip: 24)
        check(
            hangingLeft.x + hangingLeft.width == 24 && hangingLeft.y + hangingLeft.height == 24,
            "a frame that hangs past the left and top edges keeps 24 points of it on the display"
        )
        check(
            hangingLeft.width == 500 && hangingLeft.height == 400,
            "keeping a strip on the display does not resize the window"
        )
        let hangingRight = Box(x: 1200, y: 900, width: 500, height: 400).hangingInside(display, strip: 24)
        check(
            hangingRight.x == 976 && hangingRight.y == 776,
            "a frame that hangs past the right and bottom edges keeps 24 points of it on the display"
        )
        let inside = Box(x: 100, y: 100, width: 400, height: 300)
        check(inside.hangingInside(display, strip: 24) == inside, "a frame inside the display is not moved")
        let flush = Box(x: 0, y: 0, width: 10, height: 10)
        check(flush.hangingInside(display, strip: 24) == flush,
              "a window narrower than the strip, whole on the display at its edge, is not moved (got \(flush.hangingInside(display, strip: 24)))")
        let sliver = Box(x: -1000, y: -1000, width: 10, height: 10).hangingInside(display, strip: 24)
        check(
            sliver == Box(x: 0, y: 0, width: 10, height: 10),
            "a window narrower than the strip stays on the display whole, up to its edge"
        )
    }

    mutating func aWindowJoinsAnOffWorkspaceAsAFloat() {
        let monitor = Self.isolatedDisplay(950, x: 950_000)
        let onGrid = Workspace(id: 1)
        let offGrid = Workspace(id: 2)
        offGrid.grid = .off(kept: WorkspaceState(columns: [[7]], focused: 7))
        let tiled = Self.isolatedRecord(950_001, on: monitor, space: 0)
        let userFloat = Self.isolatedRecord(950_002, on: monitor, space: 0)
        userFloat.tilingMode = .userFloating
        let failed = Self.isolatedRecord(950_003, on: monitor, space: 0)
        failed.tilingMode = .writeFailureFloating
        let gridOff = Self.isolatedRecord(950_004, on: monitor, space: 0)
        gridOff.tilingMode = .gridOffFloating
        let dialog = Self.isolatedRecord(950_005, on: monitor, space: 0, classification: .floatingTracked)

        check(
            Engine.seat(for: tiled, in: onGrid) == .column
                && Engine.seat(for: tiled, in: offGrid) == .floating,
            "a tiled window is a column on the grid and a float while it is off"
        )
        check(
            Engine.seat(for: userFloat, in: onGrid) == .floating
                && Engine.seat(for: userFloat, in: offGrid) == .floating
                && Engine.seat(for: failed, in: onGrid) == .floating
                && Engine.seat(for: failed, in: offGrid) == .floating,
            "a window that floats by its user's choice or a write failure floats in every workspace"
        )
        check(
            Engine.seat(for: dialog, in: onGrid) == .floating
                && Engine.seat(for: dialog, in: offGrid) == .floating,
            "a window its class keeps floating floats in every workspace"
        )
        check(
            Engine.seat(for: gridOff, in: onGrid) == .column,
            "a window that floated because its grid was off is a column again on the grid"
        )
        check(
            Engine.seat(for: gridOff, in: offGrid) == .floating,
            "a window that reached another workspace whose grid is off stays a float"
        )
    }

    mutating func theGridOfAWorkspaceKeepsTheLayoutItTurnsOff() {
        let workspace = Workspace(id: 3)
        check(
            workspace.grid.isOn && workspace.grid.kept == nil,
            "a workspace starts on the grid and carries no layout to return to"
        )
        let kept = WorkspaceState(
            columns: [[11, 12], [13]],
            viewport: 40,
            focused: 13,
            displayedPage: DisplayedPage(anchorWindow: 13, columnCount: 1)
        )
        workspace.grid = .off(kept: kept)
        check(
            !workspace.grid.isOn && workspace.grid.kept == kept,
            "off, the grid carries the whole layout it returns with"
        )
    }

    mutating func aWindowThatFloatsOffTheGridIsStillAFloat() {
        let monitor = Self.isolatedDisplay(951, x: 951_000)
        let record = Self.isolatedRecord(951_001, on: monitor, space: 0)
        record.tilingMode = .gridOffFloating
        check(record.isFloating && !record.isTiled, "a window that floats off the grid is a float, not a tile")
        check(
            StatePersistence.FloatingDisposition(tilingMode: .gridOffFloating) == .gridOffFloating
                && StatePersistence.FloatingDisposition.gridOffFloating.tilingMode == .gridOffFloating,
            "the grid-off reason survives the round trip through a floating disposition"
        )
        check(
            StatePersistence.FloatingDisposition(tilingMode: .tiled) == nil,
            "a tiled window has no floating disposition"
        )
    }
}

extension SelfTest {
    private func gridFixture(
        _ id: MonitorId,
        x: Double,
        windows: [WindowId],
        focus: WindowId? = nil
    ) -> (engine: Engine, monitor: MonitorInfo, workspace: Workspace, records: [WindowRecord]) {
        let monitor = Self.isolatedDisplay(id, x: x)
        let engine = Self.engineFixture(monitors: [monitor])
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        var records: [WindowRecord] = []
        for window in windows {
            let record = Self.isolatedRecord(window, on: monitor, space: 0)
            record.offScreen = false
            engine.catalog.register(record)
            records.append(record)
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        let policy = engine.modelPolicy(on: monitor.id)
        for window in windows {
            Model.insert(&workspace.state, window, nil, policy: policy)
        }
        workspace.state.focused = focus ?? windows.first
        engine.focusedWindowID = focus ?? windows.first
        engine.relayout(monitor: monitor, animated: false)
        return (engine, monitor, workspace, records)
    }

    mutating func gridOffStopsTilingAndTheSecondPressBringsItBack() {
        let fixture = gridFixture(960, x: 960_000, windows: [960_001, 960_002, 960_003, 960_004])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let ids = fixture.records.map(\.windowID)
        let area = engine.tilingArea(for: monitor)
        let kept = workspace.state

        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "wm grid turns the grid of the workspace off"
        )
        check(!workspace.grid.isOn && workspace.grid.kept == kept, "the workspace is off and keeps the layout it returns with")
        check(
            workspace.state.columns.isEmpty && workspace.state.displayedPage == nil
                && workspace.state.pageGroups.isEmpty,
            "an off workspace lays out no column and shows no page"
        )
        check(workspace.state.focused == ids[0], "turning the grid off does not move the focus")
        check(
            engine.statusJSON().contains("\"grid\" : \"off\""),
            "status reports the grid of the workspace as off"
        )
        check(
            fixture.records.allSatisfy { $0.tilingMode == .gridOffFloating },
            "every window of the workspace now floats because the grid is off"
        )
        let snapshot = engine.snapshotForPersistence()
        check(
            StatePersistence.rejection(of: snapshot) == nil,
            "a workspace whose grid is off still saves"
        )
        check(
            snapshot.monitors.first?.workspaces.first?.floating.count == ids.count
                && snapshot.monitors.first?.workspaces.first?.floating.allSatisfy {
                    $0.disposition == .gridOffFloating
                } == true,
            "a window that floated because its grid was off saves with that reason"
        )
        check(
            snapshot.monitors.first?.workspaces.first?.keptGrid == kept,
            "the file carries the layout the workspace returns with"
        )
        check(Set(workspace.floating.keys) == Set(ids), "every window of the workspace is a float")
        check(
            kept.columns.count > engine.visibleColumns(on: monitor.id),
            "fixture: the layout has columns the page parks, so the cascade covers them too"
        )
        let size = (width: (area.width * Engine.cascadeFraction).rounded(),
                    height: (area.height * Engine.cascadeFraction).rounded())
        check(
            workspace.floating.values.allSatisfy {
                $0.width == size.width && $0.height == size.height
            },
            "every window of the workspace takes one size, 60% of the tiling area"
        )
        let top = workspace.floating[kept.focused ?? ids[0]]!
        check(
            workspace.floating.values.allSatisfy { $0.x <= top.x && $0.y <= top.y },
            "the focused window is last of the cascade, so it is on top and fully visible"
        )
        let xs = workspace.floating.values.map(\.x).sorted()
        check(
            Set(zip(xs.dropFirst(), xs).map { $0 - $1 }) == [Engine.cascadeStep],
            "the windows stair from the top-left 32 points apart, every title bar visible"
        )
        check(
            workspace.floating.values.allSatisfy {
                $0.x >= area.x && $0.y >= area.y
                    && $0.x + $0.width <= area.x + area.width
                    && $0.y + $0.height <= area.y + area.height
            },
            "every window of the cascade lands inside the tiling area"
        )

        check(
            engine.setGrid(.on, monitorID: monitor.id) == .applied,
            "the next press brings the grid back"
        )
        check(workspace.grid.isOn && workspace.grid.kept == nil, "a workspace on the grid carries no layout")
        check(
            engine.statusJSON().contains("\"grid\" : \"on\""),
            "status reports the grid of the workspace as on"
        )
        check(workspace.state == kept, "a workspace with nothing opened returns byte for byte")
        check(workspace.floating.isEmpty, "no window is left floating")
        check(
            fixture.records.allSatisfy { $0.tilingMode == .tiled },
            "every window is a column of the layout again"
        )

        let pinned = gridFixture(961, x: 961_000, windows: [961_001, 961_002])
        let pin = StaticLayoutPins()
        pinned.engine.pins.add(pin)
        pin.pin = LayoutPin(window: 961_001, solitary: true, releasedByPan: true)
        pinned.engine.relayout(monitor: pinned.monitor, animated: false)
        check(
            pinned.engine.setGrid(.off, monitorID: pinned.monitor.id) == .applied
                && pin.released == [961_001],
            "zen and maximize pins are released when the grid turns off"
        )
        check(
            pinned.engine.setGrid(.on, monitorID: pinned.monitor.id) == .applied && pin.pin == nil,
            "the pin does not come back with the grid"
        )
    }

    /// A refused frame write is one more failed write. Three in a row demote a tiled window to a
    /// write-failure float, so a cascade member must keep the reason its grid gave it.
    mutating func aWindowThatCannotBeResizedStillReturnsToItsColumn() {
        let fixture = gridFixture(972, x: 972_000, windows: [972_001, 972_002])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let area = engine.tilingArea(for: monitor)
        let kept = workspace.state
        let refused = fixture.records[1]
        ApplicationLane.of(pid: refused.pid).sync {}
        SelfTest.scriptedWriter(of: engine).write = { _, record, _ in record.windowID != refused.windowID }
        defer { engine.applier.forget(pid: refused.pid) }
        refused.writeFailures = FrameApplier.FailurePolicy.consecutiveFailureLimit - 1
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        guard let landed = workspace.floating[refused.windowID] else {
            check(false, "the window that refuses the resize keeps the cascade frame in the model")
            return
        }
        check(
            landed.width == (area.width * Engine.cascadeFraction).rounded()
                && landed.height == (area.height * Engine.cascadeFraction).rounded(),
            "the window that refuses the resize carries the cascade size in the model"
        )

        // The report of three refused writes is the limit that demotes a tiled window. Driving
        // the report here skips the three retry ladders the applier would walk first.
        for _ in 0..<FrameApplier.FailurePolicy.consecutiveFailureLimit {
            engine.applier.onWriteResults?([], [refused])
        }
        ApplicationLane.of(pid: refused.pid).sync {}
        Self.drainMainQueue()

        check(
            refused.writeFailures >= FrameApplier.FailurePolicy.consecutiveFailureLimit,
            "the refused writes reached the limit that demotes a tiled window (got \(refused.writeFailures))"
        )
        check(
            refused.tilingMode == .gridOffFloating,
            "a window that refuses the resize still floats because its grid is off (got \(refused.tilingMode))"
        )
        check(
            workspace.floating[refused.windowID] == landed
                && engine.lastApplied[refused.windowID] == landed,
            "and the cascade frame stays the one the engine writes for it"
        )

        check(
            engine.setGrid(.on, monitorID: monitor.id) == .applied,
            "the grid comes back after the refused write"
        )
        check(
            workspace.state == kept && refused.tilingMode == .tiled,
            "the window that refused the resize is a column of its layout again"
        )
    }

    mutating func aWindowOpenedWhileTheGridIsOffFloatsWhereItsAppOpenedIt() {
        let monitor = Self.isolatedDisplay(962, x: 962_000)
        let other = Self.isolatedDisplay(963, x: 963_000)
        let engine = Self.engineFixture(monitors: [monitor, other])
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let first = Self.isolatedRecord(962_001, on: monitor, space: 0)
        first.offScreen = false
        engine.catalog.register(first)
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        Model.insert(&workspace.state, first.windowID, nil, policy: engine.modelPolicy(on: monitor.id))
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )

        let arrival = Self.isolatedRecord(962_002, on: monitor, space: 0)
        arrival.offScreen = false
        arrival.frame = Box(x: monitor.frame.x + 120, y: 90, width: 300, height: 200)
        engine.catalog.register(arrival)
        engine.applyInsertion(nil, for: arrival.windowID, monitor: monitor)
        check(arrival.tilingMode == .gridOffFloating, "a window that arrives while the grid is off floats")
        check(workspace.floating[arrival.windowID] == arrival.frame, "it keeps the frame its app opened it on")
        check(
            workspace.state.columns.isEmpty,
            "no column takes it, so the layout the workspace returns with is untouched"
        )
        check(engine.lastApplied[arrival.windowID] == arrival.frame, "the engine writes it where it floats")

        let carried = Self.isolatedRecord(962_003, on: other, space: 0)
        carried.offScreen = false
        carried.frame = Box(x: other.frame.x + 200, y: 100, width: 300, height: 200)
        engine.catalog.register(carried)
        engine.applyInsertion(nil, for: carried.windowID, monitor: monitor)
        check(
            workspace.floating[carried.windowID] == Box(x: monitor.frame.x + 200, y: 100, width: 300, height: 200),
            "a window its app opened on another display floats on the display of the pointer"
        )

        let moved = Self.isolatedRecord(962_004, on: monitor, space: 0)
        moved.offScreen = false
        moved.frame = Box(x: monitor.frame.x + 300, y: 300, width: 320, height: 240)
        engine.catalog.register(moved)
        engine.applyInsertion(nil, for: moved.windowID, monitor: monitor)
        engine.lastApplied[moved.windowID] = moved.frame
        moved.frame = Box(x: monitor.frame.x + 420, y: 260, width: 400, height: 300)
        engine.saveFloatingFrame(moved)
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.lastApplied[moved.windowID] == moved.frame,
            "an app that moves its own float off the grid is left where it put it"
        )
        moved.frame = Box(x: monitor.frame.x + 460, y: 280, width: 500, height: 360)
        engine.applyUserResize(id: moved.windowID, live: false)
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.lastApplied[moved.windowID] == moved.frame,
            "the frame the user left a resize at is kept, without a write of its own"
        )
        workspace.floating[moved.windowID] = Box(x: monitor.frame.x + 1400, y: 300, width: 320, height: 240)
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.lastApplied[moved.windowID]?.x
                == monitor.frame.x + monitor.frame.width - Engine.floatingDragStrip,
            "a free window may hang past the edge of the display while a 24-point strip stays on it"
        )
    }

    /// A window whose class floats is not made a column by the grid's return, whatever reason the
    /// file stamped on it; it stays a float by its own reason.
    mutating func theGridReturnLeavesAClassFloatFloating() {
        let fixture = gridFixture(965, x: 965_000, windows: [965_001])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        check(engine.setGrid(.off, monitorID: monitor.id) == .applied, "fixture: the grid is off")
        let float = WindowRecord(
            windowID: 965_002, pid: 993_002, ownerName: "panel", title: "", classification: .floatingTracked,
            frame: Box(x: monitor.frame.x + 40, y: 120, width: 320, height: 240)
        )
        float.tilingMode = .gridOffFloating
        float.spaceID = 0
        engine.catalog.register(float)
        workspace.floating[float.windowID] = Box(x: monitor.frame.x + 40, y: 120, width: 320, height: 240)
        check(engine.setGrid(.on, monitorID: monitor.id) == .applied, "the grid comes back")
        check(workspace.state.columns == [[965_001]] && workspace.floating[float.windowID] != nil
              && float.tilingMode == TilingMode.userFloating && !float.isTiled,
              "the class float stays a float, by its own reason")
        check(engine.audit().isEmpty, "the layout audits clean")
    }

    /// Newcomers are ordered by where they sit: frames half a point apart still sort by x.
    mutating func theGridReturnOrdersHalfPointFramesByTheirPlace() {
        let fixture = gridFixture(966, x: 966_000, windows: [966_009])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        check(engine.setGrid(.off, monitorID: monitor.id) == .applied, "fixture: the grid is off")
        let ids: [WindowId] = [966_003, 966_002, 966_001]
        for (offset, id) in ids.enumerated() {
            let record = Self.isolatedRecord(id, on: monitor, space: 0)
            record.offScreen = false
            record.tilingMode = .gridOffFloating
            engine.catalog.register(record)
            workspace.floating[id] = Box(x: monitor.frame.x + 40 + Double(offset) * 0.5, y: 120, width: 320, height: 240)
        }
        check(engine.setGrid(.on, monitorID: monitor.id) == .applied, "the grid comes back")
        check(workspace.state.columns == [[966_009], [966_003], [966_002], [966_001]],
              "the newcomers become columns from left to right, whatever their numbers: \(workspace.state.columns)")
    }

    mutating func theGridReturnsWithTheNewcomersAtTheEndOfItsColumns() {
        let fixture = gridFixture(964, x: 964_000, windows: [964_001, 964_002], focus: 964_002)
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let policy = engine.modelPolicy(on: monitor.id)
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        let right = Self.isolatedRecord(964_003, on: monitor, space: 0)
        right.offScreen = false
        right.frame = Box(x: monitor.frame.x + 600, y: 80, width: 300, height: 260)
        let left = Self.isolatedRecord(964_004, on: monitor, space: 0)
        left.offScreen = false
        left.frame = Box(x: monitor.frame.x + 40, y: 120, width: 320, height: 240)
        for record in [right, left] {
            engine.catalog.register(record)
            engine.applyInsertion(nil, for: record.windowID, monitor: monitor)
        }

        check(
            engine.setGrid(.on, monitorID: monitor.id) == .applied,
            "the grid comes back with windows opened while it was off"
        )
        check(
            workspace.state.columns == [[964_001], [964_002], [964_004], [964_003]],
            "the newcomers become columns at the end, in the order they sit on the screen"
        )
        check(
            workspace.state.focused == left.windowID,
            "the focus lands on the first newcomer when the user focused none of them"
        )
        check(engine.focusedWindowID == left.windowID, "the newcomer has the keyboard focus")
        check(engine.focusReportIsVisible(left.windowID), "the page shows the newcomer")
        check(
            workspace.floating[right.windowID] == nil && workspace.floating[left.windowID] == nil
                && right.tilingMode == .tiled && left.tilingMode == .tiled,
            "a newcomer leaves the floats and becomes a column"
        )
        check(
            Model.reconcile(&workspace.state, workspace.state.columns.flatMap { $0 }, policy: policy).isEmpty,
            "the layout the grid returned with is complete and stale-free"
        )
    }

    mutating func followMouseDoesNotFocusWhileTheGridIsOff() {
        let fixture = gridFixture(965, x: 965_000, windows: [965_001, 965_002])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let second = engine.lastApplied[965_002]!
        let overSecond = Point(x: second.x + second.width / 2, y: second.y + second.height / 2)
        _ = engine.requestFocus(965_001)
        check(
            engine.focusWindow(at: overSecond) == 965_002,
            "on the grid the pointer over a window focuses it"
        )
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        _ = engine.requestFocus(965_001)
        check(
            engine.focusWindow(at: overSecond) == nil,
            "off the grid the pointer over a window does not focus it"
        )
        check(engine.focusedWindowID == 965_001, "off the grid the focus stays where the user put it")
    }

    mutating func theSidePanelKeepsItsHoverSelectionWhileTheGridIsOff() {
        let fixture = gridFixture(968, x: 968_000, windows: [968_001, 968_002])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let docked = Self.isolatedRecord(968_003, on: monitor, space: 0)
        docked.offScreen = false
        engine.catalog.register(docked)
        let dockFrame = Box(
            x: monitor.workArea.x + monitor.workArea.width - 250, y: monitor.workArea.y, width: 250,
            height: monitor.workArea.height)
        _ = Self.claimScriptedRegion(engine, 
            monitor: monitor.id, width: 250, selected: docked.windowID, windows: [docked.windowID],
            frame: dockFrame)
        engine.relayout(monitor: monitor, animated: false)
        let overDock = Point(x: dockFrame.x + dockFrame.width / 2, y: 400)
        _ = engine.requestFocus(968_001)
        check(
            engine.focusWindow(at: overDock) == nil
                && engine.focusedWindowID == docked.windowID,
            "on the grid the pointer over the side panel focuses the window the panel shows"
        )
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        _ = engine.requestFocus(968_001)
        check(
            engine.focusWindow(at: overDock) == nil
                && engine.focusedWindowID == docked.windowID,
            "while the grid is off the pointer over the side panel still focuses the window it shows"
        )
    }

    mutating func switchingIntoAnOffWorkspaceAnchorsOnOneOfItsFloats() {
        let monitor = Self.isolatedDisplay(966, x: 966_000)
        let engine = Self.engineFixture(monitors: [monitor])
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        let first = Self.isolatedRecord(966_001, on: monitor, space: 0)
        first.offScreen = false
        let second = Self.isolatedRecord(966_002, on: monitor, space: 0)
        second.offScreen = false
        for record in [first, second] { engine.catalog.register(record) }
        let home = engine.store.activeWorkspace(for: monitor.id)!
        Model.insert(&home.state, first.windowID, nil, policy: engine.modelPolicy(on: monitor.id))
        home.state.focused = first.windowID
        engine.focusedWindowID = first.windowID
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.switchWorkspace(monitorID: monitor.id, toIndex: 1) == .applied,
            "fixture: the second workspace is shown"
        )
        let away = engine.store.activeWorkspace(for: monitor.id)!
        Model.insert(&away.state, second.windowID, nil, policy: engine.modelPolicy(on: monitor.id))
        away.state.focused = second.windowID
        engine.focusedWindowID = second.windowID
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied
                && !away.grid.isOn && away.floating[second.windowID] != nil,
            "fixture: the second workspace is off and its window floats"
        )
        check(
            engine.switchWorkspace(monitorID: monitor.id, toIndex: 0) == .applied,
            "fixture: the first workspace is shown again"
        )
        away.state.focused = nil
        engine.focusedWindowID = first.windowID
        check(
            engine.switchWorkspace(monitorID: monitor.id, toIndex: 1) == .applied,
            "a workspace whose grid is off is switched into"
        )
        check(
            engine.focusedWindowID == second.windowID,
            "the member that anchored it is one of its floats, so the workspace has a focus"
        )
    }

    mutating func theGridCommandAnswersOnlyWhenItChangesTheGrid() {
        let fixture = gridFixture(970, x: 970_000, windows: [970_001, 970_002], focus: 970_002)
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let kept = workspace.state
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace turns off"
        )
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .unchanged,
            "wm grid off on a workspace that is already off changes nothing"
        )
        check(
            engine.setGrid(.on, monitorID: monitor.id) == .applied
                && engine.setGrid(.on, monitorID: monitor.id) == .unchanged,
            "wm grid on applies once and then answers unchanged"
        )
        check(workspace.state == kept, "the layout is the one it started with")
        check(
            engine.setGrid(.toggle, monitorID: monitor.id) == .applied
                && engine.setGrid(.toggle, monitorID: monitor.id) == .applied,
            "two toggles both apply"
        )
        check(
            workspace.grid.isOn && workspace.state == kept,
            "toggling twice returns the layout byte for byte"
        )
    }

    mutating func aClickSetsTheFocusWhileTheGridIsOff() {
        let fixture = gridFixture(971, x: 971_000, windows: [971_001, 971_002])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        _ = engine.setGrid(.off, monitorID: monitor.id)
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .unchanged,
            "fixture: the grid of the workspace is off, and off again changes nothing"
        )
        engine.focusedWindowID = 971_001
        workspace.state.focused = 971_001
        engine.acknowledgeFocusReport(971_002, acknowledgeWorkspace: true, reveal: false)
        check(engine.focusedWindowID == 971_002, "a click focuses the window under it while the grid is off")
        check(
            workspace.state.focused == 971_002,
            "a click's focus report still sets the focus of a workspace whose grid is off"
        )
        check(
            workspace.state.columns.isEmpty && Set(workspace.floating.keys) == [971_001, 971_002],
            "the click takes no window into a column"
        )
    }

    mutating func aWindowClosedWhileTheGridIsOffIsNotAColumnWhenTheGridComesBack() {
        let fixture = gridFixture(972, x: 972_000, windows: [972_001, 972_002, 972_003], focus: 972_002)
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        engine.windowDestroyedNow(972_002)
        check(
            workspace.grid.kept?.columns == [[972_001], [972_003]],
            "a window closed while the grid is off leaves no hole in the layout the grid returns with"
        )
        check(
            workspace.grid.kept?.focused == 972_001,
            "the kept focus moves off the window that closed"
        )
        check(
            engine.setGrid(.on, monitorID: monitor.id) == .applied,
            "the grid comes back after the close"
        )
        check(
            workspace.state.columns == [[972_001], [972_003]],
            "the window closed while the grid was off is no column when the grid comes back"
        )
        check(
            workspace.state.focused == 972_001 && workspace.floating.isEmpty,
            "the returned layout focuses a window that is there and leaves nothing floating"
        )
    }

    mutating func aGridCommandOnASuspendedDisplayIsRefused() {
        let fixture = gridFixture(973, x: 973_000, windows: [973_001])
        let engine = fixture.engine
        let monitor = fixture.monitor
        engine.suspendedDisplays = [monitor.id]
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .refusedSuspended(monitor.id),
            "a suspended display refuses the grid command"
        )
        check(fixture.workspace.grid.isOn, "the refused command changes nothing")
    }

    mutating func aGridCommandDuringAGestureChangesNothing() {
        let fixture = gridFixture(974, x: 974_000, windows: [974_001, 974_002])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let kept = workspace.state
        engine.changes.beginDrag(974_002)
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .unchanged,
            "a drag in flight refuses the grid command"
        )
        engine.changes.windowRemoved(974_002)
        engine.changes.beginResize(974_001)
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .unchanged,
            "a resize in flight refuses the grid command"
        )
        engine.changes.windowRemoved(974_001)
        check(
            workspace.grid.isOn && workspace.state == kept && workspace.floating.isEmpty,
            "a refused grid command changes no window"
        )
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "the command applies once the gesture is over"
        )
    }

    mutating func aWindowThatFloatedBeforeTheToggleKeepsItsFrameAcrossTheRoundTrip() {
        let fixture = gridFixture(975, x: 975_000, windows: [975_001, 975_002])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let kept = Self.isolatedRecord(975_003, on: monitor, space: 0)
        kept.offScreen = false
        kept.tilingMode = .userFloating
        kept.frame = Box(x: monitor.frame.x + 200, y: 120, width: 320, height: 240)
        engine.catalog.register(kept)
        workspace.floating[kept.windowID] = kept.frame
        engine.relayout(monitor: monitor, animated: false)
        let frame = workspace.floating[kept.windowID]
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        check(
            workspace.floating[kept.windowID] == frame && kept.tilingMode == .userFloating,
            "a window that floated before the toggle keeps its frame and its reason while off"
        )
        check(
            engine.setGrid(.on, monitorID: monitor.id) == .applied,
            "the grid comes back"
        )
        check(
            workspace.floating[kept.windowID] == frame && kept.tilingMode == .userFloating,
            "and it floats at the same frame after the round trip"
        )
        check(
            !workspace.state.columns.contains(where: { $0.contains(kept.windowID) }),
            "it is no column of the layout the grid returned with"
        )
    }

    /// The focus can sit on a free window when the grid turns off, so the kept layout names a
    /// window beyond its columns. The layout that comes back still focuses a column, and the
    /// keyboard focus stays on the free window because nothing asks to move it.
    mutating func aReturnedLayoutFocusesAColumnWhenAFreeWindowHeldTheFocus() {
        let fixture = gridFixture(971, x: 971_000, windows: [971_001, 971_002])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let free = Self.isolatedRecord(971_003, on: monitor, space: 0)
        free.tilingMode = .userFloating
        let frame = Box(x: monitor.frame.x + 300, y: 120, width: 320, height: 240)
        free.frame = frame
        engine.catalog.register(free)
        workspace.floating[free.windowID] = frame
        check(engine.requestFocus(free.windowID).didApply, "fixture: a free window takes the focus")
        defer { engine.focusController.cancelPendingFocus() }
        check(
            workspace.state.focused == free.windowID,
            "fixture: the workspace remembers the free window it focuses")
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace turns off with a free window in focus")
        check(
            engine.setGrid(.on, monitorID: monitor.id) == .applied,
            "the grid comes back with nothing opened meanwhile")
        check(
            workspace.state.focused == 971_001,
            "the returned layout focuses the first window of its first column, not a free window (got \(workspace.state.focused.map(String.init) ?? "nil"))"
        )
        check(
            workspace.state.columns.first?.first == 971_001
                && workspace.floating[free.windowID] == frame,
            "the free window is no column and still floats at its frame")
        check(
            engine.focusedWindowID == free.windowID,
            "the keyboard focus stays on the free window, since no newcomer asks for it")
    }

    mutating func theFreeFramesOfAnOffWorkspaceSurviveASwitchAwayAndBack() {
        let fixture = gridFixture(976, x: 976_000, windows: [976_001, 976_002])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        let hanging = Box(
            x: monitor.frame.x + monitor.frame.width - Engine.floatingDragStrip,
            y: 120, width: 400, height: 300)
        workspace.floating[976_002] = hanging
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.lastApplied[976_002] == hanging,
            "a free window hangs past the edge of the display while a 24-point strip stays on it"
        )
        let frames = workspace.floating
        check(
            engine.store.ensureWorkspace(id: 2, for: monitor.id) != nil,
            "fixture: the display has a second workspace"
        )
        check(
            engine.switchWorkspace(monitorID: monitor.id, toIndex: 1) == .applied,
            "the display shows the other workspace"
        )
        check(
            engine.switchWorkspace(monitorID: monitor.id, toIndex: 0) == .applied,
            "the display shows the off workspace again"
        )
        check(
            workspace.floating == frames,
            "the free frames of the workspace come back as they were stored"
        )
        check(
            frames.allSatisfy { engine.lastApplied[$0.key] == $0.value },
            "every free window is shown at its frame again, the one hanging past the edge too"
        )
    }

    /// A free window may hang past the tiling area while the grid is off. Shutdown pulls every
    /// parked window back on screen, and nothing is left afterwards to push a pulled-in float
    /// back out, so the frame the user left has to survive the stop.
    mutating func shutdownLeavesAFreeWindowWhereItHangsWhileTheGridIsOff() {
        let monitor = Self.isolatedDisplay(970, x: 970_000)
        let hanging = Box(
            x: monitor.frame.x + monitor.frame.width - Engine.floatingDragStrip,
            y: 120, width: 420, height: 300)
        func stopped(gridOff: Bool) -> Engine {
            let engine = Self.engineFixture(monitors: [monitor])
            let column = Self.isolatedRecord(970_001, on: monitor, space: 0)
            let free = Self.isolatedRecord(970_002, on: monitor, space: 0)
            free.tilingMode = .userFloating
            free.frame = Box(x: monitor.frame.x + 300, y: 120, width: 320, height: 240)
            for record in [column, free] { engine.catalog.register(record) }
            let workspace = engine.store.activeWorkspace(for: monitor.id)!
            Model.insert(
                &workspace.state, column.windowID, nil,
                policy: engine.modelPolicy(on: monitor.id))
            workspace.floating[free.windowID] = hanging
            workspace.state.focused = free.windowID
            engine.focusedWindowID = free.windowID
            if gridOff {
                check(
                    engine.setGrid(.off, monitorID: monitor.id) == .applied,
                    "fixture: the grid of the workspace is off")
            }
            engine.relayout(monitor: monitor, animated: false)
            engine.shutdownRestore()
            return engine
        }
        let off = stopped(gridOff: true)
        check(
            off.lastApplied[970_002] == hanging,
            "shutdown leaves a free window off the grid where it hung past the tiling area (got \(off.lastApplied[970_002] ?? Box()))"
        )
        let on = stopped(gridOff: false)
        check(
            on.lastApplied[970_002] == hanging.clamped(into: on.tilingArea(for: monitor)),
            "with the grid on, shutdown clamps a free window into the tiling area as before (got \(on.lastApplied[970_002] ?? Box()))"
        )
    }

    mutating func aToggleLeavesTheOtherWorkspaceOfTheDisplayAlone() {
        let fixture = gridFixture(977, x: 977_000, windows: [977_001])
        let engine = fixture.engine
        let monitor = fixture.monitor
        guard let other = engine.store.ensureWorkspace(id: 2, for: monitor.id) else { return }
        let neighbour = Self.isolatedRecord(977_002, on: monitor, space: 0)
        neighbour.offScreen = false
        engine.catalog.register(neighbour)
        Model.insert(
            &other.state, neighbour.windowID, nil, policy: engine.modelPolicy(on: monitor.id))
        other.state.focused = neighbour.windowID
        let state = other.state
        check(
            engine.setGrid(.toggle, monitorID: monitor.id) == .applied
                && engine.setGrid(.toggle, monitorID: monitor.id) == .applied,
            "fixture: the grid of the first workspace turns off and on"
        )
        check(
            other.grid.isOn && other.state == state && other.floating.isEmpty,
            "the other workspace of the display keeps its layout and its grid"
        )
        check(
            neighbour.tilingMode == .tiled,
            "and the window of the other workspace stays a column"
        )
    }

    mutating func theGridCommandTakesItsArgumentsThroughTheDaemon() {
        let monitor = Self.isolatedDisplay(978, x: 978_000)
        let delegate = Self.isolatedDaemon(load: ConfigLoad(), configPath: "", monitors: [monitor])
        let engine = delegate.engine
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        Self.scriptedPlatform(of: engine).pointer = { Point(x: monitor.frame.x + 500, y: 400) }
        guard let workspace = engine.store.activeWorkspace(for: monitor.id) else { return }
        workspace.state = WorkspaceState(
            columns: [[978_001]], focused: 978_001)
        check(
            delegate.perform(Ipc.Request(command: "grid", args: ["sideways"])).error
                == "grid: expected on|off|toggle",
            "grid sideways fails with the words the command accepts"
        )
        check(
            delegate.perform(Ipc.Request(command: "grid", args: ["--monitor", "99"])).error
                == "grid: display 99 is not connected; nothing changed",
            "a display that is not connected fails instead of answering unchanged"
        )
        check(
            delegate.perform(Ipc.Request(command: "grid", args: [])).ok && !workspace.grid.isOn,
            "grid alone toggles the grid of the workspace off"
        )
        check(
            delegate.perform(Ipc.Request(command: "grid", args: ["on"])).ok && workspace.grid.isOn,
            "grid on brings the layout back"
        )
        check(
            delegate.perform(
                Ipc.Request(command: "grid", args: ["off", "--monitor", "\(monitor.id)"])
            ).ok && !workspace.grid.isOn,
            "grid takes the display it is addressed to"
        )
    }

    mutating func aWindowMovedToAWorkspaceWhoseGridIsOffFloatsAtItsFrame() {
        for follow in [false, true] {
            let fixture = gridFixture(980, x: 980_000, windows: [980_001, 980_002], focus: 980_002)
            let engine = fixture.engine
            let monitor = fixture.monitor
            let source = fixture.workspace
            guard let destination = engine.store.ensureWorkspace(id: 2, for: monitor.id) else { return }
            destination.grid = .off(kept: WorkspaceState())
            let frame = engine.lastApplied[980_002]
            check(
                engine.moveNodeToWorkspace(target: .id(2), follow: follow) == .applied,
                "a window moves to a workspace whose grid is off (follow=\(follow))"
            )
            check(
                destination.floating[980_002] == frame,
                "it floats at the frame it had (follow=\(follow))"
            )
            check(
                fixture.records[1].tilingMode == .gridOffFloating,
                "it says it floats because the grid of where it landed is off (follow=\(follow))"
            )
            check(
                destination.state.columns.isEmpty && source.floating[980_002] == nil,
                "no column takes it and it is no float of the workspace it left (follow=\(follow))"
            )
            if follow {
                check(
                    engine.lastApplied[980_002] == frame,
                    "a followed window is written at the frame it arrived with"
                )
            }
        }
    }

    mutating func aWindowOpenedWhileTheGridWasOffBecomesAColumnWhenMovedToAWorkspaceWhoseGridIsOn() {
        let fixture = gridFixture(981, x: 981_000, windows: [981_001])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let source = fixture.workspace
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        let arrival = Self.isolatedRecord(981_002, on: monitor, space: 0)
        arrival.offScreen = false
        arrival.frame = Box(x: monitor.frame.x + 120, y: 90, width: 300, height: 200)
        engine.catalog.register(arrival)
        engine.applyInsertion(nil, for: arrival.windowID, monitor: monitor)
        check(
            arrival.tilingMode == .gridOffFloating && source.state.columns.isEmpty,
            "fixture: a window opened while the grid was off floats"
        )
        guard let destination = engine.store.ensureWorkspace(id: 2, for: monitor.id) else { return }
        engine.focusedWindowID = arrival.windowID
        source.state.focused = arrival.windowID
        check(
            engine.moveNodeToWorkspace(target: .id(2), follow: false) == .applied,
            "the window opened while the grid was off moves to a workspace whose grid is on"
        )
        check(
            destination.state.columns == [[arrival.windowID]],
            "it is a column of the workspace whose grid is on, as a tiled window is"
        )
        check(
            arrival.tilingMode == .tiled && destination.floating[arrival.windowID] == nil,
            "it stops floating because of a grid it left"
        )
        check(source.floating[arrival.windowID] == nil, "and is no float of the workspace it left")
    }

    /// A pinned float dragged to another place on its own display keeps its pin where it
    /// landed. (Dec 18: the pin kept the frame it had before the drag, and a display that left
    /// and came back put the window there.)
    mutating func aPinnedFloatDraggedOnItsDisplayKeepsItsPinWhereItLanded() {
        let a = Self.isolatedDisplay(982, x: 982_000)
        let engine = Self.engineFixture(monitors: [a])
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let record = Self.isolatedRecord(982_011, on: a, space: 0)
        record.offScreen = false
        record.tilingMode = .userFloating
        engine.catalog.register(record)
        let old = Box(x: a.frame.x + 100, y: 100, width: 400, height: 300)
        engine.pinnedPlacements[record.windowID] = Engine.PinnedPlacement(monitor: a.id, frame: old)
        engine.applyFrame(record.windowID, old, on: a.id)
        SelfTest.scriptedPlatform(of: engine).pointer = { Point(x: a.frame.x + 500, y: 400) }
        engine.changes.beginDrag(record.windowID)
        let landed = Box(x: a.frame.x + 480, y: 380, width: 400, height: 300)
        record.frame = landed
        engine.changes.interpretUserDrag(record.windowID)
        check(engine.pinnedPlacements[record.windowID]?.frame == landed,
              "the pin of a dragged pinned float follows it (pin \(String(describing: engine.pinnedPlacements[record.windowID]?.frame)))")
        engine.focusController.cancelPendingFocus()
    }

    /// A tile dragged with no pointer to judge the drop by goes back to its tile, as one dropped
    /// in the park corner does: the drop is lost, not the window. (Dec 18: the window stayed
    /// where it was let go, in no column.)
    mutating func aTileDroppedWithNoPointerGoesBackToItsTile() {
        let a = Self.isolatedDisplay(982, x: 982_000)
        // A move within 150 ms of the engine's own write reads as that write's echo: the engine's
        // clock runs 200 ms ahead of the lanes', so the move is past that without a wait.
        let engine = Self.isolatedEngine(
            config: Config(), monitors: [a], clock: { CFAbsoluteTimeGetCurrent() + 0.2 })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7]
        var writes: [Box] = []
        SelfTest.scriptedWriter(of: engine).write = { _, _, frame in
            writes.append(frame)
            return true
        }
        let record = Self.isolatedRecord(982_012, on: a, space: 7, createdAt: CFAbsoluteTimeGetCurrent() - 1)
        record.offScreen = false
        engine.catalog.register(record)
        let workspace = engine.store.activeWorkspace(for: a.id)!
        Model.insert(&workspace.state, record.windowID, nil, policy: engine.modelPolicy(on: a.id))
        workspace.state.focused = record.windowID
        engine.focusedWindowID = record.windowID
        engine.relayout(monitor: a, animated: false)
        Self.drain(pids: [record.pid])
        let home = engine.lastApplied[record.windowID] ?? Box()
        SelfTest.scriptedPlatform(of: engine).pointer = { nil }
        engine.changes.beginDrag(record.windowID)
        record.frame = Box(x: a.frame.x + 700, y: 500, width: 420, height: 320)
        // The drop comes with the move, or with the gesture's end right after it: under a
        // loaded machine the inbox may still hold our own write as pending, and the end decides.
        let before = writes.count
        engine.tell(.moved(record.windowID))
        engine.changes.interpretUserDrag(record.windowID)
        Self.drain(pids: [record.pid])
        check(writes.dropFirst(before).contains(home),
              "a tile dropped with no pointer is written back to its tile (writes \(writes.dropFirst(before)), home \(home))")
        engine.focusController.cancelPendingFocus()
    }

    mutating func aTiledWindowDroppedOnADisplayWhoseGridIsOffFloatsWhereItWasDropped() {
        let a = Self.isolatedDisplay(982, x: 982_000)
        let b = Self.isolatedDisplay(983, x: 983_000)
        let engine = Self.engineFixture(monitors: [a, b])
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let record = Self.isolatedRecord(982_001, on: a, space: 0)
        record.offScreen = false
        engine.catalog.register(record)
        let source = engine.store.activeWorkspace(for: a.id)!
        Model.insert(&source.state, record.windowID, nil, policy: engine.modelPolicy(on: a.id))
        source.state.focused = record.windowID
        engine.focusedWindowID = record.windowID
        engine.relayout(monitor: a, animated: false)
        let destination = engine.store.activeWorkspace(for: b.id)!
        destination.grid = .off(kept: WorkspaceState())
        Self.scriptedPlatform(of: engine).pointer = { Point(x: b.frame.x + 300, y: 300) }
        engine.changes.beginDrag(record.windowID)
        record.frame = Box(x: b.frame.x + 240, y: 180, width: 420, height: 320)
        engine.changes.interpretUserDrag(record.windowID)
        check(
            destination.floating[record.windowID] == record.frame,
            "a tiled window dropped on a display whose grid is off floats where it was dropped"
        )
        check(
            record.tilingMode == .gridOffFloating && destination.state.columns.isEmpty,
            "the display it landed on says why it floats and takes no column"
        )
        check(
            source.state.columns.isEmpty && source.floating[record.windowID] == nil,
            "it leaves no column and no float behind on the display it came from"
        )
    }

    mutating func aFreeWindowDroppedOnADisplayWhoseGridIsOnBecomesAColumn() {
        let a = Self.isolatedDisplay(984, x: 984_000)
        let b = Self.isolatedDisplay(985, x: 985_000)
        let engine = Self.engineFixture(monitors: [a, b])
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let source = engine.store.activeWorkspace(for: a.id)!
        let record = Self.isolatedRecord(984_001, on: a, space: 0)
        record.offScreen = false
        record.frame = Box(x: a.frame.x + 200, y: 120, width: 360, height: 280)
        engine.catalog.register(record)
        source.grid = .off(kept: WorkspaceState())
        engine.catalog.records[record.windowID]?.tilingMode = .gridOffFloating
        source.floating[record.windowID] = record.frame
        source.state.focused = record.windowID
        engine.focusedWindowID = record.windowID
        engine.relayout(monitor: a, animated: false)
        guard let destination = engine.store.activeWorkspace(for: b.id) else { return }
        check(destination.grid.isOn, "fixture: the display the window is dropped on is on the grid")
        Self.scriptedPlatform(of: engine).pointer = { Point(x: b.frame.x + 300, y: 300) }
        engine.changes.beginDrag(record.windowID)
        record.frame = Box(x: b.frame.x + 260, y: 160, width: 360, height: 280)
        engine.changes.interpretUserDrag(record.windowID)
        check(
            destination.state.columns == [[record.windowID]],
            "a window that floated because its grid was off becomes a column on the grid"
        )
        check(
            record.tilingMode == .tiled && destination.floating[record.windowID] == nil,
            "it stops floating because of the grid it reached"
        )
        check(
            source.floating[record.windowID] == nil && source.grid.kept?.columns.isEmpty == true,
            "it is no float of the workspace it left"
        )
    }

    mutating func aFreeWindowDroppedInsideItsOwnWorkspaceStaysFree() {
        let monitor = Self.isolatedDisplay(986, x: 986_000)
        let engine = Self.engineFixture(monitors: [monitor])
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let record = Self.isolatedRecord(986_001, on: monitor, space: 0)
        record.offScreen = false
        record.frame = Box(x: monitor.frame.x + 120, y: 90, width: 300, height: 200)
        engine.catalog.register(record)
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.grid = .off(kept: WorkspaceState())
        record.tilingMode = .gridOffFloating
        workspace.floating[record.windowID] = record.frame
        workspace.state.focused = record.windowID
        engine.focusedWindowID = record.windowID
        engine.relayout(monitor: monitor, animated: false)
        Self.scriptedPlatform(of: engine).pointer = { Point(x: monitor.frame.x + 400, y: 400) }
        engine.changes.beginDrag(record.windowID)
        let dragged = Box(x: monitor.frame.x + 460, y: 240, width: 300, height: 200)
        record.frame = dragged
        engine.changes.interpretUserDrag(record.windowID)
        check(
            workspace.floating[record.windowID] == dragged && engine.lastApplied[record.windowID] == dragged,
            "a free window dropped inside its own workspace stays at the frame the user left"
        )
        check(
            workspace.state.columns.isEmpty && record.tilingMode == .gridOffFloating,
            "it never joins a column and stays a free window of the off grid"
        )
    }

    mutating func aWindowDroppedFromTheOverviewOntoAFreeWorkspaceFloats() {
        let monitor = Self.isolatedDisplay(987, x: 987_000)
        let engine = Self.engineFixture(monitors: [monitor])
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let record = Self.isolatedRecord(987_001, on: monitor, space: 0)
        record.offScreen = false
        engine.catalog.register(record)
        let source = engine.store.activeWorkspace(for: monitor.id)!
        Model.insert(&source.state, record.windowID, nil, policy: engine.modelPolicy(on: monitor.id))
        source.state.focused = record.windowID
        engine.focusedWindowID = record.windowID
        engine.relayout(monitor: monitor, animated: false)
        guard let destination = engine.store.ensureWorkspace(id: 2, for: monitor.id) else { return }
        destination.grid = .off(kept: WorkspaceState())
        let area = engine.tilingArea(for: monitor)
        check(
            engine.overviewDrop(
                id: record.windowID,
                into: WorkspaceAddress(monitor: monitor.id, workspaceID: 2),
                contentPoint: Point(x: 100, y: 100)
            ),
            "a window is dropped from the overview onto a workspace whose grid is off"
        )
        guard let frame = destination.floating[record.windowID] else {
            check(false, "the window it dropped is a float of the workspace it landed on")
            return
        }
        check(
            frame.x == area.x + 100 - Engine.floatingDropAnchor.x
                && frame.y == area.y + 100 - Engine.floatingDropAnchor.y,
            "it floats where the drop put it"
        )
        check(
            record.tilingMode == .gridOffFloating && destination.state.columns.isEmpty,
            "the off workspace says why it floats and takes no column"
        )
        check(
            source.state.columns.isEmpty && source.floating[record.windowID] == nil,
            "it leaves no column and no float behind"
        )
    }

    mutating func anOrphanRecoveredIntoAFreeWorkspaceFloatsAtItsOwnFrame() {
        let monitor = Self.isolatedDisplay(988, x: 988_000)
        let engine = Self.engineFixture(monitors: [monitor])
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let record = Self.isolatedRecord(988_001, on: monitor, space: 0)
        record.frame = Box(x: monitor.frame.x + 140, y: 120, width: 340, height: 260)
        engine.catalog.register(record)
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.grid = .off(kept: WorkspaceState())
        check(
            engine.recoverUnassignedWindows().contains(monitor.id),
            "reconcile recovery finds an orphan of a display whose grid is off"
        )
        check(
            workspace.floating[record.windowID] == record.frame,
            "an orphan recovered into a workspace whose grid is off floats at its own frame"
        )
        check(
            record.tilingMode == .gridOffFloating && workspace.state.columns.isEmpty,
            "no reconstructed column is built for an off workspace"
        )

        let grounded = Self.isolatedDisplay(989, x: 989_000)
        let onGrid = Self.engineFixture(monitors: [grounded])
        SelfTest.scriptedWriter(of: onGrid).write = { _, _, _ in true }
        let gridOffRecord = Self.isolatedRecord(989_001, on: grounded, space: 0)
        gridOffRecord.tilingMode = .gridOffFloating
        onGrid.catalog.register(gridOffRecord)
        _ = onGrid.recoverUnassignedWindows()
        let target = onGrid.store.activeWorkspace(for: grounded.id)!
        check(
            target.state.columns == [[gridOffRecord.windowID]] && gridOffRecord.tilingMode == .tiled,
            "an orphan that floated off a grid becomes a column on a workspace whose grid is on"
        )
    }

    mutating func aWindowMovedOutOfAFreeWorkspaceLeavesNoHoleInItsKeptLayout() {
        let fixture = gridFixture(990, x: 990_000, windows: [990_001, 990_002], focus: 990_002)
        let engine = fixture.engine
        let monitor = fixture.monitor
        let source = fixture.workspace
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        guard let destination = engine.store.ensureWorkspace(id: 2, for: monitor.id) else { return }
        check(
            engine.moveNodeToWorkspace(target: .id(2), follow: false) == .applied,
            "the focused window moves out of a workspace whose grid is off"
        )
        check(
            source.grid.kept?.columns == [[990_001]],
            "the kept layout of the workspace it left has no hole where it was"
        )
        check(
            source.grid.kept?.focused != 990_002 && source.floating[990_002] == nil,
            "and the layout it would return with does not focus or hold the window that left"
        )
        check(
            destination.state.columns == [[990_002]],
            "the window is a column of the grid-on workspace it reached"
        )
    }
}

extension SelfTest {
    /// An engine a restart starts from: no native Space, so the file's monitor is matched by id.
    private func gridRestartEngine(_ monitor: MonitorInfo) -> Engine {
        let engine = Self.engineFixture(monitors: [monitor])
        Self.scriptedPlatform(of: engine).session = nil
        engine.activeSpaceID = nil
        engine.spaceOfDisplay = [:]
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        return engine
    }

    private func gridRestartScan(
        _ ids: [WindowId],
        records: [WindowRecord]
    ) -> (Set<WindowId>, Set<WindowId>) -> CatalogScan {
        { known, _ in
            CatalogScan(
                knownAtScanStart: known,
                seen: Set(ids),
                frameUpdates: [:],
                discovered: records,
                observedAt: CFAbsoluteTimeGetCurrent(),
                offScreen: [],
                listed: Set(ids)
            )
        }
    }

    private func gridOffRestartFixture(
        _ id: MonitorId,
        x: Double,
        windows: [WindowId]
    ) -> (
        monitor: MonitorInfo, kept: WorkspaceState, frames: [WindowId: Box],
        snapshot: StatePersistence.Snapshot, records: [WindowRecord]
    )? {
        let monitor = Self.isolatedDisplay(id, x: x)
        let before = gridRestartEngine(monitor)
        let records = windows.map { Self.isolatedRecord($0, on: monitor, space: 0) }
        for record in records { before.catalog.register(record) }
        let workspace = before.store.activeWorkspace(for: monitor.id)!
        Model.insert(&workspace.state, windows[0], nil, policy: before.modelPolicy(on: monitor.id))
        for window in windows.dropFirst() {
            Model.insert(&workspace.state, window, nil, policy: before.modelPolicy(on: monitor.id))
        }
        workspace.state.focused = windows[windows.count / 2]
        before.focusedWindowID = windows[windows.count / 2]
        before.relayout(monitor: monitor, animated: false)
        let kept = workspace.state
        guard before.setGrid(.off, monitorID: monitor.id) == .applied else { return nil }
        let hanging = Box(
            x: monitor.frame.x + monitor.frame.width - Engine.floatingDragStrip,
            y: 120, width: 420, height: 300)
        workspace.floating[windows[windows.count - 1]] = hanging
        before.relayout(monitor: monitor, animated: false)
        return (monitor, kept, workspace.floating, before.snapshotForPersistence(), records)
    }

    mutating func theGridModeItsLayoutAndTheFreeFramesSurviveARestart() {
        let ids: [WindowId] = [992_001, 992_002, 992_003, 992_004]
        guard
            let fixture = gridOffRestartFixture(992, x: 992_000, windows: ids),
            let savedWorkspace = fixture.snapshot.monitors.first?.workspaces.first
        else {
            check(false, "fixture: a workspace whose grid is off produces a snapshot")
            return
        }
        check(
            savedWorkspace.id == 1 && savedWorkspace.keptGrid == fixture.kept,
            "the file carries the layout and its order that the grid turned off"
        )
        check(
            savedWorkspace.floating.count == ids.count
                && savedWorkspace.floating.allSatisfy { $0.disposition == .gridOffFloating },
            "every free window saves with the reason it floats"
        )
        check(
            fixture.snapshot.monitors.first?.activeWorkspaceID == 1,
            "the off workspace is the active one in the file"
        )
        let path = NSTemporaryDirectory() + "wm-grid-restart-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        check(StatePersistence.save(fixture.snapshot, to: path), "the off workspace lands in state.json")
        guard let loaded = StatePersistence.load(from: path) else {
            check(false, "state.json with a kept layout decodes")
            return
        }
        check(
            loaded.monitors.first?.workspaces.first?.keptGrid == fixture.kept,
            "state.json keeps the layout byte for byte across the file boundary"
        )
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        check(
            text.contains("\"keptGrid\"") && text.contains("\"gridOffFloating\""),
            "state.json writes the kept layout and the reason a window floats in words"
        )

        let monitor = Self.isolatedDisplay(992, x: 992_000)
        let after = gridRestartEngine(monitor)
        let fresh = ids.map { Self.isolatedRecord($0, on: monitor, space: 0) }
        SelfTest.scriptedPlatform(of: after).readScan = gridRestartScan(ids, records: fresh)
        check(after.restore(from: loaded), "a daemon restart restores the workspace whose grid was off")
        guard let workspace = after.store.activeWorkspace(for: monitor.id) else { return }
        check(
            !workspace.grid.isOn && workspace.grid.kept == fixture.kept,
            "the workspace comes back off the grid with the layout it returns with"
        )
        check(
            Set(workspace.floating.keys) == Set(ids),
            "every free window comes back to the workspace"
        )
        check(
            workspace.floating[ids[3]] == fixture.frames[ids[3]],
            "the free frame that hung past the display edge comes back as it was stored"
        )
        check(
            fresh.allSatisfy { $0.tilingMode == .gridOffFloating },
            "every restored window says it floats because the grid is off"
        )
        check(workspace.state.columns.isEmpty, "an off workspace restores with no live column")
        check(
            after.lastApplied[ids[3]] == fixture.frames[ids[3]],
            "the hanging frame is written back to the window after the restart"
        )
        check(
            after.statusJSON().contains("\"grid\" : \"off\""),
            "status reports the restored workspace as off the grid"
        )

        check(after.setGrid(.on, monitorID: monitor.id) == .applied, "the first press after the restart brings the grid back")
        check(
            workspace.state == fixture.kept,
            "the layout, its order and its focus come back byte for byte"
        )
        check(workspace.floating.isEmpty && fresh.allSatisfy { $0.tilingMode == .tiled },
              "no window is left floating and every window is a column again")
    }

    mutating func anOffWorkspaceParkedWithItsSpaceComesBackOffTheGrid() {
        let monitor = Self.isolatedDisplay(995, x: 995_000)
        let engine = Self.engineFixture(monitors: [monitor])
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let first = Self.isolatedRecord(995_001, on: monitor, space: 7)
        let second = Self.isolatedRecord(995_002, on: monitor, space: 7)
        first.offScreen = false
        second.offScreen = false
        for record in [first, second] { engine.catalog.register(record) }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        for record in [first, second] {
            Model.insert(
                &workspace.state, record.windowID, nil,
                policy: engine.modelPolicy(on: monitor.id))
        }
        workspace.state.focused = second.windowID
        engine.focusedWindowID = second.windowID
        engine.relayout(monitor: monitor, animated: false)
        let kept = workspace.state
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        let frames = workspace.floating
        let parked = engine.snapshotSpaceContext(for: monitor.id)
        engine.store.installContext(nil, for: monitor.id)
        engine.installSpaceContext(parked, for: monitor.id)
        guard let restored = engine.store.activeWorkspace(for: monitor.id) else { return }
        check(restored === workspace, "the parked workspace itself comes back")
        check(
            !restored.grid.isOn && restored.grid.kept == kept,
            "a workspace parked with its Space comes back off the grid with its kept layout"
        )
        check(
            restored.floating == frames,
            "and with the free frames it was parked with"
        )
        check(
            engine.catalog.records[second.windowID]?.tilingMode == .gridOffFloating,
            "its windows still say they float because the grid is off"
        )
    }

    mutating func aWindowThatDiedWhileTheGridWasOffLeavesTheKeptLayout() {
        let ids: [WindowId] = [992_101, 992_102, 992_103, 992_104]
        guard
            let fixture = gridOffRestartFixture(993, x: 993_000, windows: ids),
            let saved = fixture.snapshot.monitors.first?.workspaces.first
        else {
            check(false, "fixture: a workspace whose grid is off produces a snapshot")
            return
        }
        let live: [WindowId] = [ids[0], ids[2], ids[3]]
        let trimmed = StatePersistence.liveFiltered(fixture.snapshot, liveIds: Set(live))
        check(
            trimmed.monitors.first?.workspaces.first?.keptGrid?.columns
                == [[ids[0]], [ids[2]], [ids[3]]],
            "live filtering drops a dead window from the kept columns as it does from the live ones"
        )
        check(
            trimmed.monitors.first?.workspaces.first?.keptGrid?.focused == ids[2]
                && StatePersistence.isValid(trimmed),
            "the kept layout still focuses a window it holds"
        )

        let monitor = Self.isolatedDisplay(993, x: 993_000)
        let after = gridRestartEngine(monitor)
        let fresh = live.map { Self.isolatedRecord($0, on: monitor, space: 0) }
        SelfTest.scriptedPlatform(of: after).readScan = gridRestartScan(live, records: fresh)
        check(after.restore(from: fixture.snapshot), "a restart whose file names a window that died restores")
        guard let workspace = after.store.activeWorkspace(for: monitor.id) else { return }
        check(
            workspace.grid.kept?.columns == [[ids[0]], [ids[2]], [ids[3]]],
            "the window that died while the grid was off leaves the kept columns no hole"
        )
        check(
            workspace.floating[ids[1]] == nil && Set(workspace.floating.keys) == Set(live),
            "and it is no free window of the workspace"
        )
        check(
            !workspace.grid.isOn && saved.keptGrid != nil,
            "the workspace still comes back off the grid"
        )
        check(after.setGrid(.on, monitorID: monitor.id) == .applied, "the grid comes back after the death")
        check(
            workspace.state.columns == [[ids[0]], [ids[2]], [ids[3]]] && workspace.floating.isEmpty,
            "the returned layout is complete and holds only windows that are there"
        )
    }

    /// A restart asks the file for a workspace whose grid is off, and the windows the file
    /// floats are not in the catalog until the Accessibility API hands their records over. The
    /// grid comes back while one of them still waits, so its reason for floating has to come
    /// from the file too.
    mutating func theGridComesBackWhileASavedFreeWindowIsNotCataloguedYet() {
        let monitor = Self.isolatedDisplay(998, x: 998_000)
        let before = gridRestartEngine(monitor)
        let kept = Self.isolatedRecord(998_901, on: monitor, space: 0)
        kept.offScreen = false
        before.catalog.register(kept)
        let workspace = before.store.activeWorkspace(for: monitor.id)!
        Model.insert(&workspace.state, kept.windowID, nil, policy: before.modelPolicy(on: monitor.id))
        workspace.state.focused = kept.windowID
        before.focusedWindowID = kept.windowID
        before.relayout(monitor: monitor, animated: false)
        let layout = workspace.state
        check(
            before.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the workspace is off the grid with one column waiting to return"
        )
        let free = Self.isolatedRecord(998_902, on: monitor, space: 0)
        free.offScreen = false
        free.frame = Box(x: monitor.frame.x + 520, y: 140, width: 320, height: 240)
        before.catalog.register(free)
        before.applyInsertion(nil, for: free.windowID, monitor: monitor)
        let snapshot = before.snapshotForPersistence()
        guard
            let saved = snapshot.monitors.first?.workspaces.first,
            let savedFree = saved.floating.first(where: { $0.id == free.windowID }),
            saved.keptGrid == layout
        else {
            check(false, "fixture: the file floats the window that arrived while the grid was off")
            return
        }
        check(
            savedFree.disposition == .gridOffFloating
                && StatePersistence.rejection(of: snapshot) == nil,
            "fixture: the file names the grid as the reason that window floats"
        )

        let after = gridRestartEngine(monitor)
        SelfTest.scriptedPlatform(of: after).readScan = gridRestartScan(
            [kept.windowID, free.windowID],
            records: [Self.isolatedRecord(kept.windowID, on: monitor, space: 0)])
        check(
            after.restore(from: snapshot),
            "a restart restores the off workspace while one of its windows has no record"
        )
        guard let restored = after.store.activeWorkspace(for: monitor.id) else { return }
        check(
            after.catalog.records[free.windowID] == nil
                && after.deferred.tilingModeRestores[free.windowID] == .gridOffFloating,
            "fixture: the window the file floats waits for a record, with the file's reason"
        )

        check(
            after.setGrid(.on, monitorID: monitor.id) == .applied,
            "the grid comes back before that window's record has arrived"
        )
        check(
            restored.grid.isOn && restored.state.columns == layout.columns + [[free.windowID]],
            "the window is a column of the layout that came back"
        )
        check(
            restored.floating.isEmpty
                && after.deferred.tilingModeRestores[free.windowID] == nil
                && after.deferred.floatingRestores[free.windowID] == nil,
            "nothing waits to float it once its record arrives"
        )
        check(
            StatePersistence.rejection(of: after.snapshotForPersistence()) == nil,
            "the snapshot the returned grid writes is accepted"
        )
        check(after.audit().isEmpty, "the returned layout audits clean before the record arrives")

        let late = Self.isolatedRecord(free.windowID, on: monitor, space: 0)
        late.offScreen = false
        SelfTest.scriptedPlatform(of: after).readScan = gridRestartScan(
            [kept.windowID, free.windowID], records: [late])
        after.fullReconcile()
        check(
            after.catalog.records[free.windowID]?.tilingMode == .tiled,
            "the record that arrives late is a column"
        )
        check(after.audit().isEmpty, "and the engine audits clean once it is there")

        check(
            after.setGrid(.off, monitorID: monitor.id) == .applied,
            "a second toggle still turns the grid off"
        )
        check(
            after.setGrid(.on, monitorID: monitor.id) == .applied && after.audit().isEmpty,
            "and on again, with the late record a column and no finding"
        )
    }

    /// The mirror: a layout restored from a file carries a column whose record has not arrived,
    /// and the grid turns off before it does. The file the workspace then saves has to place the
    /// window it cannot name yet, or the window leaves the state.
    mutating func theGridTurnsOffWhileAColumnWindowIsNotCataloguedYet() {
        let monitor = Self.isolatedDisplay(997, x: 997_000)
        let before = gridRestartEngine(monitor)
        let first = Self.isolatedRecord(997_911, on: monitor, space: 0)
        let second = Self.isolatedRecord(997_912, on: monitor, space: 0)
        first.offScreen = false
        second.offScreen = false
        for record in [first, second] { before.catalog.register(record) }
        let workspace = before.store.activeWorkspace(for: monitor.id)!
        for record in [first, second] {
            Model.insert(
                &workspace.state, record.windowID, nil, policy: before.modelPolicy(on: monitor.id))
        }
        workspace.state.focused = first.windowID
        before.focusedWindowID = first.windowID
        before.relayout(monitor: monitor, animated: false)
        let columns = workspace.state.columns
        let snapshot = before.snapshotForPersistence()
        check(
            columns == [[first.windowID], [second.windowID]]
                && StatePersistence.rejection(of: snapshot) == nil,
            "fixture: the file lays out two columns"
        )

        let after = gridRestartEngine(monitor)
        SelfTest.scriptedPlatform(of: after).readScan = gridRestartScan(
            [first.windowID, second.windowID],
            records: [Self.isolatedRecord(first.windowID, on: monitor, space: 0)])
        check(
            after.restore(from: snapshot),
            "a restart restores the layout while one of its columns has no record"
        )
        guard let restored = after.store.activeWorkspace(for: monitor.id) else { return }
        check(
            restored.state.columns == columns && after.catalog.records[second.windowID] == nil,
            "fixture: the layout comes back with both columns and one record still missing"
        )

        check(
            after.setGrid(.off, monitorID: monitor.id) == .applied,
            "the grid turns off before that column's record has arrived"
        )
        guard let landed = restored.floating[second.windowID] else {
            check(false, "the column without a record becomes a free window")
            return
        }
        let saved = after.snapshotForPersistence()
        check(
            StatePersistence.rejection(of: saved) == nil,
            "the workspace saves while one of its free windows has no record"
        )
        let placement = saved.monitors.first?.workspaces.first?.floating.first {
            $0.id == second.windowID
        }
        check(
            placement?.disposition == .gridOffFloating && placement?.frame == landed,
            "the file places that window where it landed, and floats it for the grid's reason"
        )
        check(
            saved.monitors.first?.workspaces.first?.keptGrid?.columns == columns,
            "and keeps its column in the layout the grid returns with"
        )

        let late = Self.isolatedRecord(second.windowID, on: monitor, space: 0)
        late.offScreen = false
        SelfTest.scriptedPlatform(of: after).readScan = gridRestartScan([first.windowID, second.windowID], records: [late])
        after.fullReconcile()
        check(
            after.catalog.records[second.windowID]?.tilingMode == .gridOffFloating,
            "the record that arrives late floats because the grid is off"
        )
        check(after.audit().isEmpty, "and the engine audits clean once it is there")

        check(
            after.setGrid(.on, monitorID: monitor.id) == .applied,
            "a second toggle brings the grid back"
        )
        check(
            restored.floating.isEmpty && restored.state.columns == columns && after.audit().isEmpty,
            "the layout returns with both columns and no finding"
        )
    }

    /// `opt+f` on a free window fills the tiling area, and the other free windows keep the
    /// frames the workspace holds for them. The pin ends and the window comes back.
    mutating func maximizeFillsAFreeWindowWhileTheGridIsOff() {
        let fixture = gridFixture(978, x: 978_000, windows: [978_001, 978_002, 978_003])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let ids = fixture.records.map(\.windowID)
        let area = engine.tilingArea(for: monitor)
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        let free = workspace.floating
        check(free.count == ids.count, "fixture: every window of the workspace is a free window")
        let pins = StaticLayoutPins()
        engine.pins.add(pins)
        pins.fillsArea = true
        pins.pin = LayoutPin(window: ids[1], solitary: false, releasedByPan: false)
        engine.relayout(monitor: monitor, animated: false)

        check(
            engine.lastApplied[ids[1]] == area,
            "a maximized free window is written at the tiling area"
        )
        check(
            engine.lastApplied[ids[0]] == free[ids[0]] && engine.lastApplied[ids[2]] == free[ids[2]],
            "the other free windows are written at the frames the workspace holds for them"
        )
        check(
            workspace.floating[ids[1]] == free[ids[1]],
            "the pinned window keeps the free frame it returns to"
        )
        check(engine.audit().isEmpty, "a pin on a free window of an off workspace is no finding")

        pins.pin = nil
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.lastApplied[ids[1]] == free[ids[1]],
            "when the pin ends the window is written at its free frame again"
        )
        check(
            engine.lastApplied[ids[0]] == free[ids[0]] && engine.lastApplied[ids[2]] == free[ids[2]],
            "and the other free windows stay where they were"
        )
        check(engine.audit().isEmpty, "the audit is clean once the pin ends")
    }

    /// `opt+z` on a free window centres it alone and parks the others, and the second press
    /// writes every free frame back.
    mutating func zenCentresAFreeWindowAndParksTheOthersWhileTheGridIsOff() {
        let fixture = gridFixture(978, x: 979_000, windows: [978_004, 978_005, 978_006])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let ids = fixture.records.map(\.windowID)
        let area = engine.tilingArea(for: monitor)
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        let free = workspace.floating
        check(free.count == ids.count, "fixture: every window of the workspace is a free window")
        let pins = StaticLayoutPins()
        engine.pins.add(pins)
        pins.centeredFraction = 0.6
        pins.pin = LayoutPin(window: ids[1], solitary: true, releasedByPan: true)
        engine.relayout(monitor: monitor, animated: false)

        let width = (area.width * 0.6).rounded()
        let centred = Box(
            x: (area.x + (area.width - width) / 2).rounded(),
            y: area.y.rounded(),
            width: width,
            height: area.height.rounded()
        )
        check(
            engine.lastApplied[ids[1]] == centred,
            "a free window held alone by a solitary pin is written at the centred box"
        )
        let others = [ids[0], ids[2]].compactMap { engine.lastApplied[$0] }
        check(
            others.count == 2 && others.allSatisfy { engine.parker.isParked($0, monitors: [monitor]) },
            "the other free windows are parked off the display"
        )
        check(engine.audit().isEmpty, "a solitary pin on a free window of an off workspace is no finding")

        pins.pin = nil
        engine.relayout(monitor: monitor, animated: false)
        check(
            ids.allSatisfy { engine.lastApplied[$0] == free[$0] },
            "when the pin ends every free window is written at its free frame again"
        )
        check(engine.audit().isEmpty, "the audit is clean once the solitary pin ends")
    }

    /// A window opened while a free window is held alone is an ordinary free arrival: it lands
    /// at the frame its app opened it on, and the window the pin holds keeps its box.
    mutating func aWindowOpenedWhileZenHoldsAFreeWindowLandsWhereItsAppOpenedIt() {
        let fixture = gridFixture(978, x: 966_000, windows: [978_007, 978_008])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let ids = fixture.records.map(\.windowID)
        let area = engine.tilingArea(for: monitor)
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        let pins = StaticLayoutPins()
        engine.pins.add(pins)
        pins.centeredFraction = 0.6
        pins.pin = LayoutPin(window: ids[0], solitary: true, releasedByPan: true)
        engine.relayout(monitor: monitor, animated: false)
        let width = (area.width * 0.6).rounded()
        let centred = Box(
            x: (area.x + (area.width - width) / 2).rounded(),
            y: area.y.rounded(),
            width: width,
            height: area.height.rounded()
        )
        check(
            engine.layoutPin(monitor: monitor.id, workspaceIndex: 0)?.window == ids[0],
            "fixture: the solitary pin holds a free window"
        )

        let arrival = Self.isolatedRecord(978_009, on: monitor, space: 0)
        arrival.offScreen = false
        arrival.frame = Box(x: monitor.frame.x + 120, y: 90, width: 300, height: 200)
        engine.catalog.register(arrival)
        engine.applyInsertion(nil, for: arrival.windowID, monitor: monitor)

        check(
            arrival.tilingMode == .gridOffFloating,
            "a window that arrives while a free window is held alone floats"
        )
        check(
            workspace.floating[arrival.windowID] == arrival.frame,
            "it lands at the frame its app opened it on"
        )
        check(
            engine.lastApplied[arrival.windowID] == arrival.frame
                && arrival.frame.overlaps(monitor.frame),
            "and the engine writes it there, on the display where its app showed it"
        )
        check(
            engine.lastApplied[ids[0]] == centred,
            "the window the pin holds keeps the centred box the arrival did not touch"
        )
        check(
            engine.lastApplied[ids[1]].map { engine.parker.isParked($0, monitors: [monitor]) } == true,
            "and the free window it parks stays parked"
        )
        check(engine.audit().isEmpty, "the arrival leaves the audit clean")
    }

    /// `wm grid on` ends the pin of a free window before it brings the columns back, so the
    /// layout returns as it was and no pin outlives the mode that let it name a float.
    mutating func theGridReturnReleasesThePinsOfFreeWindows() {
        let fixture = gridFixture(978, x: 967_000, windows: [978_010, 978_011, 978_012])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let ids = fixture.records.map(\.windowID)
        let kept = workspace.state
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        let pins = StaticLayoutPins()
        engine.pins.add(pins)
        pins.centeredFraction = 0.6
        pins.pin = LayoutPin(window: ids[1], solitary: true, releasedByPan: true)
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.layoutPin(monitor: monitor.id, workspaceIndex: 0)?.window == ids[1],
            "fixture: the solitary pin holds a free window"
        )

        check(
            engine.setGrid(.on, monitorID: monitor.id) == .applied,
            "wm grid on brings the layout back"
        )
        check(workspace.state == kept, "the layout comes back byte for byte")
        check(
            pins.pin == nil && pins.released == [ids[1]],
            "the return releases the pin of the free window"
        )
        check(
            engine.layoutPin(monitor: monitor.id, workspaceIndex: 0) == nil,
            "no pin is left on the workspace"
        )
        check(workspace.floating.isEmpty, "no window is left floating")
        check(
            fixture.records.allSatisfy { $0.tilingMode == .tiled },
            "every window is a column of the returned layout"
        )
        check(engine.audit().isEmpty, "the audit is clean after the return")
    }

    /// A workspace switch parks the free windows of the workspace. The frame the pinned one
    /// returns to stays the free frame it had, not the frame the pin wrote for it.
    mutating func aFreeWindowKeepsItsFreeFrameAcrossASwitchWhileZenHoldsIt() {
        let fixture = gridFixture(978, x: 983_000, windows: [978_018, 978_019])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let ids = fixture.records.map(\.windowID)
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        let free = workspace.floating
        let pins = StaticLayoutPins()
        engine.pins.add(pins)
        pins.centeredFraction = 0.6
        pins.pin = LayoutPin(window: ids[0], solitary: true, releasedByPan: true)
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.store.ensureWorkspace(id: 2, for: monitor.id) != nil,
            "fixture: the display has a second workspace"
        )
        check(
            engine.switchWorkspace(monitorID: monitor.id, toIndex: 1) == .applied,
            "the display shows the other workspace"
        )
        check(
            engine.switchWorkspace(monitorID: monitor.id, toIndex: 0) == .applied,
            "the display shows the off workspace again"
        )
        check(
            workspace.floating == free,
            "the free frame of the pinned window is the one the workspace kept, not the pin's"
        )

        pins.pin = nil
        engine.relayout(monitor: monitor, animated: false)
        check(
            ids.allSatisfy { engine.lastApplied[$0] == free[$0] },
            "when the pin ends every free window is written at the frame the workspace kept"
        )
    }

    /// An app that activates a parked free window gets the same answer a parked column gets:
    /// the report alone does not take the focus, and a selection of it becomes the held window.
    mutating func anAppThatActivatesAParkedFreeWindowMakesItTheCentredWindow() {
        let fixture = gridFixture(978, x: 969_000, windows: [978_013, 978_014, 978_015])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let ids = fixture.records.map(\.windowID)
        let area = engine.tilingArea(for: monitor)
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        let pins = StaticLayoutPins()
        engine.pins.add(pins)
        pins.centeredFraction = 0.6
        pins.pin = LayoutPin(window: ids[0], solitary: true, releasedByPan: true)
        engine.relayout(monitor: monitor, animated: false)
        let parked = ids[2]
        check(
            engine.lastApplied[parked].map { engine.parker.isParked($0, monitors: [monitor]) } == true,
            "fixture: the third free window is parked"
        )

        engine.acknowledgeFocusReport(parked, acknowledgeWorkspace: true, reveal: false)
        check(
            engine.focusedWindowID == ids[0],
            "a focus report alone leaves the focus on the window the pin holds"
        )

        engine.focusArbiter.noteUserInteraction(selection: .window(parked))
        engine.acknowledgeFocusReport(parked, acknowledgeWorkspace: true, reveal: false)
        check(
            engine.layoutPin(monitor: monitor.id, workspaceIndex: 0)?.window == parked,
            "the selected free window becomes the one the pin holds"
        )
        let width = (area.width * 0.6).rounded()
        let centred = Box(
            x: (area.x + (area.width - width) / 2).rounded(),
            y: area.y.rounded(),
            width: width,
            height: area.height.rounded()
        )
        check(
            engine.lastApplied[parked] == centred,
            "and it is written at the centred box"
        )
        check(
            engine.lastApplied[ids[0]].map { engine.parker.isParked($0, monitors: [monitor]) } == true,
            "the window it replaces is parked"
        )
        check(engine.audit().isEmpty, "the selection leaves the audit clean")
    }

    /// A plugin asks the host where a window lives, and off the grid a free window answers its
    /// workspace. A window no workspace holds answers nil.
    mutating func aPluginFindsTheWorkspaceOfAFreeWindow() {
        let fixture = gridFixture(978, x: 978_500, windows: [978_016, 978_017])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let ids = fixture.records.map(\.windowID)
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        let host = PluginHostHandle(engine: engine, owner: "self-test")

        guard let location = host.assignment(of: ids[1]) else {
            check(false, "the host answers the workspace of a free window of an off workspace")
            return
        }
        check(
            location.monitor == monitor.id && location.index == 0,
            "the host answers the workspace of a free window of an off workspace"
        )
        check(
            host.assignment(of: 978_999) == nil,
            "a window no workspace holds answers nil"
        )
    }

    /// A float of a workspace whose grid is on is no layout member, so the plugin host does not
    /// answer a plugin for it. A pinned placement was never an answer and stays none.
    mutating func aPluginIsNotAnsweredForAFloatOfAWorkspaceWhoseGridIsOn() {
        let fixture = gridFixture(980, x: 980_500, windows: [978_020, 978_021])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let floated = Self.isolatedRecord(978_022, on: monitor, space: 0)
        floated.offScreen = false
        floated.tilingMode = .userFloating
        floated.frame = Box(x: monitor.frame.x + 300, y: 120, width: 320, height: 240)
        engine.catalog.register(floated)
        workspace.floating[floated.windowID] = floated.frame
        engine.relayout(monitor: monitor, animated: false)
        check(
            workspace.grid.isOn && workspace.floating[floated.windowID] != nil
                && !workspace.state.columns.contains(where: { $0.contains(floated.windowID) }),
            "fixture: the workspace is on the grid and holds a free window"
        )
        check(
            engine.assignment(of: floated.windowID).map {
                $0.monitor == monitor.id && $0.index == 0
            } == true,
            "fixture: the engine places the float in the workspace"
        )
        let host = PluginHostHandle(engine: engine, owner: "self-test")
        check(
            host.assignment(of: floated.windowID) == nil,
            "the host does not answer for a float of a workspace whose grid is on"
        )

        engine.pinnedPlacements[978_023] = Engine.PinnedPlacement(
            monitor: monitor.id,
            frame: Box(x: monitor.frame.x + 40, y: 40, width: 200, height: 150)
        )
        check(
            engine.assignment(of: 978_023)?.index == -1,
            "fixture: the engine places a pinned window with no workspace index"
        )
        check(
            host.assignment(of: 978_023) == nil,
            "the host does not answer for a pinned placement"
        )
    }

    /// A maximize on a free window writes the pin's frame, but the frame the window returns to
    /// stays the one the workspace kept. An app that moves the window meanwhile does not
    /// overwrite it.
    mutating func anAppThatMovesThePinnedFreeWindowDoesNotLoseTheFrameItReturnsTo() {
        let fixture = gridFixture(981, x: 981_000, windows: [978_030, 978_031, 978_032])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let ids = fixture.records.map(\.windowID)
        let area = engine.tilingArea(for: monitor)
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        let free = workspace.floating
        let pins = StaticLayoutPins()
        engine.pins.add(pins)
        pins.fillsArea = true
        pins.pin = LayoutPin(window: ids[1], solitary: false, releasedByPan: false)
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.lastApplied[ids[1]] == area,
            "fixture: the maximized free window fills the tiling area"
        )

        let moved = fixture.records[1]
        moved.frame = Box(x: monitor.frame.x + 120, y: 90, width: 500, height: 360)
        engine.saveFloatingFrame(moved)
        check(
            workspace.floating[ids[1]] == free[ids[1]],
            "an app that moves the pinned free window leaves the frame it returns to"
        )

        pins.pin = nil
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.lastApplied[ids[1]] == free[ids[1]],
            "when the pin ends the window is written at that frame"
        )
    }

    /// A solitary pin parks the other free windows. An app that moves a parked one does not
    /// overwrite the frame it returns to either.
    mutating func anAppThatMovesAParkedFreeWindowDoesNotLoseTheFrameItReturnsTo() {
        let fixture = gridFixture(982, x: 982_000, windows: [978_040, 978_041, 978_042])
        let engine = fixture.engine
        let monitor = fixture.monitor
        let workspace = fixture.workspace
        let ids = fixture.records.map(\.windowID)
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        let free = workspace.floating
        let pins = StaticLayoutPins()
        engine.pins.add(pins)
        pins.centeredFraction = 0.6
        pins.pin = LayoutPin(window: ids[1], solitary: true, releasedByPan: true)
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.lastApplied[ids[2]].map { engine.parker.isParked($0, monitors: [monitor]) } == true,
            "fixture: the third free window is parked"
        )

        let moved = fixture.records[2]
        moved.frame = Box(x: monitor.frame.x + 420, y: 200, width: 320, height: 240)
        engine.saveFloatingFrame(moved)
        check(
            workspace.floating[ids[2]] == free[ids[2]],
            "an app that moves a parked free window leaves the frame it returns to"
        )

        pins.pin = nil
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.lastApplied[ids[2]] == free[ids[2]],
            "when the pin ends the parked window is written at that frame"
        )
    }
}

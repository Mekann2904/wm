@testable import WmCore
import AppKit
import Foundation

extension SelfTest {
    mutating func gridOffLandingFansTheParkedColumnsOnScreen() {
        let area = Box(x: 100, y: 50, width: 1000, height: 700)
        let shown = Box(x: 100, y: 50, width: 496, height: 700)
        let second = Box(x: 604, y: 50, width: 496, height: 700)
        let landing = Engine.gridOffLanding(
            columns: [[1], [2], [3], [4]],
            onPage: [1: shown, 2: second],
            offPage: [
                3: Box(x: 1100, y: 50, width: 496, height: 700),
                4: Box(x: 1604, y: 50, width: 496, height: 700),
            ],
            area: area
        )
        check(
            landing[1] == shown && landing[2] == second,
            "a window of a column the page shows keeps the frame it was written at"
        )
        check(
            landing[3]?.x == area.x + area.width - 496 - 32,
            "the nearest parked column comes on screen 32 points in from the edge it was parked toward"
        )
        check(
            landing[4]?.x == area.x + area.width - 496 - 64,
            "each column further away comes one more step toward the centre"
        )
        check(
            landing[3]?.y == 50 && landing[3]?.width == 496 && landing[3]?.height == 700,
            "a landed window keeps the size and the vertical place its column gives it"
        )

        let mirrored = Engine.gridOffLanding(
            columns: [[1], [2], [3]],
            onPage: [1: shown],
            offPage: [
                2: Box(x: area.x - 496 + 1, y: 50, width: 496, height: 700),
                3: Box(x: area.x - 496 + 1, y: 50, width: 496, height: 700),
            ],
            area: area
        )
        check(
            mirrored[2]?.x == area.x + 32 && mirrored[3]?.x == area.x + 64,
            "a column parked toward the left edge lands mirrored, the nearest one 32 points in"
        )
        check(
            Engine.gridOffLanding(
                columns: [[1], [2]],
                onPage: [:],
                offPage: [
                    1: Box(x: 2000, y: 50, width: 496, height: 700),
                    2: Box(x: 2500, y: 50, width: 496, height: 700),
                ],
                area: area
            ).values.allSatisfy { $0.x >= area.x && $0.x + $0.width <= area.x + area.width },
            "a workspace whose page shows nothing keeps every column inside the tiling area"
        )
        check(
            Engine.gridOffLanding(
                columns: [[1]],
                onPage: [:],
                offPage: [1: Box(x: 2000, y: 50, width: 1400, height: 700)],
                area: area
            )[1] == Box(x: area.x, y: 50, width: 1400, height: 700),
            "a column wider than the tiling area is as far inside as it can be"
        )
        check(
            Engine.gridOffLanding(columns: [[1], [2]], onPage: [1: shown], offPage: [:], area: area)
                == [1: shown],
            "a layout the page shows entirely lands where it is"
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
        let sliver = Box(x: -1000, y: -1000, width: 10, height: 10).hangingInside(display, strip: 24)
        check(
            sliver == Box(x: 14, y: 14, width: 10, height: 10),
            "a window narrower than the strip stays on the display whole"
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
        engine.applier.onWrite = { _, _, _ in true }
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
        let shown = engine.lastApplied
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
                    $0.disposition == .userFloating
                } == true,
            "a window that floated because its grid was off is a user float in a file that carries no grid"
        )
        check(Set(workspace.floating.keys) == Set(ids), "every window of the workspace is a float")
        check(
            workspace.floating[ids[0]] == shown[ids[0]] && workspace.floating[ids[1]] == shown[ids[1]],
            "a window of a column the page showed keeps the frame it was written at"
        )
        let third = workspace.floating[ids[2]]!
        let fourth = workspace.floating[ids[3]]!
        check(
            third.x == area.x + area.width - third.width - Engine.fanStep,
            "the nearest parked column comes on screen 32 points in from the edge it was parked toward"
        )
        check(
            fourth.x == area.x + area.width - fourth.width - 2 * Engine.fanStep,
            "the column after it comes one more step toward the centre, so both keep a strip to grab"
        )
        check(
            third.y == area.y && third.height == area.height,
            "a column that comes on screen keeps the height the page gives it"
        )
        check(
            third.width == shown[ids[2]]?.width && fourth.width == shown[ids[3]]?.width,
            "coming on screen does not resize a window"
        )
        check(
            workspace.floating.values.allSatisfy {
                $0.x >= area.x && $0.y >= area.y
                    && $0.x + $0.width <= area.x + area.width
                    && $0.y + $0.height <= area.y + area.height
            },
            "every window that comes on screen lands inside the tiling area"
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

    mutating func aWindowOpenedWhileTheGridIsOffFloatsWhereItsAppOpenedIt() {
        let monitor = Self.isolatedDisplay(962, x: 962_000)
        let other = Self.isolatedDisplay(963, x: 963_000)
        let engine = Self.engineFixture(monitors: [monitor, other])
        engine.applier.onWrite = { _, _, _ in true }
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
            engine.focusWindow(at: overSecond, surfaces: { [] }) == 965_002,
            "on the grid the pointer over a window focuses it"
        )
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace is off"
        )
        _ = engine.requestFocus(965_001)
        check(
            engine.focusWindow(at: overSecond, surfaces: { [] }) == nil,
            "off the grid the pointer over a window does not focus it"
        )
        check(engine.focusedWindowID == 965_001, "off the grid the focus stays where the user put it")
    }

    mutating func switchingIntoAnOffWorkspaceAnchorsOnOneOfItsFloats() {
        let monitor = Self.isolatedDisplay(966, x: 966_000)
        let engine = Self.engineFixture(monitors: [monitor])
        engine.applier.onWrite = { _, _, _ in true }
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
}

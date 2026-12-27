import Foundation
import WmCore
import WmKernel

extension SelfTest {
    mutating func workspaceRoutingFoldsEveryDisplayWithoutATrap() {
        let many = (1...40).map { position in
            MonitorInfo(id: MonitorId(900 + position),
                        workArea: Box(x: Double(position) * 4_000, width: 3840, height: 2100),
                        frame: Box(x: Double(position) * 4_000, width: 3840, height: 2160))
        }
        let store = WorkspaceStore(monitors: many)
        for monitor in many { _ = store.ensureWorkspace(id: 2, for: monitor.id) }
        for monitor in many {
            let before = store.workspaceRouting()
            store.setActiveWorkspace(index: 1, for: monitor.id)
            let after = store.workspaceRouting()
            check(before != after, "switching display \(monitor.id) invalidates cached pointer targets")
            store.setActiveWorkspace(index: 1, for: monitor.id)
            check(store.workspaceRouting() == after, "reselecting the active workspace preserves pointer targets")
        }
        let key = store.workspaceRouting()
        check(key != WorkspaceStore(monitors: [many[0]]).workspaceRouting(),
              "forty displays do not fold to the key of one")
    }

    mutating func theDecorationRoutingFoldsEveryDisplayWithoutATrap() {
        let many = (1...8).map { position in
            MonitorInfo(id: MonitorId(900 + position),
                        workArea: Box(x: Double(position) * 4_000, width: 3840, height: 2100),
                        frame: Box(x: Double(position) * 4_000, width: 3840, height: 2160))
        }
        let engine = Self.isolatedEngine(config: Config(), monitors: many)
        _ = engine.store.ensureWorkspace(id: 2, for: many[0].id)
        let before = engine.decorationSnapshot().workspaceRouting
        engine.store.setActiveWorkspace(index: 1, for: many[0].id)
        check(engine.decorationSnapshot().workspaceRouting != before,
              "the decoration snapshot's routing survives eight displays and still moves with a switch (\(before))")
    }

    mutating func directionChordThatCannotMoveKeepsTheKeyboardFocus() {
        let internalDisplay = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 56, width: 2560, height: 1608),
            frame: Box(x: 100_000, width: 2560, height: 1664)
        )
        let external = MonitorInfo(
            id: 902, workArea: Box(x: 102_560, y: 552, width: 3840, height: 2103),
            frame: Box(x: 102_560, y: 552, width: 3840, height: 2160)
        )
        let internalWindow = Self.isolatedRecord(997_111, on: internalDisplay, space: 3)
        let externalWindow = Self.isolatedRecord(997_112, on: external, space: 1027)
        let engine = Self.isolatedEngine(config: Config(), monitors: [internalDisplay, external])
        engine.activeSpaceID = 3
        engine.spaceOfDisplay = [internalDisplay.id: 3, external.id: 1027]
        Self.scriptedPlatform(of: engine).pointer = { Point(x: external.workArea.x + 100, y: external.workArea.y + 100) }
        engine.stateWriter = StateWriter { _ in true }
        for record in [internalWindow, externalWindow] { engine.catalog.register(record) }
        engine.store.activeWorkspace(for: internalDisplay.id)!.state =
            WorkspaceState(columns: [[internalWindow.windowID]], focused: internalWindow.windowID)
        engine.store.activeWorkspace(for: external.id)!.state =
            WorkspaceState(columns: [[externalWindow.windowID]], focused: externalWindow.windowID)
        engine.focusedWindowID = internalWindow.windowID

        let outcome = engine.focus(direction: .up)
        check(outcome == .unchanged, "fixture: nothing lies above the pointer display's single window")
        check(
            engine.focusedWindowID == internalWindow.windowID,
            "a direction chord that cannot move leaves the focus model on the window the keyboard focused (got \(String(describing: engine.focusedWindowID)))"
        )
    }

    mutating func pointerRoutesWorkspaceCommandsToPointerDisplay() {
        let internalDisplay = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 56, width: 2560, height: 1608),
            frame: Box(x: 100_000, width: 2560, height: 1664)
        )
        let external = MonitorInfo(
            id: 902, workArea: Box(x: 102_560, y: 552, width: 3840, height: 2103),
            frame: Box(x: 102_560, y: 552, width: 3840, height: 2160)
        )
        let internalWindow = Self.isolatedRecord(997_101, on: internalDisplay, space: 3)
        let externalWindow = Self.isolatedRecord(997_102, on: external, space: 1027)

        func freshEngine(pointer: Point?) -> Engine {
            let engine = Self.isolatedEngine(config: Config(), monitors: [internalDisplay, external])
            engine.activeSpaceID = 3
            engine.spaceOfDisplay = [internalDisplay.id: 3, external.id: 1027]
            Self.scriptedPlatform(of: engine).pointer = { pointer }
            engine.stateWriter = StateWriter { _ in true }
            for record in [internalWindow, externalWindow] { engine.catalog.register(record) }
            let mainWorkspace = engine.store.activeWorkspace(for: internalDisplay.id)!
            mainWorkspace.state = WorkspaceState(columns: [[internalWindow.windowID]], focused: internalWindow.windowID)
            _ = engine.store.selectWorkspace(id: 2, for: external.id)
            let externalWorkspace = engine.store.activeWorkspace(for: external.id)!
            externalWorkspace.state = WorkspaceState(columns: [[externalWindow.windowID]], focused: externalWindow.windowID)
            return engine
        }

        let externalPoint = Point(x: external.workArea.x + 100, y: external.workArea.y + 100)
        for staleFocus in [WindowId?.some(internalWindow.windowID), nil] {
            let engine = freshEngine(pointer: externalPoint)
            engine.focusedWindowID = staleFocus
            let mainBefore = engine.store.activeWorkspace(for: internalDisplay.id)!.state
            engine.switchToWorkspace(target: .previous, monitorID: nil)
            check(engine.store.activeWorkspace(for: external.id)?.id == 1,
                  "workspace chord on the external display switches it (staleFocus=\(String(describing: staleFocus)))")
            check(engine.store.activeWorkspace(for: internalDisplay.id)?.id == 2 - 1,
                  "the internal display keeps its active workspace")
            check(engine.store.activeWorkspace(for: internalDisplay.id)!.state == mainBefore,
                  "the internal display's layout is untouched by an external workspace chord")

            check(engine.inputMonitorID() == external.id,
                  "pan routing follows the pointer's display (staleFocus=\(String(describing: staleFocus)))")
        }

        let engine = freshEngine(pointer: externalPoint)
        engine.focusedWindowID = nil
        engine.focus(direction: .right)
        check(engine.focusedWindowID == externalWindow.windowID,
              "focus fallback picks the pointer display's anchor, not the first monitor's window")

        let stale = freshEngine(pointer: externalPoint)
        stale.focusedWindowID = internalWindow.windowID
        stale.focus(direction: .left)
        check(stale.store.activeWorkspace(for: external.id)?.id == 1
              && stale.store.activeWorkspace(for: internalDisplay.id)!.state.columns == [[internalWindow.windowID]],
              "direction focus on the external display crosses ITS workspace, leaving the internal one untouched")

        let mover = freshEngine(pointer: externalPoint)
        let externalPair = Self.isolatedRecord(997_103, on: external, space: 1027)
        mover.catalog.register(externalPair)
        mover.store.activeWorkspace(for: external.id)!.state =
            WorkspaceState(columns: [[externalWindow.windowID], [externalPair.windowID]], focused: externalWindow.windowID)
        mover.focusedWindowID = internalWindow.windowID
        mover.moveWindow(direction: .right)
        check(mover.store.activeWorkspace(for: external.id)!.state.columns.first == [externalPair.windowID]
              && mover.store.activeWorkspace(for: internalDisplay.id)!.state.columns == [[internalWindow.windowID]],
              "move swaps the external display's panes and leaves the internal layout untouched")

        let node = freshEngine(pointer: externalPoint)
        node.focusedWindowID = internalWindow.windowID
        node.moveNodeToWorkspace(target: .previous, follow: false)
        check(node.assignment(of: externalWindow.windowID) != nil
              && node.store.workspaces(for: external.id).contains { $0.id == 1 && $0.state.columns.flatMap { $0 }.contains(externalWindow.windowID) }
              && node.store.activeWorkspace(for: internalDisplay.id)!.state.columns == [[internalWindow.windowID]]
              && node.assignment(of: internalWindow.windowID)?.monitor == internalDisplay.id,
              "move-node moves the external display's window to ITS previous workspace, not the internal window")

        let outside = freshEngine(pointer: Point(x: 50_000, y: 200))
        outside.focusedWindowID = internalWindow.windowID
        check(outside.inputMonitorID() == internalDisplay.id,
              "pointer outside every display falls back to focused window's display")
        let suspended = freshEngine(pointer: externalPoint)
        suspended.suspendedDisplays = [external.id]
        suspended.focusedWindowID = internalWindow.windowID
        check(suspended.inputMonitorID() == internalDisplay.id,
              "a suspended pointer display falls back to focused window's display")
        engine.focusController.cancelPendingFocus()
    }

    mutating func parkingCornerAvoidsNeighbourDisplays() {
        let internalDisplay = MonitorInfo(
            id: 901, workArea: Box(x: 0, y: 56, width: 2560, height: 1608),
            frame: Box(x: 0, y: 0, width: 2560, height: 1664)
        )
        let external = MonitorInfo(
            id: 902, workArea: Box(x: 2560, y: -991, width: 3840, height: 2103),
            frame: Box(x: 2560, y: -1048, width: 3840, height: 2160)
        )
        check(ParkCorner.parkingCorner(for: internalDisplay, monitors: [internalDisplay, external]) == .bottomLeft,
              "a display with no left-hand neighbour keeps the bottom-left corner")
        check(ParkCorner.parkingCorner(for: external, monitors: [internalDisplay, external]) == .bottomRight,
              "a display whose left neighbour reaches below its bottom parks bottom-right")
        check(ParkCorner.parkingCorner(for: internalDisplay, monitors: [internalDisplay]) == .bottomLeft,
              "single-display setups keep the bottom-left corner")

        let leftNeighbour = MonitorInfo(
            id: 903, workArea: Box(x: -1300, y: 1600, width: 2600, height: 1400),
            frame: Box(x: -1280, y: 1600, width: 2560, height: 1440)
        )
        check(ParkCorner.parkingCorner(for: internalDisplay, monitors: [internalDisplay, leftNeighbour]) == .bottomRight,
              "a left-hand neighbour reaching below flips the corner to bottom-right")

        let top = MonitorInfo(id: 904, workArea: Box(x: 0, y: 0, width: 2560, height: 1600),
                              frame: Box(x: 0, y: 0, width: 2560, height: 1600))
        let belowFlush = MonitorInfo(id: 905, workArea: Box(x: 0, y: 1600, width: 1500, height: 1400),
                                     frame: Box(x: 0, y: 1600, width: 1500, height: 1440))
        check(ParkCorner.parkingCorner(for: top, monitors: [top, belowFlush]) == .bottomRight,
              "a flush-edge display below blocks the shared-edge corner")
        let spill = Parker().parkedFrame(windowSize: (1900, 1500), monitor: top,
                                         corner: ParkCorner.parkingCorner(for: top, monitors: [top, belowFlush]))
        check(spill.x >= belowFlush.frame.x + belowFlush.frame.width,
              "the chosen corner keeps the parked body off the display below")

        let rightNeighbour = MonitorInfo(
            id: 906, workArea: Box(x: 2600, y: 1600, width: 2560, height: 300),
            frame: Box(x: 2560, y: 1600, width: 2560, height: 300)
        )
        check(ParkCorner.parkingCorner(for: internalDisplay, monitors: [internalDisplay, leftNeighbour, rightNeighbour]) == .bottomRight,
              "both sides blocked picks the smaller spill side")

        func overlap(_ a: Box, _ b: Box) -> Double {
            max(0, min(a.x + a.width, b.x + b.width) - max(a.x, b.x))
                * max(0, min(a.y + a.height, b.y + b.height) - max(a.y, b.y))
        }
        let engine = Self.isolatedEngine(config: Config(), monitors: [internalDisplay, external])
        engine.activeSpaceID = 1027
        engine.spaceOfDisplay = [internalDisplay.id: 3, external.id: 1027]
        let window = Self.isolatedRecord(997_201, on: external, space: 1027)
        window.frame = Box(x: 3000, y: -900, width: 1908, height: 2087)
        window.offScreen = false
        engine.catalog.register(window)
        _ = engine.store.selectWorkspace(id: 2, for: external.id)
        let workspace = engine.store.activeWorkspace(for: external.id)!
        workspace.state = WorkspaceState(columns: [[window.windowID]], focused: window.windowID)
        engine.switchWorkspace(monitorID: external.id, toIndex: 0, forceInstant: true)
        let applied = engine.lastApplied[window.windowID]
        check(applied.map { overlap($0, internalDisplay.frame) == 0 } == true,
              "parking an external workspace never renders on the internal display")
        check(applied.map { $0.x >= external.frame.x + external.frame.width - 2 } == true,
              "the parked frame keeps its 1pt corner sliver on its OWN monitor")
        check(engine.parker.isParked(applied!, monitors: [internalDisplay, external])
              && engine.parker.parkedMonitor(of: applied!, monitors: [internalDisplay, external]) == external.id,
              "park recognition still attributes the corner to the owning monitor")
        engine.focusController.cancelPendingFocus()
    }

    mutating func columnDensityIsPerDisplay() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        func freshEngine() -> Engine {
            let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [a.id: 7, b.id: 7]
            Self.scriptedPlatform(of: engine).session = "density-fixture"
            engine.stateWriter = StateWriter { _ in true }
            return engine
        }
        let engine = freshEngine()
        Self.scriptedPlatform(of: engine).pointer = { Point(x: b.frame.x + 100, y: 100) }
        let bases: [(MonitorInfo, WindowId)] = [(a, 997_301), (b, 997_401)]
        for (monitor, base) in bases {
            for offset in 0..<3 {
                let record = Self.isolatedRecord(base + WindowId(offset), on: monitor, space: 7)
                record.offScreen = false
                engine.catalog.register(record)
            }
            let ids = (0..<3).map { base + WindowId($0) }
            engine.store.activeWorkspace(for: monitor.id)!.state =
                WorkspaceState(columns: ids.map { [$0] }, focused: base)
        }

        engine.setColumns(.count(3))
        check(engine.visibleColumns(on: b.id) == 3, "the pointer display takes the new density")
        check(engine.visibleColumns(on: a.id) == 2, "the other display keeps the config default")
        let gap = engine.config.innerGap
        func width(on monitor: MonitorInfo, id: WindowId) -> Double {
            engine.layoutGeometry(engine.store.activeWorkspace(for: monitor.id)!.state, monitor: monitor).boxes[id]!.width
        }
        check(near(width(on: b, id: 997_401), (engine.tilingArea(for: b).width - 2 * gap) / 3),
              "B lays out three columns")
        check(near(width(on: a, id: 997_301), (engine.tilingArea(for: a).width - gap) / 2),
              "A keeps its two-column widths")

        engine.setColumns(.next, monitorID: a.id)
        check(engine.visibleColumns(on: a.id) == 3, "explicit --monitor targeting sets only A")
        engine.setColumns(.count(2), monitorID: b.id)
        check(engine.visibleColumns(on: b.id) == 2, "B changes independently of A")

        engine.setColumns(.count(4), monitorID: a.id)
        let snapshot = engine.snapshotForPersistence()
        check(snapshot.monitors.first { $0.monitorID == a.id }?.visibleColumns == 4
              && snapshot.monitors.first { $0.monitorID == b.id }?.visibleColumns == 2,
              "the snapshot carries per-display density")
        let restarted = freshEngine()
        for (_, base) in bases {
            for offset in 0..<3 { restarted.catalog.register(engine.catalog.records[base + WindowId(offset)]!) }
        }
        if let data = try? JSONEncoder().encode(snapshot), let decoded = StatePersistenceMigration.decode(data) {
            check(restarted.restore(from: decoded), "density snapshot restores")
            check(restarted.visibleColumns(on: a.id) == 4 && restarted.visibleColumns(on: b.id) == 2,
                  "a rebuild restores each display's own density")
        } else {
            check(false, "density snapshot encodes and validates")
        }
        engine.focusController.cancelPendingFocus()
    }

    mutating func pointerAnchorStaysOnTheVisiblePage() {
        let internalDisplay = Self.isolatedDisplay(901, x: 100_000)
        let external = Self.isolatedDisplay(902, x: 101_000)
        var now: CFAbsoluteTime = 1_000
        let engine = Self.isolatedEngine(config: Config(), monitors: [internalDisplay, external], clock: { now })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [internalDisplay.id: 7, external.id: 7]
        Self.scriptedPlatform(of: engine).pointer = { Point(x: external.frame.x + 100, y: 100) }
        engine.stateWriter = StateWriter { _ in true }
        let elsewhere = Self.isolatedRecord(997_501, on: internalDisplay, space: 7)
        engine.catalog.register(elsewhere)
        engine.store.activeWorkspace(for: internalDisplay.id)!.state =
            WorkspaceState(columns: [[elsewhere.windowID]], focused: elsewhere.windowID)
        let ids = (0..<6).map { 997_511 + WindowId($0) }
        for id in ids {
            let record = Self.isolatedRecord(id, on: external, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: external.id)!
        workspace.state = WorkspaceState(columns: ids.map { [$0] }, focused: nil)

        for _ in 0..<(ids.count - engine.visibleColumns(on: external.id)) {
            now += 1
            engine.pan(monitorID: external.id, direction: 1)
        }
        check(workspace.state.displayedPage?.anchorWindow == ids[4],
              "fixture: the external display shows its last page")

        engine.focusedWindowID = elsewhere.windowID
        engine.setColumns(.count(3), monitorID: external.id)

        let viewport = workspace.state.viewport
        let written = engine.lastApplied
        let area = engine.tilingArea(for: external)
        let shown = Set(written.filter { _, box in
            box.x + box.width > area.x + 1 && box.x < area.x + area.width - 1
        }.keys)
        check(shown == Set(ids[3...]),
              "fixture: the density chord keeps the last page on screen (shown=\(shown.sorted()))")

        engine.focus(direction: .right)

        check(engine.focusedWindowID.map(shown.contains) == true,
              "the pointer-display anchor is a window the user can see "
                  + "(focused=\(engine.focusedWindowID.map(String.init) ?? "nil"))")
        check(engine.lastApplied == written,
              "the direction chord after a density change leaves every written frame in place")
        check(near(workspace.state.viewport, viewport),
              "the stored viewport stays on the page the user was reading")
        engine.focusController.cancelPendingFocus()

        let moveDisplay = Self.isolatedDisplay(980, x: 980_000)
        func movedFixture(page anchor: Int, focused: Int) -> (engine: Engine, workspace: Workspace, ids: [WindowId]) {
            let ids: [WindowId] = (0..<3).map { 997_961 + WindowId($0) }
            let fixture = Self.creationFixture(
                monitors: [moveDisplay], tiled: ids,
                pointer: Point(x: moveDisplay.frame.x + 500, y: 400), focused: ids[focused])
            fixture.workspace.state.displayedPage = DisplayedPage(anchorWindow: ids[anchor], columnCount: 2)
            fixture.engine.relayout(monitor: moveDisplay, animated: false)
            return (fixture.engine, fixture.workspace, ids)
        }
        func onScreen(_ engine: Engine) -> [WindowId] {
            let area = engine.tilingArea(for: moveDisplay)
            return engine.lastApplied
                .filter { $0.value.visibleWithinWidth(of: area) }
                .sorted { $0.value.x < $1.value.x }
                .map(\.key)
        }
        func pageWindows(_ workspace: Workspace) -> [WindowId] {
            guard let displayed = workspace.state.displayedPage,
                let first = workspace.state.columns.firstIndex(where: { $0.contains(displayed.anchorWindow) }),
                displayed.columnCount > 0
            else { return [] }
            let end = min(workspace.state.columns.count, first + displayed.columnCount)
            return first < end ? workspace.state.columns[first..<end].flatMap { $0 } : []
        }

        for trade in [(0, 0, Engine.FocusDirection.right), (0, 1, .left), (1, 1, .right), (1, 2, .left)] {
            let fixture = movedFixture(page: trade.0, focused: trade.1)
            let mover = fixture.engine
            let workspace = fixture.workspace
            let reading = [fixture.ids[trade.0], fixture.ids[trade.0 + 1]]
            defer { mover.focusController.cancelPendingFocus() }
            check(onScreen(mover) == reading,
                  "fixture: the display shows the page \(reading) (on screen \(onScreen(mover)))")
            let viewport = workspace.state.viewport

            mover.moveWindow(direction: trade.2)

            check(onScreen(mover) == [reading[1], reading[0]],
                  "a move that trades two windows of the page leaves both on screen, each in the other's place: "
                    + "page \(reading) moved \(fixture.ids[trade.1]) \(trade.2) on screen \(onScreen(mover)) columns \(workspace.state.columns)")
            check(workspace.state.displayedPage == DisplayedPage(anchorWindow: reading[1], columnCount: 2),
                  "the page a move leaves behind names the columns the user was reading: page \(String(describing: workspace.state.displayedPage))")
            check(Model.displayedPageValid(workspace.state, policy: mover.modelPolicy(on: moveDisplay.id)),
                  "the page a move leaves behind is valid: page \(String(describing: workspace.state.displayedPage)) columns \(workspace.state.columns)")
            check(near(workspace.state.viewport, viewport),
                  "a move inside the page does not scroll: before \(viewport) after \(workspace.state.viewport)")
            check(mover.focusedWindowID == fixture.ids[trade.1],
                  "the moved window keeps the focus (focused \(String(describing: mover.focusedWindowID)))")
        }

        for away in [(0, 1, Engine.FocusDirection.right), (1, 1, .left)] {
            let fixture = movedFixture(page: away.0, focused: away.1)
            let mover = fixture.engine
            let workspace = fixture.workspace
            let moved = fixture.ids[away.1]
            defer { mover.focusController.cancelPendingFocus() }

            mover.moveWindow(direction: away.2)

            check(onScreen(mover).contains(moved) && mover.focusedWindowID == moved,
                  "a move that carries the focused window off the page brings it back into view: "
                    + "moved \(moved) \(away.2) on screen \(onScreen(mover)) columns \(workspace.state.columns)")
            check(pageWindows(workspace) == onScreen(mover)
                    && Model.displayedPageValid(workspace.state, policy: mover.modelPolicy(on: moveDisplay.id)),
                  "the page a move across its edge leaves behind names the windows on screen: page \(String(describing: workspace.state.displayedPage)) on screen \(onScreen(mover))")
        }
    }

    mutating func densityIncreaseRecordsTheWiderPage() {
        let internalDisplay = Self.isolatedDisplay(907, x: 100_000)
        let external = Self.isolatedDisplay(908, x: 101_000)
        var now: CFAbsoluteTime = 1_000
        let engine = Self.isolatedEngine(config: Config(), monitors: [internalDisplay, external], clock: { now })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [internalDisplay.id: 7, external.id: 7]
        Self.scriptedPlatform(of: engine).pointer = { Point(x: external.frame.x + 100, y: 100) }
        engine.stateWriter = StateWriter { _ in true }
        let elsewhere = Self.isolatedRecord(997_801, on: internalDisplay, space: 7)
        engine.catalog.register(elsewhere)
        engine.store.activeWorkspace(for: internalDisplay.id)!.state =
            WorkspaceState(columns: [[elsewhere.windowID]], focused: elsewhere.windowID)
        let ids = (0..<6).map { 997_811 + WindowId($0) }
        for id in ids {
            let record = Self.isolatedRecord(id, on: external, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: external.id)!
        workspace.state = WorkspaceState(columns: ids.map { [$0] }, focused: nil)

        now += 1
        engine.pan(monitorID: external.id, direction: 1)
        engine.focusedWindowID = elsewhere.windowID
        check(workspace.state.displayedPage == DisplayedPage(anchorWindow: ids[1], columnCount: 2),
              "fixture: the display shows a two-column page")
        let group = Model.groupVisiblePage(
            &workspace.state,
            policy: engine.modelPolicy(on: external.id),
            geometry: engine.layoutGeometry(workspace.state, monitor: external),
            viewport: workspace.state.viewport,
            areaWidth: engine.tilingArea(for: external).width
        )
        check(group != nil, "fixture: the shown page carries a page profile")

        engine.setColumns(.count(3), monitorID: external.id)

        let page = workspace.state.displayedPage
        check(page == DisplayedPage(anchorWindow: ids[1], columnCount: 3),
              "the density increase records the page the viewport shows (page=\(String(describing: page)))")
        let geometry = engine.layoutGeometry(workspace.state, monitor: external)
        let area = engine.tilingArea(for: external)
        let shown = Set(engine.lastApplied.filter { _, box in
            box.x + box.width > area.x + 1 && box.x < area.x + area.width - 1
        }.keys)
        check(shown == Set(ids[1...3]),
              "the density increase shows the three columns the page names (shown=\(shown.sorted()))")
        check(page.flatMap { geometry.boxes[$0.anchorWindow] }.map { near($0.x, workspace.state.viewport) } == true,
              "the recorded page starts at the stored viewport")
        let widths = ids[1...3].compactMap { engine.lastApplied[$0]?.width }
        check(widths.count == 3 && widths.allSatisfy { near($0, widths[0]) },
              "the named columns share the tiling width instead of the old profile's (widths=\(widths))")

        now += 1
        engine.pan(monitorID: external.id, direction: 1)
        let landing = workspace.state.displayedPage
        check(landing == DisplayedPage(anchorWindow: ids[2], columnCount: 3),
              "the next page turn lands on the next three-column page (landing=\(String(describing: landing)))")
        check(near(workspace.state.viewport, geometry.boxes[ids[2]]?.x ?? -1),
              "the landing page starts at the viewport")
        engine.focusController.cancelPendingFocus()
    }

    mutating func shortWorkspaceKeepsItsPageAndAnchor() {
        let internalDisplay = Self.isolatedDisplay(909, x: 100_000)
        let external = Self.isolatedDisplay(910, x: 101_000)
        let elsewhere = Self.isolatedRecord(997_921, on: internalDisplay, space: 7)
        let ids = (0..<5).map { 997_901 + WindowId($0) }
        let anchor = ids[0]

        func fixture() -> (engine: Engine, workspace: Workspace, profile: GroupId?) {
            var config = Config()
            config.visibleColumns = 2
            let engine = Self.isolatedEngine(config: config, monitors: [internalDisplay, external], clock: { 1_000 })
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [internalDisplay.id: 7, external.id: 7]
            Self.scriptedPlatform(of: engine).pointer = { Point(x: external.frame.x + 100, y: 100) }
            engine.stateWriter = StateWriter { _ in true }
            engine.catalog.register(elsewhere)
            engine.store.activeWorkspace(for: internalDisplay.id)!.state =
                WorkspaceState(columns: [[elsewhere.windowID]], focused: elsewhere.windowID)
            for id in ids {
                let record = Self.isolatedRecord(id, on: external, space: 7)
                record.offScreen = false
                engine.catalog.register(record)
            }
            let workspace = engine.store.activeWorkspace(for: external.id)!
            workspace.state = WorkspaceState(columns: [[ids[0]], [ids[1]]], focused: nil)
            engine.focusedWindowID = ids[0]
            engine.relayout(monitor: external, animated: false)
            for (id, column, slot) in [(ids[2], 0, 0), (ids[3], 0, 2), (ids[4], 1, 1)] {
                Model.insert(
                    &workspace.state, id,
                    Insertion(column: column, slot: slot, vertical: true),
                    policy: engine.modelPolicy(on: external.id)
                )
            }
            let profile = Model.groupVisiblePage(
                &workspace.state,
                policy: engine.modelPolicy(on: external.id),
                geometry: engine.layoutGeometry(workspace.state, monitor: external),
                viewport: workspace.state.viewport,
                areaWidth: engine.tilingArea(for: external).width
            )
            engine.relayout(monitor: external, animated: false)
            engine.focusedWindowID = elsewhere.windowID
            return (engine, workspace, profile)
        }

        let commands: [(String, (Engine) -> Void)] = [
            ("the reload", { engine in
                var reloaded = engine.config
                reloaded.visibleColumns = 3
                engine.reloadConfig(reloaded)
            }),
            ("the density chord", { engine in
                engine.setColumns(.count(3), monitorID: external.id)
            }),
        ]
        for (source, command) in commands {
            let (engine, workspace, profile) = fixture()
            let before = workspace.state.displayedPage
            check(workspace.state.columns.map(\.count) == [3, 2],
                  "fixture (\(source)): the page's column holds three windows around its anchor "
                      + "(columns=\(workspace.state.columns))")
            check(before?.anchorWindow == anchor,
                  "fixture (\(source)): the page names the middle window of its column "
                      + "(page=\(String(describing: before)))")
            check(before?.columnCount == 2,
                  "fixture (\(source)): the page spans both columns "
                      + "(page=\(String(describing: before)))")
            check(profile != nil, "fixture (\(source)): the page carries a profile")
            check(engine.visibleColumns(on: external.id) == 2,
                  "fixture (\(source)): the density is two before the command")

            let written = engine.lastApplied
            command(engine)

            let page = workspace.state.displayedPage
            check(engine.visibleColumns(on: external.id) == 3,
                  "fixture (\(source)): the density is three after the command")
            check(page?.anchorWindow == anchor,
                  "\(source) keeps the page's anchor, which is not its column's first window "
                      + "(page=\(String(describing: page)))")
            check(page?.columnCount == 2,
                  "\(source) keeps the page's two-column count (page=\(String(describing: page)))")
            check(engine.lastApplied == written,
                  "\(source) leaves every written frame in place")
            check(page.flatMap { Model.profileForPage(workspace.state, $0) } == profile,
                  "\(source) keeps the page's profile (\(String(describing: profile)))")
            let pageStart = page.flatMap {
                engine.layoutGeometry(workspace.state, monitor: external).boxes[$0.anchorWindow]?.x
            }
            check(pageStart.map { near($0, workspace.state.viewport) } == true,
                  "\(source) keeps the recorded page at the stored viewport "
                      + "(start=\(String(describing: pageStart)) "
                      + "viewport=\(workspace.state.viewport))")
        }
    }

    mutating func focusAcknowledgementKeepsTheShortWorkspacePage() {
        let internalDisplay = Self.isolatedDisplay(911, x: 100_000)
        let external = Self.isolatedDisplay(912, x: 101_000)
        let elsewhere = Self.isolatedRecord(996_101, on: internalDisplay, space: 7)
        let ids = (0..<5).map { 996_111 + WindowId($0) }
        let anchor = ids[0]

        var config = Config()
        config.visibleColumns = 2
        let engine = Self.isolatedEngine(config: config, monitors: [internalDisplay, external], clock: { 1_000 })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [internalDisplay.id: 7, external.id: 7]
        Self.scriptedPlatform(of: engine).pointer = { Point(x: external.frame.x + 100, y: 100) }
        engine.stateWriter = StateWriter { _ in true }
        engine.catalog.register(elsewhere)
        engine.store.activeWorkspace(for: internalDisplay.id)!.state =
            WorkspaceState(columns: [[elsewhere.windowID]], focused: elsewhere.windowID)
        for id in ids {
            let record = Self.isolatedRecord(id, on: external, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: external.id)!
        workspace.state = WorkspaceState(columns: [[ids[0]], [ids[1]]], focused: nil)
        engine.focusedWindowID = ids[0]
        engine.relayout(monitor: external, animated: false)
        for (id, column, slot) in [(ids[2], 0, 0), (ids[3], 0, 2), (ids[4], 1, 1)] {
            Model.insert(
                &workspace.state, id,
                Insertion(column: column, slot: slot, vertical: true),
                policy: engine.modelPolicy(on: external.id)
            )
        }
        let profile = Model.groupVisiblePage(
            &workspace.state,
            policy: engine.modelPolicy(on: external.id),
            geometry: engine.layoutGeometry(workspace.state, monitor: external),
            viewport: workspace.state.viewport,
            areaWidth: engine.tilingArea(for: external).width
        )
        let area = engine.tilingArea(for: external)
        if let profile {
            Model.resizeGroupBoundary(
                &workspace.state,
                group: profile,
                horizontal: true,
                localColumn: 0,
                boundary: 0,
                deltaPixels: max(area.width - config.innerGap, 1) * 0.4,
                area: Box(x: 0, y: 0, width: area.width, height: area.height),
                gap: config.innerGap,
                snap: true
            )
        }
        engine.relayout(monitor: external, animated: false)
        engine.focusedWindowID = elsewhere.windowID
        engine.setColumns(.count(3), monitorID: external.id)

        let page = workspace.state.displayedPage
        check(engine.visibleColumns(on: external.id) == 3,
              "fixture: the density is three on a two-column workspace")
        check(page?.anchorWindow == anchor,
              "fixture: the chord keeps the page's anchor, which is not its column's first window "
                  + "(page=\(String(describing: page)))")
        check(page?.columnCount == 2,
              "fixture: the chord keeps the page's two-column count (page=\(String(describing: page)))")
        check(profile != nil, "fixture: the page carries a split boundary's profile")
        let written = engine.lastApplied
        let widths = [ids[2], ids[4]].compactMap { written[$0]?.width }
        check(widths.count == 2 && widths[0] > widths[1],
              "fixture: the profile gives the columns the split boundary's widths "
                  + "(widths=\(widths))")

        engine.focusedWindowID = ids[3]
        engine.relayout(monitor: external, animated: false)

        check(workspace.state.focused == ids[3],
              "fixture: the acknowledgement ran (focused="
                  + "\(workspace.state.focused.map(String.init) ?? "nil"))")
        check(workspace.state.displayedPage?.anchorWindow == anchor,
              "the acknowledgement keeps the page's anchor "
                  + "(page=\(String(describing: workspace.state.displayedPage)))")
        check(workspace.state.displayedPage?.columnCount == 2,
              "the acknowledgement keeps the page's two-column count "
                  + "(page=\(String(describing: workspace.state.displayedPage)))")
        check(workspace.state.displayedPage.flatMap { Model.profileForPage(workspace.state, $0) }
                == profile,
              "the page's profile still applies after the acknowledgement")
        check(engine.lastApplied == written,
              "the acknowledgement leaves every written frame in place")
        engine.focusController.cancelPendingFocus()
    }

    mutating func focusAcknowledgementRederivesTheSpanningWorkspacePage() {
        let internalDisplay = Self.isolatedDisplay(915, x: 100_000)
        let external = Self.isolatedDisplay(916, x: 101_000)
        let elsewhere = Self.isolatedRecord(996_901, on: internalDisplay, space: 7)
        let ids = (0..<5).map { 996_911 + WindowId($0) }

        var config = Config()
        config.visibleColumns = 3
        var now: CFAbsoluteTime = 1_000
        let engine = Self.isolatedEngine(config: config, monitors: [internalDisplay, external], clock: { now })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [internalDisplay.id: 7, external.id: 7]
        Self.scriptedPlatform(of: engine).pointer = { Point(x: external.frame.x + 100, y: 100) }
        engine.stateWriter = StateWriter { _ in true }
        engine.catalog.register(elsewhere)
        engine.store.activeWorkspace(for: internalDisplay.id)!.state =
            WorkspaceState(columns: [[elsewhere.windowID]], focused: elsewhere.windowID)
        for id in ids {
            let record = Self.isolatedRecord(id, on: external, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: external.id)!
        workspace.state = WorkspaceState(columns: ids.map { [$0] }, focused: nil)
        engine.focusedWindowID = elsewhere.windowID
        engine.relayout(monitor: external, animated: false)
        now += 1
        engine.pan(monitorID: external.id, direction: 1)
        check(workspace.state.displayedPage == DisplayedPage(anchorWindow: ids[1], columnCount: 3),
              "fixture: the pan leaves the display on the page that starts at the second column "
                  + "(page=\(String(describing: workspace.state.displayedPage)))")

        let pageStart = engine.layoutGeometry(workspace.state, monitor: external).boxes[ids[1]]?.x ?? 0
        workspace.state.displayedPage = DisplayedPage(anchorWindow: ids[0], columnCount: 3)
        workspace.state.viewport = pageStart + 60
        check(Model.displayedPageValid(workspace.state, policy: engine.modelPolicy(on: external.id)),
              "fixture: the record the viewport has moved past is a valid page")
        let staleBox = engine.layoutGeometry(workspace.state, monitor: external).boxes[ids[0]]
        check(staleBox.map { $0.x + $0.width <= workspace.state.viewport } == true,
              "fixture: the stored anchor's column is off the viewport")

        engine.focusedWindowID = ids[2]
        engine.relayout(monitor: external, animated: false)

        let area = engine.tilingArea(for: external)
        check(workspace.state.focused == ids[2],
              "fixture: the acknowledgement ran (focused="
                  + "\(workspace.state.focused.map(String.init) ?? "nil"))")
        check(workspace.state.displayedPage == DisplayedPage(anchorWindow: ids[1], columnCount: 3),
              "the acknowledgement re-derives the page the viewport shows from the stored one "
                  + "(page=\(String(describing: workspace.state.displayedPage)))")
        check(near(workspace.state.viewport, pageStart),
              "the re-derived page starts at the viewport (viewport=\(workspace.state.viewport) "
                  + "pageStart=\(pageStart))")
        let shown = Set(engine.lastApplied.filter { _, box in
            box.x + box.width > area.x + 1 && box.x < area.x + area.width - 1
        }.keys)
        check(shown == Set(ids[1...3]),
              "the frames written show the page's three columns and no other "
                  + "(shown=\(shown.sorted()))")
        check(engine.lastApplied[ids[1]].map { near($0.x, area.x) } == true,
              "the written frames start the page at the area's edge "
                  + "(start=\(String(describing: engine.lastApplied[ids[1]]?.x)) area=\(area.x))")
        engine.focusController.cancelPendingFocus()
    }

    mutating func focusAcknowledgementKeepsTheNarrowerPageOfASpanningWorkspace() {
        let internalDisplay = Self.isolatedDisplay(917, x: 100_000)
        let external = Self.isolatedDisplay(918, x: 101_000)
        let elsewhere = Self.isolatedRecord(996_921, on: internalDisplay, space: 7)
        let ids = (0..<6).map { 996_931 + WindowId($0) }

        var config = Config()
        config.visibleColumns = 2
        let engine = Self.isolatedEngine(config: config, monitors: [internalDisplay, external], clock: { 1_000 })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [internalDisplay.id: 7, external.id: 7]
        Self.scriptedPlatform(of: engine).pointer = { Point(x: external.frame.x + 100, y: 100) }
        engine.stateWriter = StateWriter { _ in true }
        engine.catalog.register(elsewhere)
        engine.store.activeWorkspace(for: internalDisplay.id)!.state =
            WorkspaceState(columns: [[elsewhere.windowID]], focused: elsewhere.windowID)
        for id in ids {
            let record = Self.isolatedRecord(id, on: external, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: external.id)!
        workspace.state = WorkspaceState(columns: [[ids[0]], [ids[1]]], focused: nil)
        engine.focusedWindowID = ids[0]
        engine.relayout(monitor: external, animated: false)
        for (id, column, slot) in [(ids[2], 0, 0), (ids[3], 0, 2), (ids[4], 1, 1)] {
            Model.insert(
                &workspace.state, id,
                Insertion(column: column, slot: slot, vertical: true),
                policy: engine.modelPolicy(on: external.id)
            )
        }
        let area = engine.tilingArea(for: external)
        let profile = Model.groupVisiblePage(
            &workspace.state,
            policy: engine.modelPolicy(on: external.id),
            geometry: engine.layoutGeometry(workspace.state, monitor: external),
            viewport: workspace.state.viewport,
            areaWidth: area.width
        )
        if let profile {
            Model.resizeGroupBoundary(
                &workspace.state,
                group: profile,
                horizontal: true,
                localColumn: 0,
                boundary: 0,
                deltaPixels: max(area.width - config.innerGap, 1) * 0.4,
                area: Box(x: 0, y: 0, width: area.width, height: area.height),
                gap: config.innerGap,
                snap: true
            )
        }
        engine.relayout(monitor: external, animated: false)
        engine.focusedWindowID = elsewhere.windowID
        engine.setColumns(.count(3), monitorID: external.id)
        Model.insert(&workspace.state, ids[5], nil, policy: engine.modelPolicy(on: external.id))
        engine.relayout(monitor: external, animated: false)
        let geometry = engine.layoutGeometry(workspace.state, monitor: external)
        check(Model.pageAtViewport(
            workspace.state,
            policy: engine.modelPolicy(on: external.id),
            geometry: geometry,
            viewport: workspace.state.viewport,
            areaWidth: area.width,
            direction: 0
        ) == nil, "fixture: the spanning workspace derives no page through the viewport rule")
        check(workspace.state.displayedPage == DisplayedPage(anchorWindow: ids[0], columnCount: 2),
              "fixture: the chord and the landing keep the narrower page "
                  + "(page=\(String(describing: workspace.state.displayedPage)))")

        engine.focusedWindowID = ids[2]
        engine.relayout(monitor: external, animated: false)

        check(workspace.state.focused == ids[2],
              "fixture: the acknowledgement ran (focused="
                  + "\(workspace.state.focused.map(String.init) ?? "nil"))")
        check(workspace.state.displayedPage == DisplayedPage(anchorWindow: ids[0], columnCount: 2),
              "the acknowledgement keeps the valid page the viewport rule derives none for "
                  + "(page=\(String(describing: workspace.state.displayedPage)))")
        let widths = [ids[2], ids[5]].compactMap { engine.lastApplied[$0]?.width }
        check(widths.count == 2 && widths[0] > widths[1],
              "the kept page's profile still gives the columns the split boundary's widths "
                  + "(widths=\(widths))")
        engine.focusController.cancelPendingFocus()
    }

    mutating func pointerAnchorSurvivesDensityDecrease() {
        let internalDisplay = Self.isolatedDisplay(903, x: 100_000)
        let external = Self.isolatedDisplay(904, x: 101_000)
        var now: CFAbsoluteTime = 1_000
        let engine = Self.isolatedEngine(config: Config(), monitors: [internalDisplay, external], clock: { now })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [internalDisplay.id: 7, external.id: 7]
        Self.scriptedPlatform(of: engine).pointer = { Point(x: external.frame.x + 100, y: 100) }
        engine.stateWriter = StateWriter { _ in true }
        let elsewhere = Self.isolatedRecord(997_601, on: internalDisplay, space: 7)
        engine.catalog.register(elsewhere)
        engine.store.activeWorkspace(for: internalDisplay.id)!.state =
            WorkspaceState(columns: [[elsewhere.windowID]], focused: elsewhere.windowID)
        let ids = (0..<6).map { 997_611 + WindowId($0) }
        for id in ids {
            let record = Self.isolatedRecord(id, on: external, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: external.id)!
        workspace.state = WorkspaceState(columns: ids.map { [$0] }, focused: nil)

        engine.setColumns(.count(3), monitorID: external.id)
        for _ in 0..<(ids.count - engine.visibleColumns(on: external.id)) {
            now += 1
            engine.pan(monitorID: external.id, direction: 1)
        }
        check(workspace.state.displayedPage?.anchorWindow == ids[3],
              "fixture: the external display shows a three-column last page")

        engine.focusedWindowID = elsewhere.windowID
        engine.setColumns(.count(2), monitorID: external.id)

        let viewport = workspace.state.viewport
        let written = engine.lastApplied
        let area = engine.tilingArea(for: external)
        let shown = Set(written.filter { _, box in
            box.x + box.width > area.x + 1 && box.x < area.x + area.width - 1
        }.keys)
        check(shown == Set(ids[2...3]),
              "fixture: the density drop keeps the columns the user was reading (shown=\(shown.sorted()))")

        engine.focus(direction: .right)

        let anchor = engine.focusedWindowID
        check(anchor.map(shown.contains) == true,
              "the anchor is a window whose written frame was already on screen "
                  + "(engine.focusedWindowID=\(anchor.map(String.init) ?? "nil") shown=\(shown.sorted()))")
        check(engine.lastApplied == written,
              "the direction chord after a density drop leaves every written frame in place")
        check(near(workspace.state.viewport, viewport),
              "the stored viewport stays on the page the user was reading")
        engine.focusController.cancelPendingFocus()
    }

    mutating func reloadConfigKeepsTheDisplayedPage() {
        let internalDisplay = Self.isolatedDisplay(905, x: 100_000)
        let external = Self.isolatedDisplay(906, x: 101_000)
        var now: CFAbsoluteTime = 1_000
        var config = Config()
        config.visibleColumns = 3
        let engine = Self.isolatedEngine(config: config, monitors: [internalDisplay, external], clock: { now })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [internalDisplay.id: 7, external.id: 7]
        Self.scriptedPlatform(of: engine).pointer = { Point(x: external.frame.x + 100, y: 100) }
        engine.stateWriter = StateWriter { _ in true }
        let elsewhere = Self.isolatedRecord(998_501, on: internalDisplay, space: 7)
        engine.catalog.register(elsewhere)
        engine.store.activeWorkspace(for: internalDisplay.id)!.state =
            WorkspaceState(columns: [[elsewhere.windowID]], focused: elsewhere.windowID)
        let ids = (0..<6).map { 998_401 + WindowId($0) }
        for id in ids {
            let record = Self.isolatedRecord(id, on: external, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: external.id)!
        workspace.state = WorkspaceState(columns: ids.map { [$0] }, focused: ids[3])

        check(engine.visibleColumns(on: external.id) == engine.config.visibleColumns,
              "fixture: the display follows the config default density")
        for _ in 0..<(ids.count - engine.config.visibleColumns) {
            now += 1
            engine.pan(monitorID: external.id, direction: 1)
        }
        check(workspace.state.displayedPage?.anchorWindow == ids[3],
              "fixture: the display shows a three-column last page")
        let grouped = Model.groupVisiblePage(
            &workspace.state,
            policy: engine.modelPolicy(on: external.id),
            geometry: engine.layoutGeometry(workspace.state, monitor: external),
            viewport: workspace.state.viewport,
            areaWidth: engine.tilingArea(for: external).width
        )
        check(grouped != nil && workspace.state.pageGroups.first?.columnShares.count == 3,
              "fixture: the visible page carries a three-column page group")

        engine.focusedWindowID = elsewhere.windowID
        var reloaded = engine.config
        reloaded.visibleColumns = 2
        engine.reloadConfig(reloaded)

        check(engine.visibleColumns(on: external.id) == 2,
              "fixture: the reload lowers the default density")
        let geometry = engine.layoutGeometry(workspace.state, monitor: external)
        let area = engine.tilingArea(for: external)
        let page = workspace.state.displayedPage
        check(page?.columnCount == 2,
              "the reload records the page the viewport shows (page=\(String(describing: page)))")
        let pageStart = page.flatMap { geometry.boxes[$0.anchorWindow]?.x }
        let viewport = workspace.state.viewport
        check(pageStart.map { near($0, viewport) } == true,
              "the recorded page starts at the stored viewport (start=\(String(describing: pageStart)))")
        let pageAnchor = page.flatMap { engine.lastApplied[$0.anchorWindow] }
        check(pageAnchor.map { $0.x + $0.width > area.x && $0.x < area.x + area.width } == true,
              "the recorded page's anchor is a window the user can see "
                  + "(written=\(String(describing: pageAnchor)))")

        let written = engine.lastApplied
        let shown = Set(written.filter { _, box in
            box.x + box.width > area.x + 1 && box.x < area.x + area.width - 1
        }.keys)
        engine.focus(direction: .right)

        let anchor = engine.focusedWindowID
        check(anchor.map(shown.contains) == true,
              "the pointer anchor after the reload is a window already on screen "
                  + "(anchor=\(anchor.map(String.init) ?? "nil") shown=\(shown.sorted()))")
        check(engine.lastApplied == written,
              "the chord after the reload leaves every written frame in place")
        check(near(workspace.state.viewport, viewport),
              "the stored viewport stays on the page the user was reading")
        engine.focusController.cancelPendingFocus()
    }

    mutating func switchAnchorLandsOnTheVisiblePage() {
        let monitor = Self.isolatedDisplay(905, x: 100_000)
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        Self.scriptedPlatform(of: engine).pointer = { Point(x: monitor.frame.x + 100, y: 100) }
        engine.stateWriter = StateWriter { _ in true }
        let home = Self.isolatedRecord(997_701, on: monitor, space: 7)
        home.offScreen = false
        engine.catalog.register(home)
        let parked: [WindowId] = (0..<6).map { 997_711 + WindowId($0) }
        for id in parked {
            let record = Self.isolatedRecord(id, on: monitor, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let homeWorkspace = engine.store.activeWorkspace(for: monitor.id)!
        homeWorkspace.state = WorkspaceState(columns: [[home.windowID]], focused: home.windowID)
        engine.focusedWindowID = home.windowID
        let destination = engine.store.ensureWorkspace(id: 3, for: monitor.id)!
        destination.state = WorkspaceState(columns: parked.map { [$0] }, focused: nil)

        let pageX = engine.layoutGeometry(destination.state, monitor: monitor).boxes[parked[2]]!.x
        destination.state.viewport = pageX
        destination.state.displayedPage = DisplayedPage(anchorWindow: parked[2], columnCount: 2)
        let snapshot = engine.snapshotForPersistence()
        check(StatePersistence.isValid(snapshot), "fixture: the saved state is valid")
        let restored = StatePersistence.liveFiltered(
            snapshot, liveIds: Set(parked.filter { $0 != parked[2] } + [home.windowID])
        )
        destination.state = restored.monitors[0].workspaces.first { $0.id == 3 }!.state
        check(
            destination.state.displayedPage == nil && near(destination.state.viewport, pageX),
            "fixture: the dead page anchor clears the page and keeps the saved viewport"
        )

        engine.switchToWorkspace(target: .id(3), monitorID: monitor.id, forceInstant: true)
        let area = engine.tilingArea(for: monitor)
        let focused = engine.focusedWindowID
        let frame = focused.flatMap { engine.lastApplied[$0] }
        check(
            frame.map { $0.visibleWithinWidth(of: area) } ?? false,
            "the switch anchor holds a window the user can see: focused="
                + "\(focused.map(String.init) ?? "nil") frame=\(String(describing: frame)) "
                + "area=\(area)"
        )

        let viewport = destination.state.viewport
        engine.focus(direction: .right)
        check(
            near(destination.state.viewport, viewport),
            "the chord after the switch stays on the page the user was reading: "
                + "before=\(viewport) after=\(destination.state.viewport)"
        )
        engine.focusController.cancelPendingFocus()
    }

    mutating func aColumnInsertedAtTheLeftOfTheShownOnesShowsWithTheShownOnes() {
        let monitor = Self.isolatedDisplay(984, x: 984_000)
        let left = WindowId(984_001), shown = WindowId(984_002), right = WindowId(984_003)
        let fixture = Self.creationFixture(
            monitors: [monitor], tiled: [left, shown, right],
            pointer: Point(x: monitor.frame.x + 500, y: 400))
        let engine = fixture.engine
        let workspace = fixture.workspace
        _ = engine.pan(monitorID: monitor.id, direction: 1)
        let before = Self.shownColumns(workspace, of: engine, on: monitor)
        let inserted = WindowId(984_004)
        engine.catalog.register(Self.record(
            windowID: inserted, pid: fixture.parent.pid, ownerName: fixture.parent.ownerName,
            title: "inserted", classification: .tiled, frame: Box()))
        engine.applyInsertion(Insertion(column: 1, slot: 0), for: inserted, monitor: monitor)
        let after = Self.shownColumns(workspace, of: engine, on: monitor)
        check(workspace.state.columns == [[left], [inserted], [shown], [right]],
              "fixture: the column is inserted before the first shown one (columns \(workspace.state.columns))")
        check(before == [[shown], [right]] && after == [[inserted], [shown]],
              "a column inserted at the left of the shown ones shows beside the window that was shown first, with no scroll to the parked one (shown before \(before), after \(after), viewport \(workspace.state.viewport))")
    }
}

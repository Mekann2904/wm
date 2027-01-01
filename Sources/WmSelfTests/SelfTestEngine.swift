import AppKit
import Foundation
import WmCore
import WmDarwin
import WmKernel
import WmRuntime

extension SelfTest {

    mutating func enginePanAnchoringAndFloatingPreservation() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let policy = LayoutPolicy(visibleColumns: 2)

        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        for index in 0..<5 {
            Model.insert(&workspace.state, WindowId(index + 1), nil, policy: policy)
        }
        engine.pan(monitorID: monitor.id, direction: 1)
        check(near(workspace.state.viewport, 492.5), "pan +1 anchors on the page column")
        engine.pan(monitorID: monitor.id, direction: 1)
        check(near(workspace.state.viewport, 985), "pan +1 anchors the next page")
        engine.pan(monitorID: monitor.id, direction: 1)
        check(near(workspace.state.viewport, 1477.5), "pan +1 clamps onto the last page")
        engine.pan(monitorID: monitor.id, direction: -1)
        check(near(workspace.state.viewport, 985), "pan -1 anchors the previous page")
        engine.pan(monitorID: monitor.id, direction: -1, steps: 2)
        check(near(workspace.state.viewport, 0), "batched pan -2 equals two discrete pans")

        var aligned = true
        let targets = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        if targets.isEmpty {
            aligned = false
        }
        for (_, box) in targets {
            if box.x != box.x.rounded() || box.y != box.y.rounded()
                || box.width != box.width.rounded() || box.height != box.height.rounded()
            {
                aligned = false
            }
        }
        check(aligned, "applied target boxes are pixel-aligned")

        let switchEngine = Self.isolatedEngine(config: config, monitors: [monitor])
        _ = switchEngine.store.selectWorkspace(id: 2, for: monitor.id)
        switchEngine.store.setActiveWorkspace(index: 0, for: monitor.id)
        switchEngine.store.workspaces(for: monitor.id)[0].floating[77] = Box(
            x: 10, y: 10, width: 100, height: 100
        )
        switchEngine.switchWorkspace(monitorID: monitor.id, toIndex: 1)
        check(
            switchEngine.floatingAssignment(of: 77)?.index == 0,
            "floating windows keep their workspace across a switch"
        )
    }

    mutating func overviewFloatingDropClampsIntoTheTilingArea() {
        let monitor = Self.isolatedDisplay(906, x: 0)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let record = Self.isolatedRecord(997_611, on: monitor, space: 7)
        record.offScreen = false
        record.tilingMode = .userFloating
        engine.catalog.register(record)
        let id = record.windowID
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.floating[id] = record.frame

        let area = engine.tilingArea(for: monitor)
        let drop = Point(x: area.width * 0.9, y: area.height * 0.9)
        check(
            engine.overviewDrop(id: id, into: Self.workspaceAddress(engine, monitor.id, 0), contentPoint: drop),
            "fixture: the floating overview drop is accepted"
        )

        let saved = workspace.floating[id] ?? Box()
        check(
            area.x <= saved.x && area.y <= saved.y
                && saved.x + saved.width <= area.x + area.width
                && saved.y + saved.height <= area.y + area.height,
            "a floating overview drop stores a frame inside the tiling area"
        )
        check(
            engine.floatingDropContentBox(
                for: record, monitor: monitor, contentPoint: drop, contentWidth: area.width)
                == Box(
                    x: saved.x - area.x, y: saved.y - area.y,
                    width: saved.width, height: saved.height
                ),
            "the overview outline draws the frame the floating drop commits"
        )
        check(
            engine.lastApplied[id] == saved,
            "the drop writes the frame it stored, not the raw drop point"
        )

        _ = engine.publishBoxes(monitor: monitor, animated: false)
        check(
            engine.lastApplied[id] == saved,
            "the dropped floating frame survives the next publication"
        )
        engine.focusController.cancelPendingFocus()
    }

    /// A float dropped on a page the panned card does not show lands inside the tiling area.
    mutating func overviewFloatingDropOntoAHiddenPageStaysInsideTheArea() {
        var config = Config()
        config.visibleColumns = 1
        let monitor = Self.isolatedDisplay(908, x: 0)
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let policy = LayoutPolicy(visibleColumns: 1)
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        Model.insert(&workspace.state, WindowId(997_631), nil, policy: policy)
        Model.insert(&workspace.state, WindowId(997_633), nil, policy: policy)
        let record = Self.isolatedRecord(997_632, on: monitor, space: 7)
        record.offScreen = false
        record.tilingMode = .userFloating
        record.frame = Box(x: 500, y: 100, width: 300, height: 200)
        engine.catalog.register(record)
        let id = record.windowID
        let area = engine.tilingArea(for: monitor)
        workspace.floating[id] = record.frame
        workspace.state.viewport = area.width
        let contentWidth = engine.overviewWorkspaces(monitorID: monitor.id)!.workspaces[0].contentWidth
        let content = engine.floatingDropContentBox(
            for: record, monitor: monitor, contentPoint: Point(x: 100, y: 100), contentWidth: contentWidth)
        check(content.x >= 0 && content.x < area.width, "fixture: the drop points at the first page")
        check(
            engine.overviewDrop(
                id: id, into: Self.workspaceAddress(engine, monitor.id, 0), contentPoint: Point(x: 100, y: 100)),
            "the floating drop is accepted"
        )
        let saved = workspace.floating[id] ?? Box()
        check(
            saved.x >= area.x && saved.x + saved.width <= area.x + area.width && engine.lastApplied[id] == saved,
            "the landed float lies inside the tiling area (got \(saved), area \(area))"
        )
    }

    mutating func overviewFloatingDropFollowsThePannedPage() {
        var config = Config()
        config.visibleColumns = 1
        let monitor = Self.isolatedDisplay(907, x: 0)
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let policy = LayoutPolicy(visibleColumns: 1)
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        Model.insert(&workspace.state, WindowId(997_621), nil, policy: policy)
        Model.insert(&workspace.state, WindowId(997_623), nil, policy: policy)
        let record = Self.isolatedRecord(997_622, on: monitor, space: 7)
        record.offScreen = false
        record.tilingMode = .userFloating
        record.frame = Box(x: 500, y: 100, width: 300, height: 200)
        engine.catalog.register(record)
        let id = record.windowID
        let area = engine.tilingArea(for: monitor)
        workspace.floating[id] = record.frame
        workspace.state.viewport = area.width
        check(
            engine.overviewWorkspaces(monitorID: monitor.id)!.workspaces[0].floatingBoxes[id]!.x
                == record.frame.x - area.x + area.width,
            "a floating window is drawn over the page it covers, not over the first page"
        )
        let contentWidth = engine.overviewWorkspaces(monitorID: monitor.id)!.workspaces[0].contentWidth
        let content = engine.floatingDropContentBox(
            for: record, monitor: monitor, contentPoint: Point(x: 1500, y: 100), contentWidth: contentWidth)
        check(
            content.x == 1460 && content.y == 80,
            "a floating drop on a later page keeps the page's content point (got \(content))"
        )
        check(
            engine.overviewDrop(
                id: id, into: Self.workspaceAddress(engine, monitor.id, 0), contentPoint: Point(x: 1500, y: 100)),
            "fixture: the floating overview drop is accepted"
        )
        let saved = workspace.floating[id] ?? Box()
        check(
            saved.x == area.x + 1460 - area.width && saved.y == area.y + 80
                && engine.lastApplied[id] == saved,
            "the dropped floating window lands under the cursor on the visible page (got \(saved))"
        )
        engine.focusController.cancelPendingFocus()
    }

    mutating func overviewCommitSelectionSwitchesWorkspace() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let policy = LayoutPolicy(visibleColumns: 2)

        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        _ = engine.store.selectWorkspace(id: 2, for: monitor.id)
        engine.store.setActiveWorkspace(index: 0, for: monitor.id)
        for id in [WindowId(1), WindowId(2)] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    ownerName: "Test",
                    title: "",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let workspaces = engine.store.workspaces(for: monitor.id)
        Model.insert(&workspaces[0].state, WindowId(1), nil, policy: policy)
        Model.insert(&workspaces[1].state, WindowId(2), nil, policy: policy)

        engine.commitOverviewSelection(WindowId(2))
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == 1,
            "overview commit switches the clicked window's workspace to the front"
        )
        check(
            engine.focusedWindowID == WindowId(2),
            "overview commit focuses the clicked window, not the previous one"
        )
        check(
            engine.store.workspaces(for: monitor.id)[1].state.focused == WindowId(2),
            "overview commit remembers the click as the workspace's focus anchor"
        )

        engine.commitOverviewSelection(WindowId(1))
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == 0,
            "overview commit switches back when the click targets another workspace"
        )
        check(
            engine.focusedWindowID == WindowId(1),
            "overview commit focuses the clicked window on switch-back"
        )
    }

    mutating func followMouseTargetsSurviveAcrossMonitors() {
        let first = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let second = MonitorInfo(
            id: 2,
            workArea: Box(x: 1000, y: 0, width: 1000, height: 800),
            frame: Box(x: 1000, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let engine = Self.isolatedEngine(config: config, monitors: [first, second])
        for id in [WindowId(1), WindowId(2), WindowId(3)] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    ownerName: "Test",
                    title: "",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let policy = LayoutPolicy(visibleColumns: 2)
        let firstWorkspace = engine.store.workspaces(for: first.id)[0]
        Model.insert(&firstWorkspace.state, WindowId(1), nil, policy: policy)
        let secondWorkspace = engine.store.workspaces(for: second.id)[0]
        Model.insert(&secondWorkspace.state, WindowId(2), nil, policy: policy)

        engine.relayoutAll(animated: false)
        check(
            engine.lastLayoutBoxes[WindowId(1)] != nil,
            "relayoutAll keeps the FIRST monitor's target boxes (follow-mouse hit source)"
        )
        check(
            engine.lastLayoutBoxes[WindowId(2)] != nil,
            "relayoutAll keeps the LAST monitor's target boxes"
        )

        Model.insert(&secondWorkspace.state, WindowId(3), nil, policy: policy)
        engine.relayout(monitor: second, animated: false)
        check(
            engine.lastLayoutBoxes[WindowId(1)] != nil,
            "republishing one monitor leaves the other monitor's boxes alone"
        )
        check(
            engine.lastLayoutBoxes[WindowId(3)] != nil,
            "republishing a monitor adds its new windows"
        )
    }

    mutating func panKeepsWindowSizeAcrossSlots() {
        check(
            Engine.alignBoxPreservingSize(Box(x: 502.5, y: 0, width: 497.5, height: 800)).width == 498,
            "size-preserving alignment rounds width, not edges"
        )

        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        for index in 0..<3 {
            Model.insert(&workspace.state, WindowId(index + 1), nil, policy: LayoutPolicy(visibleColumns: 2))
        }

        func visibleWidths() -> [Double] {
            engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
                .values.map(\.width).sorted()
        }

        let pageOne = visibleWidths()
        engine.pan(monitorID: monitor.id, direction: 1)
        let pageTwo = visibleWidths()

        check(
            pageOne.allSatisfy { $0 == 488 } && pageTwo.allSatisfy { $0 == 488 },
            "window width is slot-independent (no 1px resize re-render on pan)"
        )
    }

    mutating func outerGapInsetsTiling() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let policy = LayoutPolicy(visibleColumns: 2)

        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(1), nil, policy: policy)

        let single = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[WindowId(1)]
        check(
            single != nil && single!.x == 10 && single!.y == 10
                && near(single!.width, 980) && near(single!.height, 780),
            "gaps_out insets the tiled window from every work-area edge"
        )
        let logical = engine.layoutGeometry(workspace.state, monitor: monitor).boxes[WindowId(1)]
        check(
            logical != nil && logical!.x == 0 && logical!.y == 0
                && near(logical!.width, 980),
            "layout geometry is tiling-area-relative"
        )

        Model.insert(&workspace.state, WindowId(2), nil, policy: policy)
        let boxes = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        let first = boxes[WindowId(1)]
        let second = boxes[WindowId(2)]
        check(
            first != nil && second != nil && near(second!.x - (first!.x + first!.width), 5),
            "gaps_in still separates adjacent columns"
        )

        config.outerGap = 0
        let flush = Self.isolatedEngine(config: config, monitors: [monitor])
        let flushWorkspace = flush.store.workspaces(for: monitor.id)[0]
        Model.insert(&flushWorkspace.state, WindowId(1), nil, policy: policy)
        let frame = flush.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[WindowId(1)]
        check(
            frame != nil && frame!.x == 0 && frame!.y == 0
                && near(frame!.width, 1000) && near(frame!.height, 800),
            "outer-gap = 0 tiles edge to edge"
        )
    }

    mutating func insertionDestinationRules() {
        let first = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 38, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 900)
        )
        let second = MonitorInfo(
            id: 2,
            workArea: Box(x: 1000, y: 38, width: 1000, height: 800),
            frame: Box(x: 1000, y: 0, width: 1000, height: 900)
        )
        let monitors = [first, second]

        let overSecond = Engine.insertionDestination(
            point: Point(x: 1500, y: 400), preferred: nil, monitors: monitors
        )
        check(overSecond?.monitor.id == 2 && overSecond!.planByPointer, "no hint: pointer decides the monitor and plans")

        let menuBar = Engine.insertionDestination(
            point: Point(x: 500, y: 10), preferred: nil, monitors: monitors
        )
        check(menuBar?.monitor.id == 1 && menuBar!.planByPointer, "no hint: frame fallback finds the monitor")

        let noPointer = Engine.insertionDestination(point: nil, preferred: nil, monitors: monitors)
        check(noPointer?.monitor.id == 1 && !(noPointer?.planByPointer ?? true), "no hint: nil pointer appends on the first monitor")

        let onHint = Engine.insertionDestination(
            point: Point(x: 1500, y: 400), preferred: second, monitors: monitors
        )
        check(onHint?.monitor.id == 2 && onHint!.planByPointer, "hint: pointer on the hinted monitor plans")
        let foreign = Engine.insertionDestination(
            point: Point(x: 500, y: 400), preferred: second, monitors: monitors
        )
        check(foreign?.monitor.id == 2 && !(foreign?.planByPointer ?? true), "hint: foreign-monitor pointer appends without planning")
        let hintNoPointer = Engine.insertionDestination(point: nil, preferred: first, monitors: monitors)
        check(hintNoPointer?.monitor.id == 1 && !(hintNoPointer?.planByPointer ?? true), "hint: nil pointer appends")

        check(Engine.insertionDestination(point: nil, preferred: nil, monitors: []) == nil, "no monitors: no destination")
    }
    mutating func dropPlanContextMapping() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        for index in 0..<5 {
            Model.insert(&workspace.state, WindowId(index + 1), nil, policy: LayoutPolicy(visibleColumns: 2))
        }
        workspace.state.viewport = 492.5

        let context = engine.dropPlanContext(monitor: monitor, workspaceIndex: 0)
        check(near(context.viewport, 492.5), "drop context carries the resolved viewport")
        check(near(context.dropArea.x, 492.5), "drop area shifts into content coordinates")
        check(
            near(context.contentPoint(Point(x: 10, y: 20)).x, 502.5)
                && context.contentPoint(Point(x: 10, y: 20)).y == 20,
            "content point mapping applies the viewport to x only"
        )
        check(near(context.targets[2]?.x ?? -1, 502.5), "first visible target maps back to its content x")
        check(near(context.targets[3]?.x ?? -1, 995.5), "second visible target maps back to its content x (pixel-aligned)")
        check(context.targets.count == 2, "only the columns on the displayed page have planning targets")
        check(context.targets[1] == nil, "the off-page column has no planning target")
    }

    mutating func dropPlanOffersOnlyOnPageColumns() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let policy = LayoutPolicy(visibleColumns: 2)
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        for index in 0..<3 {
            Model.insert(&workspace.state, WindowId(index + 1), nil, policy: policy)
        }
        engine.focusedWindowID = 3
        workspace.state.focused = 3
        engine.pan(monitorID: monitor.id, direction: 1)

        let context = engine.dropPlanContext(monitor: monitor, workspaceIndex: 0)
        check(context.targets[1] == nil, "the off-page column has no planning target")
        check(
            context.targets[2] != nil && context.targets[3] != nil,
            "the two columns on the displayed page have planning targets"
        )

        let corner = context.contentPoint(
            Point(x: monitor.workArea.x + 0.5, y: monitor.workArea.y + monitor.workArea.height - 5)
        )
        guard
            let planned = Model.planInsertion(
                workspace.state, context.targets, corner, dropArea: context.dropArea
            )
        else {
            check(false, "the work area's bottom-left corner is inside the drop area and plans")
            return
        }
        check(
            planned.referenceColumn == 1,
            "the corner plans against the visible pane, not off-page column 0"
        )
        var dropped = workspace.state
        Model.insert(&dropped, 4, planned, policy: policy)
        check(
            dropped.columns.map { $0.first } == [1, 4, 2, 3],
            "the new window's stored slot sits beside the visible pane 2, not the parked pane 1"
        )

        let betweenPanes = context.contentPoint(Point(x: 500, y: 400))
        let snapped = Model.planInsertion(
            workspace.state, context.targets, betweenPanes, dropArea: context.dropArea
        )
        check(
            snapped?.referenceColumn == 1 && snapped?.column == 2 && snapped?.vertical == false,
            "a release between the visible panes snaps to the nearer pane's edge (the nearest-pane fallback, not the parked filter)"
        )

        workspace.state.viewport = 470
        let pinned = engine.dropPlanContext(monitor: monitor, workspaceIndex: 0, pinViewport: true)
        check(near(pinned.viewport, 470), "the pinned viewport is not re-anchored")
        check(
            near(pinned.targets[1]?.x ?? -1, 10),
            "the partly visible column keeps its slot as the target"
        )
    }

    mutating func dropPlanOffersTheZenTargetAlone() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let policy = LayoutPolicy(visibleColumns: 2)

        func fixture() -> (Engine, Workspace) {
            let engine = Self.isolatedEngine(config: config, monitors: [monitor])
            let workspace = engine.store.workspaces(for: monitor.id)[0]
            for index in 0..<3 {
                let id = WindowId(index + 1)
                engine.catalog.register(
                    WindowRecord(
                        windowID: id,
                        pid: 111,
                        ownerName: "Test",
                        title: "window \(id)",
                        classification: .tiled,
                        frame: Box(x: 0, y: 0, width: 100, height: 100)
                    )
                )
                Model.insert(&workspace.state, id, nil, policy: policy)
            }
            engine.focusedWindowID = 3
            workspace.state.focused = 3
            engine.pan(monitorID: monitor.id, direction: 1)
            return (engine, workspace)
        }

        let (onPage, onPageWorkspace) = fixture()
        let pins = StaticLayoutPins(precedence: 1)
        onPage.pins.add(pins)
        pins.pin = LayoutPin(window: 3, solitary: true, releasedByPan: true)
        check(onPage.layoutPin(monitor: monitor.id, workspaceIndex: 0)?.solitary == true, "the solitary pin holds the window on the displayed page")
        let context = onPage.dropPlanContext(monitor: monitor, workspaceIndex: 0)
        check(
            Set(context.targets.keys) == [3],
            "a solitary pin offers the centered pane as the only planning target"
        )
        let corner = context.contentPoint(
            Point(x: monitor.workArea.x + 0.5, y: monitor.workArea.y + monitor.workArea.height - 5)
        )
        if let planned = Model.planInsertion(
            onPageWorkspace.state, context.targets, corner, dropArea: context.dropArea
        ) {
            check(
                planned.referenceColumn == 2 && !planned.vertical,
                "a drop at the parking corner plans against the centered pane"
            )
            var dropped = onPageWorkspace.state
            Model.insert(&dropped, 4, planned, policy: policy)
            check(
                dropped.columns.map { $0.first } == [1, 2, 4, 3],
                "the new window's stored slot sits beside the centered pane"
            )
        } else {
            check(false, "the work area's parking corner is inside the drop area and plans")
        }

        let (offPage, _) = fixture()
        offPage.pan(monitorID: monitor.id, direction: -1)
        let before = offPage.dropPlanContext(monitor: monitor, workspaceIndex: 0)
        check(
            before.targets[3] == nil,
            "fixture: the focused window's column is off the displayed page"
        )
        let offPagePins = StaticLayoutPins(precedence: 1)
        offPage.pins.add(offPagePins)
        offPagePins.pin = LayoutPin(window: 3, solitary: true, releasedByPan: true)
        check(offPage.layoutPin(monitor: monitor.id, workspaceIndex: 0)?.solitary == true, "the solitary pin holds the window whose slot was parked")
        let parkedContext = offPage.dropPlanContext(monitor: monitor, workspaceIndex: 0)
        check(
            Set(parkedContext.targets.keys) == [3],
            "a zen window whose slot was parked is still the only planning target"
        )
    }

    mutating func dropPlanKeepsTheMaximizedTarget() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        for index in 0..<5 {
            Model.insert(
                &workspace.state, WindowId(index + 1), nil,
                policy: LayoutPolicy(visibleColumns: 2)
            )
        }
        workspace.state.viewport = 492.5
        let pins = StaticLayoutPins()
        engine.pins.add(pins)
        pins.pin = LayoutPin(window: 1, solitary: false, releasedByPan: false)

        let context = engine.dropPlanContext(monitor: monitor, workspaceIndex: 0)
        check(
            context.targets[1] != nil,
            "the pinned window is a planning target with its column off the page"
        )
        let onPinned = context.contentPoint(Point(x: 900, y: 400))
        let planned = Model.planInsertion(
            workspace.state, context.targets, onPinned, dropArea: context.dropArea
        )
        check(
            planned?.referenceColumn == 0 && planned?.column == 1,
            "a drop on the pinned window plans against its column"
        )
    }

    mutating func dropAnchorsThePageWithTheMonitorsDensity() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        struct Dropped {
            let page: DisplayedPage?
            let viewport: Double
            let droppedBox: Box?
            let anchorX: Double?
            let area: Box
        }
        func drop(configDefault: Int, density: Int) -> Dropped {
            var config = Config()
            config.visibleColumns = configDefault
            config.innerGap = 5
            config.outerGap = 10
            let engine = Self.isolatedEngine(config: config, monitors: [monitor], clock: { 1_000 })
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            engine.stateWriter = StateWriter { _ in true }
            let ids = (0..<6).map { 7_000 + WindowId($0) }
            for id in ids {
                let record = WindowRecord(
                    windowID: id, pid: 994_001,
                    ownerName: "density fixture", title: "", classification: .tiled,
                    frame: Box(x: 100, y: 100, width: 400, height: 400)
                )
                record.spaceID = 7
                record.offScreen = false
                engine.catalog.register(record)
            }
            let workspace = engine.store.activeWorkspace(for: monitor.id)!
            workspace.state = WorkspaceState(columns: ids.map { [$0] })
            engine.focusedWindowID = nil
            if density != configDefault {
                engine.setColumns(.count(density), monitorID: monitor.id)
            }
            let dragged = ids[0]
            Self.scriptedPlatform(of: engine).pointer = { Point(x: 900, y: 400) }
            engine.changes.beginDrag(dragged)
            engine.changes.interpretUserDrag(dragged)
            let page = workspace.state.displayedPage
            let geometry = engine.layoutGeometry(workspace.state, monitor: monitor)
            return Dropped(
                page: page,
                viewport: workspace.state.viewport,
                droppedBox: engine.lastApplied[dragged],
                anchorX: page.flatMap { geometry.boxes[$0.anchorWindow]?.x },
                area: engine.tilingArea(for: monitor)
            )
        }
        func checks(_ dropped: Dropped, density: Int, label: String) {
            check(
                dropped.page?.columnCount == density,
                "drop page: \(label) records the monitor's \(density)-column density"
            )
            check(
                dropped.anchorX.map { near($0, dropped.viewport) } ?? false,
                "drop page: \(label) leaves the viewport on the page's anchor"
            )
            check(
                dropped.droppedBox.map { near($0.x, dropped.area.x) } ?? false,
                "drop page: \(label) writes the dropped window at the page's first column"
            )
        }

        checks(drop(configDefault: 2, density: 2), density: 2, label: "at the config default")
        checks(drop(configDefault: 2, density: 3), density: 3, label: "above the config default")
        checks(drop(configDefault: 3, density: 2), density: 2, label: "below the config default")
    }

    mutating func overviewZoneDecisions() {
        let screen = Box(x: 0, y: 0, width: 1000, height: 800)
        let entered = InputController.overviewZoneTransition(
            point: Point(x: 500, y: 799), monitorFrames: [screen], armed: true
        )
        check(entered.trigger && !entered.armed, "hot zone: bottom-center entry toggles overview once")
        let held = InputController.overviewZoneTransition(
            point: Point(x: 510, y: 796), monitorFrames: [screen], armed: entered.armed
        )
        check(!held.trigger && !held.armed, "hot zone: remaining inside does not toggle repeatedly")
        let left = InputController.overviewZoneTransition(
            point: Point(x: 500, y: 400), monitorFrames: [screen], armed: held.armed
        )
        check(!left.trigger && left.armed, "hot zone: leaving rearms the next entry")
        let offCenter = InputController.overviewZoneTransition(
            point: Point(x: 100, y: 799), monitorFrames: [screen], armed: true
        )
        check(!offCenter.trigger, "hot zone: off-center bottom does not trigger")
        let edge = InputController.overviewZoneTransition(
            point: Point(x: 200, y: 799), monitorFrames: [screen], armed: true
        )
        check(edge.trigger, "hot zone: the zone's inner edge (600 pt wide, centered) triggers")
        let beyondEdge = InputController.overviewZoneTransition(
            point: Point(x: 199, y: 799), monitorFrames: [screen], armed: true
        )
        check(!beyondEdge.trigger && beyondEdge.armed, "hot zone: just outside the inner edge stays inert")
        let outside = InputController.overviewZoneTransition(
            point: Point(x: 1000, y: 800), monitorFrames: [screen], armed: true
        )
        check(!outside.trigger, "hot zone: coordinates beyond the frame do not trigger")
        let suppressed = InputController.overviewZoneTransition(
            point: Point(x: 500, y: 799), monitorFrames: [screen], armed: true, active: false
        )
        check(
            !suppressed.trigger && suppressed.armed,
            "hot zone: a system gesture overlay (Mission Control) suppresses the zone but stays armed"
        )
        let linked = InputController.overviewZoneAsk(entered, overviewLinked: true)
        check(linked.ask && !linked.armed, "hot zone: with an overview linked, the entry asks for a toggle")
        let unlinked = InputController.overviewZoneAsk(entered, overviewLinked: false)
        check(!unlinked.ask && !unlinked.armed, "hot zone: with no overview linked, the entry asks nobody and still disarms")
        let rearmed = InputController.overviewZoneAsk(left, overviewLinked: false)
        check(!rearmed.ask && rearmed.armed, "hot zone: leaving rearms with no overview linked too")
    }

    mutating func holdAndPointerMechanism() {
        func decision(
            keyDown: Bool,
            held: Bool,
            flags: CGEventFlags = [],
            keyCode: UInt16,
            spec: PluginHoldSpec?
        ) -> (eisuHeld: Bool, consume: Bool, request: Ipc.Request?) {
            InputController.eisuDecision(
                keyDown: keyDown, eisuHeld: held, flags: flags, keyCode: keyCode, spec: spec
            )
        }
        let pan = Ipc.Request(command: "pan", args: ["-1"])
        let hold = PluginHoldSpec(keyCode: 5, window: 0.25, request: { $0 == 0 ? pan : nil })
        let withoutSpec = decision(keyDown: true, held: false, keyCode: 5, spec: nil)
        let unknownKey = decision(keyDown: true, held: false, keyCode: 0, spec: nil)
        let withoutSpecUp = decision(keyDown: false, held: true, keyCode: 5, spec: nil)
        check(
            !withoutSpec.eisuHeld && !withoutSpec.consume && withoutSpec.request == nil
                && !unknownKey.eisuHeld && !unknownKey.consume && unknownKey.request == nil
                && !withoutSpecUp.eisuHeld && !withoutSpecUp.consume && withoutSpecUp.request == nil,
            "a hold with no spec does nothing: no key starts a hold and none is consumed"
        )
        let press = decision(keyDown: true, held: false, keyCode: 5, spec: hold)
        check(
            press.eisuHeld && press.consume && press.request == nil,
            "the hold key's keyDown starts the hold and is swallowed (a hold never switches the IME by itself)"
        )
        let mapped = decision(keyDown: true, held: true, keyCode: 0, spec: hold)
        check(
            mapped.eisuHeld && mapped.consume && mapped.request == pan,
            "a key the spec maps while the hold is down sends its request and is consumed"
        )
        let repeatKey = decision(keyDown: true, held: true, keyCode: 0, spec: hold)
        check(
            repeatKey.consume && repeatKey.request == pan,
            "autorepeat keyDown fires another request (holding a key keeps going)"
        )
        let unmapped = decision(keyDown: true, held: true, keyCode: 9, spec: hold)
        check(
            unmapped.eisuHeld && !unmapped.consume && unmapped.request == nil,
            "a key the spec does not map while the hold is down falls through to the app"
        )
        let modified = decision(keyDown: true, held: true, flags: .maskCommand, keyCode: 0, spec: hold)
        check(
            modified.eisuHeld && !modified.consume && modified.request == nil,
            "a modifier pressed with the hold leaves the hold running and the chord to the key map"
        )
        let release = decision(keyDown: false, held: true, keyCode: 5, spec: hold)
        check(
            !release.eisuHeld && !release.consume && release.request == nil,
            "the hold key's keyUp ends the hold"
        )
        let strayKeyUp = decision(keyDown: false, held: true, keyCode: 2, spec: hold)
        check(
            strayKeyUp.eisuHeld && !strayKeyUp.consume && strayKeyUp.request == nil,
            "keyUp of a key the spec maps passes through without breaking the hold"
        )
        check(
            InputController.eisuResendDecision(duration: 0.24, chordUsed: false, window: hold.window)
                && !InputController.eisuResendDecision(duration: 0.26, chordUsed: false, window: hold.window)
                && !InputController.eisuResendDecision(duration: 0.1, chordUsed: true, window: hold.window)
                && !InputController.eisuResendDecision(duration: nil, chordUsed: false, window: hold.window)
                && InputController.eisuResendDecision(duration: 0.25, chordUsed: false, window: hold.window),
            "a hold released inside its window with no key used re-posts the tap, and the window boundary itself counts as a tap"
        )
    }

    mutating func newSiblingFocusIsNotAnActivationEcho() {
        let monitor = Self.isolatedDisplay(916, x: 0)
        var now: CFAbsoluteTime = 1000
        var config = Config()
        config.visibleColumns = 3
        let engine = Self.isolatedEngine(config: config, monitors: [monitor], clock: { now })
        engine.stateWriter = StateWriter { _ in true }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        func open(_ id: WindowId) {
            let record = WindowRecord(windowID: id, pid: 994_441, ownerName: "App", title: "",
                                      classification: .tiled, frame: monitor.frame, createdAt: now)
            engine.catalog.register(record)
            workspace.state.columns.append([id])
        }
        open(1)
        open(2)
        now += 1
        _ = engine.requestFocus(1)
        engine.acknowledgeFocusReport(2, acknowledgeWorkspace: true, reveal: false)
        check(engine.focusedWindowID == 1, "an older sibling is still treated as an activation echo")
        now += 1
        open(3)
        engine.acknowledgeFocusReport(3, acknowledgeWorkspace: true, reveal: false)
        check(engine.focusedWindowID == 3 && workspace.state.focused == 3,
              "a new sibling keeps focus inside the previous activation's echo window")
    }

    mutating func activationEchoRules() {
        check(
            FocusArbiter.isEchoReport(reported: 10, intentID: 20, sameApp: true, expired: false),
            "echo: same-app different window before settle is ignored"
        )
        check(
            !FocusArbiter.isEchoReport(reported: 20, intentID: 20, sameApp: true, expired: false),
            "echo: the intended window itself is never classified as an echo"
        )
        check(
            !FocusArbiter.shouldClearIntentAfterReport(
                reported: 20, intentID: 20, sameApp: true, expired: false
            ),
            "echo: intended-window acknowledgement keeps the bounded late-echo shield"
        )
        check(
            !FocusArbiter.shouldClearIntentAfterReport(
                reported: 10, intentID: 20, sameApp: true, expired: false
            ),
            "echo: late same-app key-window report does not clear the shield"
        )
        check(
            FocusArbiter.shouldClearIntentAfterReport(
                reported: 10, intentID: 20, sameApp: false, expired: false
            ),
            "echo: cross-app report clears the shield as a genuine switch"
        )
        check(
            FocusArbiter.shouldClearIntentAfterReport(
                reported: 20, intentID: 20, sameApp: true, expired: true
            ),
            "echo: expired intent always clears"
        )
        check(
            FocusArbiter.shouldSuppressPointerTracking(hasIntent: true, expired: false),
            "handoff: stationary pointer timer is suppressed while focus intent is live"
        )
        check(
            !FocusArbiter.shouldSuppressPointerTracking(hasIntent: true, expired: true),
            "handoff: pointer timer resumes after intent deadline"
        )
        check(
            !FocusArbiter.isEchoReport(reported: 10, intentID: 20, sameApp: false, expired: false),
            "echo: cross-app reports are genuine user switches"
        )
        check(
            !FocusArbiter.isEchoReport(reported: 10, intentID: 20, sameApp: true, expired: true),
            "echo: after the deadline the guard releases (dropped writes cannot wedge it)"
        )

        check(FocusArbiter.mayReassertFocus(retries: 2), "re-assert: first two echoes re-write the intended focus")
        check(FocusArbiter.mayReassertFocus(retries: 1), "re-assert: second echo still re-writes")
        check(!FocusArbiter.mayReassertFocus(retries: 0), "re-assert: retries exhausted stop re-writing")
        check(!FocusArbiter.mayReassertFocus(retries: -1), "re-assert: negative retries never re-write")

        check(FocusArbiter.raiseEligible(assignedIndex: 0, activeIndex: 0), "raise: active-workspace focus raises before the write")
        check(!FocusArbiter.raiseEligible(assignedIndex: 1, activeIndex: 0), "raise: parked (inactive-workspace) focus never raises")
        check(FocusArbiter.raiseEligible(assignedIndex: nil, activeIndex: 0), "raise: unassigned windows keep the default raise")
        check(FocusArbiter.raiseEligible(assignedIndex: 1, activeIndex: nil), "raise: unknown active workspace falls back to raise")

        check(
            !FocusArbiter.needsRaiseForFocus(
                raiseEligible: true, sameActiveApp: true, targetIsTiled: true,
                previousIsTiled: true, gridOn: true, overlapsSiblingOfSameApp: false
            ),
            "raise: same-app non-overlapping tiled switches skip AXRaise"
        )
        check(
            !FocusArbiter.needsRaiseForFocus(
                raiseEligible: true, sameActiveApp: false, targetIsTiled: true,
                previousIsTiled: true, gridOn: true, overlapsSiblingOfSameApp: false,
                hasUnownedSystemPrompt: false
            ),
            "raise: cross-app non-overlapping tiled switches skip AXRaise when no unowned prompt is present"
        )
        check(
            FocusArbiter.needsRaiseForFocus(
                raiseEligible: true, sameActiveApp: false, targetIsTiled: true,
                previousIsTiled: true, gridOn: true, overlapsSiblingOfSameApp: false,
                hasUnownedSystemPrompt: true
            ),
            "raise: cross-app tiled switches keep AXRaise when an unowned prompt may sit on screen"
        )
        check(
            FocusArbiter.needsRaiseForFocus(
                raiseEligible: true, sameActiveApp: true, targetIsTiled: true,
                previousIsTiled: true, gridOn: true, overlapsSiblingOfSameApp: true
            ),
            "raise: overlapping sibling windows in the same app keep AXRaise"
        )
        check(
            FocusArbiter.needsRaiseForFocus(
                raiseEligible: true, sameActiveApp: true, targetIsTiled: false,
                previousIsTiled: true, gridOn: true, overlapsSiblingOfSameApp: false
            ),
            "raise: floating target keeps AXRaise"
        )
        let pid: pid_t = 998_882
        DarwinWindowWriter.forgetProcess(pid: pid)
        defer { DarwinWindowWriter.forgetProcess(pid: pid) }
        for _ in 0..<2 {
            DarwinWindowWriter.recordFocusRead(pid: pid, reported: 10, target: 10)
        }
        check(
            DarwinWindowWriter.focusStrategy(for: pid) == .verifyReadBack,
            "matching an already focused window twice does not prove that the app can switch windows"
        )
        for _ in 0..<2 {
            DarwinWindowWriter.recordFocusRead(pid: pid, reported: 10, target: 11)
        }
        check(
            DarwinWindowWriter.focusStrategy(for: pid) == .directMainFallback,
            "a read-only focus attribute still learns the AXMain path after two failed switches"
        )
        let focusProbeEngine = Self.isolatedEngine(config: Config())
        Self.scriptedPlatform(of: focusProbeEngine).runningApplication = { _ in true }
        let probeRecord = WindowRecord(
            windowID: 88_101, pid: 998_881, ownerName: "probe", title: "",
            classification: .tiled, frame: Box(x: 0, y: 0, width: 400, height: 300)
        )
        focusProbeEngine.focusController.focusAsync(probeRecord, raise: false)
        focusProbeEngine.focusController.hopQueue.sync {}
        ApplicationLane.of(pid: probeRecord.pid).sync {}
        check(
            focusProbeEngine.focusController.isFocusPendingOrRecent(for: probeRecord.windowID),
            "recently completed focus suppresses duplicate hover focus while activation settles"
        )
        focusProbeEngine.focusController.cancelPendingFocus(windowIDs: [99_999])
        check(
            focusProbeEngine.focusController.isFocusPendingOrRecent(for: probeRecord.windowID),
            "cancelling an unrelated window preserves the recent-focus guard for the focused window"
        )
        focusProbeEngine.focusController.cancelPendingFocus(windowIDs: [probeRecord.windowID])
        check(
            !focusProbeEngine.focusController.isFocusPendingOrRecent(for: probeRecord.windowID),
            "targeted cancelPendingFocus clears the recent-focus guard even after focusTarget cleared"
        )
        focusProbeEngine.focusController.focusAsync(probeRecord, raise: false)
        focusProbeEngine.focusController.hopQueue.sync {}
        ApplicationLane.of(pid: probeRecord.pid).sync {}
        focusProbeEngine.focusController.forget(pid: probeRecord.pid)
        check(
            !focusProbeEngine.focusController.isFocusPendingOrRecent(for: probeRecord.windowID),
            "forget(pid:) clears the recent-focus guard even after focusTarget cleared"
        )
        let controller = focusProbeEngine.focusController
        let writer = Self.scriptedWriter(of: focusProbeEngine)
        let writes = writer.focuses.count
        focusProbeEngine.catalog.register(probeRecord)
        controller.hopQueue.suspend()
        let requested = focusProbeEngine.requestFocus(probeRecord.windowID)
        check(requested.didApply, "focus request queued before the window disappears")
        focusProbeEngine.forgetWindow(99_999)
        check(controller.isFocusPendingOrRecent(for: probeRecord.windowID, within: 0)
              && focusProbeEngine.focusArbiter.shouldSuppressPointerTracking(),
              "forgetting another window preserves the pending focus request")
        focusProbeEngine.forgetWindow(probeRecord.windowID)
        controller.hopQueue.resume()
        controller.hopQueue.sync {}
        writer.lane(for: probeRecord.pid).sync {}
        check(writer.focuses.count == writes, "a forgotten window receives no queued focus write")
        check(!focusProbeEngine.focusArbiter.shouldSuppressPointerTracking(),
              "forgetting the focus target releases pointer tracking")
        check(!controller.isFocusPendingOrRecent(for: probeRecord.windowID, within: 60),
              "a recycled window ID does not inherit the previous window's focus guard")
        let arbiter = focusProbeEngine.focusArbiter
        for forgotten: WindowId in [99_999, probeRecord.windowID] {
            focusProbeEngine.catalog.register(probeRecord)
            arbiter.noteUserInteraction(selection: .window(probeRecord.windowID))
            focusProbeEngine.forgetWindow(forgotten)
            check(arbiter.consumeSelection(for: probeRecord.windowID) == (forgotten != probeRecord.windowID),
                  "only forgetting the selected window clears its pending click")
        }
        ApplicationLane.retire(pid: probeRecord.pid)
    }

    mutating func creationReadinessRules() {
        let real = Box(x: 100, y: 100, width: 800, height: 600)
        check(
            WindowClassification.creationReadiness(subrole: "AXStandardWindow", frame: real),
            "readiness: answered subrole and real frame classify immediately"
        )
        check(
            WindowClassification.creationReadiness(subrole: "AXDialog", frame: real),
            "readiness: dialog subroles classify immediately (the button probe decides tiling)"
        )
        check(
            !WindowClassification.creationReadiness(subrole: "", frame: real),
            "readiness: unanswered subrole is warm-up, not a verdict"
        )
        check(
            !WindowClassification.creationReadiness(subrole: "AXStandardWindow", frame: nil),
            "readiness: unreadable frame defers classification"
        )
        check(
            !WindowClassification.creationReadiness(
                subrole: "AXStandardWindow",
                frame: Box(x: 0, y: 0, width: 0, height: 0)
            ),
            "readiness: degenerate 0x0 frame is window-server warm-up, not a verdict"
        )
    }

    mutating func resizeObservationRules() {
        let start = Box(x: 10, y: 20, width: 500, height: 400)
        check(
            !WindowChangeInterpreter.isResizeObservation(
                previous: start,
                current: Box(x: 240, y: 380, width: 500, height: 400),
                appliedTarget: start
            ),
            "resize-observe: a size-preserving origin change is a move (title-bar drag), never a resize"
        )
        check(
            WindowChangeInterpreter.isResizeObservation(
                previous: start,
                current: Box(x: 60, y: 20, width: 450, height: 400),
                appliedTarget: start
            ),
            "resize-observe: a width change with a moving origin is a left-edge resize, not a drag"
        )
        check(
            WindowChangeInterpreter.isResizeObservation(
                previous: start,
                current: Box(x: 10, y: 20, width: 500, height: 455),
                appliedTarget: start
            ),
            "resize-observe: a height change with a stable origin is a bottom-edge resize"
        )
        check(
            !WindowChangeInterpreter.isResizeObservation(
                previous: start,
                current: Box(x: 10.25, y: 20.1, width: 500, height: 400),
                appliedTarget: start
            ),
            "resize-observe: sub-threshold size jitter stays a move"
        )
        check(
            WindowChangeInterpreter.isResizeObservation(
                previous: start,
                current: Box(x: 10, y: 20, width: 500, height: 400.5),
                appliedTarget: start
            ),
            "resize-observe: half a pixel (1 px on a 2× display) is the smallest resize step"
        )
        check(
            !WindowChangeInterpreter.isResizeObservation(
                previous: start,
                current: Box(x: 240, y: 380, width: 620, height: 400),
                appliedTarget: Box(x: 240, y: 380, width: 620, height: 400)
            ),
            "resize-observe: a size matching our own swallowed write is a move, not a resize (stale cached frame)"
        )
        check(
            WindowChangeInterpreter.isResizeObservation(
                previous: start,
                current: Box(x: 240, y: 380, width: 640, height: 400),
                appliedTarget: Box(x: 240, y: 380, width: 620, height: 400)
            ),
            "resize-observe: a size beyond our own target is a real resize"
        )
    }

    mutating func borderResizePreviewsNeighboursLive() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        let policy = LayoutPolicy(visibleColumns: 2)
        Model.insert(&workspace.state, WindowId(1), nil, policy: policy)
        Model.insert(&workspace.state, WindowId(2), nil, policy: policy)
        for id in [WindowId(1), WindowId(2)] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    ownerName: "kitty",
                    title: "",
                    classification: .tiled,
                    frame: Box()
                )
            )
        }
        engine.relayout(monitor: monitor, animated: false)
        let origin = workspace.state
        let start = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        let first = start[WindowId(1)]!
        let second = start[WindowId(2)]!
        check(
            engine.lastApplied[WindowId(1)] != nil && engine.lastApplied[WindowId(2)] != nil,
            "resize-preview fixture: the relayout wrote both windows"
        )

        engine.catalog.records[WindowId(1)]!.frame = Box(
            x: first.x, y: first.y, width: first.width + 100, height: first.height
        )
        engine.applyUserResize(id: WindowId(1), live: true)
        check(
            near(engine.lastApplied[WindowId(2)]!.width, second.width - 100),
            "live resize tick: the neighbour column gives the dragged 100px back in real time"
        )
        check(
            engine.lastApplied[WindowId(1)]! == first,
            "live resize tick: the resized window itself is never written (the hand owns it)"
        )

        workspace.state = origin
        engine.applyUserResize(id: WindowId(1), live: false)
        check(
            near(engine.lastApplied[WindowId(1)]!.width, first.width + 100)
                && near(engine.lastApplied[WindowId(2)]!.width, second.width - 100),
            "resize release: the final relayout lands the resized window and its neighbour at the interpreted split"
        )
        check(
            near(
                engine.lastApplied[WindowId(1)]!.width + engine.lastApplied[WindowId(2)]!.width,
                first.width + second.width
            ),
            "resize release: the pair keeps the tiling width (no drift from live ticks)"
        )
    }

    /// A drag on an outer edge changes no split. It must not leave behind a page group the user
    /// never made, which would turn the fused layout paths off for that workspace.
    mutating func aResizeOnAnOuterEdgeLeavesNoPageGroup() {
        let monitor = Self.isolatedDisplay(949, x: 115_000)
        var config = Config()
        config.visibleColumns = 2
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        let policy = LayoutPolicy(visibleColumns: 2)
        Model.insert(&workspace.state, WindowId(1), nil, policy: policy)
        Model.insert(&workspace.state, WindowId(2), nil, policy: policy)
        for id in [WindowId(1), WindowId(2)] {
            engine.catalog.register(WindowRecord(
                windowID: id, pid: 111, ownerName: "kitty", title: "", classification: .tiled, frame: Box()
            ))
        }
        engine.relayout(monitor: monitor, animated: false)
        let first = engine.lastApplied[WindowId(1)]!
        engine.catalog.records[WindowId(1)]!.frame = Box(x: first.x, y: first.y + 40, width: first.width, height: first.height)
        engine.applyUserResize(id: WindowId(1), live: false)
        check(engine.lastApplied[WindowId(1)] == first && workspace.state.pageGroups.isEmpty
              && workspace.state.nextGroupId == 1,
              "a release on the top edge restores the row and leaves no page group")
    }

    mutating func exitRestoresLiftedRowsBeforeSaving() {
        let monitor = Self.isolatedDisplay(916, x: 0)
        enum Boundary: CaseIterable { case shutdown, handover, sleep, powerOff }
        for boundary in Boundary.allCases {
            let engine = Self.engineFixture(monitors: [monitor])
            var saved: StatePersistence.Snapshot?
            engine.stateWriter = StateWriter { saved = $0; return true }
            let workspace = engine.store.activeWorkspace(for: monitor.id)!
            for id: WindowId in 1...2 {
                let record = Self.isolatedRecord(id, on: monitor, space: 0)
                record.offScreen = false
                engine.catalog.register(record)
            }
            workspace.state = WorkspaceState(columns: [[1], [2]], focused: 1)
            engine.changes.beginDrag(1)
            engine.dragPreview(id: 1, at: Self.workspaceAddress(engine, monitor.id, 0))
            check(workspace.state.columns == [[2]], "fixture: the first window is lifted")
            switch boundary {
            case .handover: check(engine.prepareHandover(), "the handover saves the layout")
            case .shutdown: engine.shutdownRestore()
            case .sleep: engine.tell(.willSleep)
            case .powerOff: engine.tell(.willPowerOff)
            }
            engine.stateWriter.wait()
            check(saved?.monitors.first?.workspaces.first?.state.columns == [[1], [2]]
                  && !engine.changes.hasActiveDrags,
                  "\(boundary) saves the original slot and disarms the gesture")
        }
    }

    mutating func aCoverBlocksOnlyItsOwnDisplaysDrag() {
        let a = Self.isolatedDisplay(916, x: 0)
        let b = Self.isolatedDisplay(917, x: 1000)
        let engine = Self.engineFixture(monitors: [a, b])
        let transitions = ScriptedTransitions()
        engine.transitionExtension = transitions
        let record = WindowRecord(windowID: 1, pid: 994_441, ownerName: "App", title: "",
                                  classification: .tiled, frame: a.frame, createdAt: 1, sizing: .fixed)
        record.offScreen = false
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: a.id)!.state = WorkspaceState(columns: [[1]])
        Self.scriptedPlatform(of: engine).mouseDown = { true }
        transitions.armCover(on: b.id)
        engine.tell(.moved(1))
        check(engine.changes.isDragging(1), "a cover on B does not swallow the drag on A")
        engine.changes.cancelContext(on: a.id)
        transitions.armCover(on: a.id)
        engine.tell(.moved(1))
        check(!engine.changes.isDragging(1), "the cover on A suppresses A's own frame events")
    }

    mutating func resizeCancellationKeepsJoinedRows() {
        let monitor = Self.isolatedDisplay(916, x: 0)
        let engine = Self.engineFixture(monitors: [monitor])
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        for id: WindowId in 1...4 {
            engine.catalog.register(Self.isolatedRecord(id, on: monitor, space: 0))
        }
        for columns: [[WindowId]] in [[[1, 3, 4, 2]], [[1, 2], [3, 4]]] {
            workspace.state = WorkspaceState(columns: [[1, 2]], focused: 1)
            engine.relayout(monitor: monitor, animated: false)
            engine.changes.beginResize(1)
            workspace.state.columns = columns
            engine.changes.cancelContext(on: monitor.id)
            check(workspace.state.columns == columns,
                  "resize cancellation preserves joined rows: expected \(columns), got \(workspace.state.columns)")
        }
    }

    mutating func aWindowOpenedDuringAResizeKeepsTheColumnItJoined() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.innerGap = 5
        config.outerGap = 10
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let resized = WindowId(1)
        let neighbour = WindowId(2)
        for id in [resized, neighbour] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    ownerName: "kitty",
                    title: "",
                    classification: .tiled,
                    frame: Box()
                )
            )
        }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        workspace.state = WorkspaceState(columns: [[resized], [neighbour]], focused: resized)
        Self.scriptedPlatform(of: engine).pointer = { Point(x: 200, y: 20) }
        engine.relayout(monitor: monitor, animated: false)

        engine.changes.beginResize(resized)
        let opened = WindowId(3)
        engine.windowCreated(
            opened,
            draft: NewWindowDraft(
                windowID: opened, pid: 111, ownerName: "kitty", title: "opened mid-resize", classification: .tiled,
                frame: Box(x: 40, y: 20, width: 300, height: 300)
            )
        )
        let live = engine.store.workspaces(for: monitor.id)[0].state.columns
        check(
            live.contains { $0.contains(opened) && $0.contains(resized) },
            "resize-join fixture: the opened window joins the resized window's column (columns \(live))"
        )

        engine.changes.cancelContext(on: monitor.id)
        let restored = engine.store.workspaces(for: monitor.id)[0].state.columns
        check(
            restored == live,
            "a window opened during a resize keeps the column it joined when the gesture ends (live \(live) restored \(restored))"
        )
    }

    mutating func aWindowClosedDuringAResizeStaysClosedWhenTheGestureEnds() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.innerGap = 5
        config.outerGap = 10
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let resized = WindowId(1)
        let closed = WindowId(2)
        for id in [resized, closed] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    ownerName: "kitty",
                    title: "",
                    classification: .tiled,
                    frame: Box()
                )
            )
        }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        workspace.state = WorkspaceState(columns: [[resized], [closed]], focused: resized)
        engine.relayout(monitor: monitor, animated: false)

        engine.changes.beginResize(resized)
        check(engine.changes.hasActiveDrags, "resize-close fixture: the gesture is armed")
        engine.tell(.windowGone(closed))
        check(engine.store.tiledLocation(of: closed) == nil,
              "resize-close fixture: the closed window leaves the columns")
        let opened = WindowId(3)
        engine.windowCreated(
            opened,
            draft: NewWindowDraft(
                windowID: opened, pid: 111, ownerName: "kitty", title: "opened mid-resize", classification: .tiled,
                frame: Box(x: 40, y: 60, width: 300, height: 300)
            )
        )
        check(engine.store.tiledLocation(of: opened) != nil,
              "resize-close fixture: the opened window joins the columns")
        engine.changes.cancelContext(on: monitor.id)
        check(engine.store.tiledLocation(of: closed) == nil,
              "a window closed during a resize is not written back into the layout when the gesture ends (columns \(engine.store.workspaces(for: monitor.id)[0].state.columns))")
        check(engine.store.tiledLocation(of: opened) != nil,
              "a window opened during a resize keeps its place when the gesture ends (columns \(engine.store.workspaces(for: monitor.id)[0].state.columns))")
    }

    mutating func aResizeThatEndsKeepsAFocusedFloatAndForgetsAClosedFocus() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let resized = WindowId(1)
        let closed = WindowId(2)
        let floater = WindowId(3)
        for id in [resized, closed, floater] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    ownerName: "kitty",
                    title: "",
                    classification: .tiled,
                    frame: Box()
                )
            )
        }
        engine.catalog.records[floater]!.tilingMode = .userFloating
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        workspace.state = WorkspaceState(columns: [[resized], [closed]], focused: floater)
        workspace.floating[floater] = Box(x: 40, y: 40, width: 300, height: 200)
        engine.relayout(monitor: monitor, animated: false)

        engine.changes.beginResize(resized)
        engine.changes.cancelContext(on: monitor.id)
        check(workspace.state.focused == floater,
              "a resize that ends leaves a focused float the focus of its workspace (focused \(String(describing: workspace.state.focused)))")

        workspace.state.focused = closed
        engine.changes.beginResize(resized)
        engine.tell(.windowGone(closed))
        engine.changes.cancelContext(on: monitor.id)
        check(workspace.state.focused == resized,
              "a focus on a window closed during a resize is not written back when the gesture ends (focused \(String(describing: workspace.state.focused)))")
    }

    mutating func singleDragArmRules() {
        check(
            WindowChangeInterpreter.mayArmDrag(id: 1, dragArmed: [], resizeArmed: []),
            "drag-arm: the first candidate arms when nothing is active"
        )
        check(
            WindowChangeInterpreter.mayArmDrag(id: 1, dragArmed: [1], resizeArmed: []),
            "drag-arm: the armed window's own subsequent events keep passing"
        )
        check(
            !WindowChangeInterpreter.mayArmDrag(id: 2, dragArmed: [1], resizeArmed: []),
            "drag-arm: a second window never arms while a drag is active"
        )
        check(
            !WindowChangeInterpreter.mayArmDrag(id: 2, dragArmed: [], resizeArmed: [1]),
            "drag-arm: a drag never arms over an active resize"
        )
        check(
            !WindowChangeInterpreter.mayArmDrag(id: 1, dragArmed: [], resizeArmed: [2]),
            "drag-arm: a window never arms over a foreign active resize"
        )
        check(
            WindowChangeInterpreter.mayArmDrag(id: 1, dragArmed: [], resizeArmed: [1]),
            "drag-arm: the resizing window's own events keep passing"
        )

        let liftedDrop = WindowChangeInterpreter.dropLocation(
            assigned: nil,
            origin: (monitor: 7, index: 2, state: WorkspaceState(columns: [[1]]))
        )
        check(
            liftedDrop?.monitor == 7 && liftedDrop?.index == 2,
            "drop-location: lifted preview window retains its origin ownership"
        )
        let assignedDrop = WindowChangeInterpreter.dropLocation(
            assigned: (monitor: 9, index: 1),
            origin: (monitor: 7, index: 2, state: WorkspaceState(columns: [[1]]))
        )
        check(
            assignedDrop?.monitor == 9 && assignedDrop?.index == 1,
            "drop-location: a live assignment takes precedence over origin fallback"
        )
    }

    mutating func dropRevealViewportRules() {
        let policy = LayoutPolicy(visibleColumns: 2)
        let planned = WorkspaceState(columns: [[1], [2], [3], [4]])
        let boxes: [WindowId: Box] = [
            1: Box(x: 0, y: 0, width: 500, height: 800),
            2: Box(x: 500, y: 0, width: 500, height: 800),
            3: Box(x: 1000, y: 0, width: 500, height: 800),
            4: Box(x: 1500, y: 0, width: 500, height: 800),
        ]
        let rightReveal = Engine.projectedDropViewport(
            planned: planned, draggedId: 3, draggedSlot: boxes[3]!, boxes: boxes,
            contentWidth: 2000, currentViewport: 0, areaWidth: 1000, policy: policy
        )
        check(near(rightReveal, 500), "reveal: right-off-page drop projects onto the landing page's anchor")
        let onPage = Engine.projectedDropViewport(
            planned: planned, draggedId: 2, draggedSlot: boxes[2]!, boxes: boxes,
            contentWidth: 2000, currentViewport: 0, areaWidth: 1000, policy: policy
        )
        check(near(onPage, 0), "reveal: on-page drop keeps the current viewport")
        let leftReveal = Engine.projectedDropViewport(
            planned: planned, draggedId: 1, draggedSlot: boxes[1]!, boxes: boxes,
            contentWidth: 2000, currentViewport: 1000, areaWidth: 1000, policy: policy
        )
        check(near(leftReveal, 0), "reveal: left-off-page drop projects onto the landing page's anchor")
        let clamped = Engine.projectedDropViewport(
            planned: planned, draggedId: 4, draggedSlot: boxes[4]!, boxes: boxes,
            contentWidth: 2000, currentViewport: 0, areaWidth: 1000, policy: policy
        )
        check(near(clamped, 1000), "reveal: reveal target clamps to the content width")
    }

    mutating func scanIntakeRules() {
        let own: pid_t = 993_001
        func snap(
            _ id: WindowId, _ pid: pid_t, _ layer: Int, _ onScreen: Bool,
            _ bounds: Box? = nil
        ) -> CGWindowSnapshot {
            CGWindowSnapshot(
                id: id, pid: pid, layer: layer, ownerName: "t",
                bounds: bounds, onScreen: onScreen
            )
        }
        let intake = WindowScan.layoutSurfaceIntake([
            snap(10, 500, 0, true, Box(x: 0, y: 0, width: 10, height: 10)),
            snap(11, 500, 3, true),
            snap(12, own, 0, true),
            snap(13, -1, 0, true),
            snap(14, 501, 0, false),
        ], ownPID: own)
        check(
            intake.byPID[500]?.map(\.id) == [10]
                && intake.byPID[500]?.count == 1,
            "scan intake: only layer-0, foreign, readable pids become AX-walk candidates"
        )
        check(
            intake.byPID[own] == nil && intake.byPID[-1] == nil,
            "scan intake: own pid and unreadable pid never walk"
        )
        check(
            intake.layers[11] == 3,
            "scan intake: the every-layer lookup still records non-zero layers for the classify gate"
        )
        check(
            intake.offScreen == [14],
            "scan intake: listed but not composited reads as the minimize state"
        )
        check(
            intake.ownerPIDs == [10: 500, 11: 500, 12: own, 13: -1, 14: 501],
            "scan intake: every listed id keeps its window-server owner, every layer and the unreadable pid too"
        )
        var updates: [WindowId: Box] = [:]
        var seen: Set<WindowId> = []
        WindowScan.knownFrameUpdates(
            [snap(20, 500, 0, true, Box(x: 5, y: 0, width: 10, height: 10)),
             snap(21, 500, 0, true, Box(x: 0, y: 0, width: 10, height: 10))],
            known: [20, 21, 22],
            frameSnapshot: [
                20: Box(x: 0, y: 0, width: 10, height: 10),
                21: Box(x: 0, y: 0, width: 10, height: 10),
            ],
            into: &updates, seen: &seen
        )
        check(
            updates.count == 1 && updates[20] != nil,
            "scan intake: only a changed frame publishes an update"
        )
        check(
            seen == [20, 21],
            "scan intake: every listed known window counts as seen, changed or not"
        )
    }

    mutating func surfaceDeltaAddsUnknownAndEvictsMissing() {
        let pid: pid_t = 42
        func snap(_ id: WindowId) -> CGWindowSnapshot {
            CGWindowSnapshot(id: id, pid: pid, layer: 0, ownerName: "x", bounds: nil, onScreen: true)
        }
        let remembered: [WindowId: RememberedSurface] = [
            4: RememberedSurface(pid: pid, cause: .awaitingAX, since: 0),
            5: RememberedSurface(pid: pid, cause: .nonWindowRole("AXSheet"), since: 0),
            6: RememberedSurface(pid: pid + 1, cause: .nonWindowRole("AXSheet"), since: 0),
            9: RememberedSurface(pid: pid, cause: .unmanagedProcess, since: 0),
        ]
        let delta = WindowScan.surfaceDelta(
            byPID: [pid: [1, 2, 4, 5, 6].map(snap)],
            listed: [1, 2, 4, 5, 6],
            known: [1],
            remembered: remembered,
            now: 1
        )
        check(delta.added[pid]?.count == 3, "unknown, pending and reused ids are added")
        check(
            Set((delta.added[pid] ?? []).map(\.id)) == [2, 4, 6],
            "a known id and an id remembered as unmanaged for the same pid are not added"
        )
        check(delta.evicted == [9], "a remembered id that left the window list is evicted")
    }

    mutating func surfaceMemoryGivesUpAfterTheDeadline() {
        let pending = RememberedSurface(pid: 1, cause: .awaitingAX, since: 100)
        check(
            !pending.isBlocked(at: 100 + RememberedSurface.giveUpAfter - 0.01),
            "pending before the deadline"
        )
        check(
            pending.isBlocked(at: 100 + RememberedSurface.giveUpAfter),
            "pending past the deadline gives up"
        )
        check(
            RememberedSurface(pid: 1, cause: .nonWindowRole("AXSheet"), since: 100)
                .isBlocked(at: 1_000),
            "a refusal stays blocked without a deadline"
        )
        let renewed = pending.renewed(at: 101, for: .awaitingAX)
        check(
            renewed.since == 100 && renewed.cause == .awaitingAX,
            "a pending surface renewed by another failure keeps its give-up clock"
        )
        let refused = pending.renewed(at: 101, for: .nonWindowRole("AXSheet"))
        check(
            refused.since == 100 && refused.cause == .nonWindowRole("AXSheet"),
            "a refusal keeps the clock the pending surface started"
        )
        let retried = refused.renewed(at: 200, for: .awaitingAX)
        check(
            retried.since == 200 && retried.cause == .awaitingAX,
            "a refused surface retried after the listing changes starts a new clock"
        )
        // Past the initial deadline, each failed re-probe immediately re-blocks and backs off exponentially.
        let afterFirstReprobe = pending.renewed(at: 131, for: .awaitingAX)
        check(
            afterFirstReprobe.isBlocked(at: 131.1) && afterFirstReprobe.reaskInterval == 60,
            "a failed re-probe immediately re-blocks and doubles its interval (interval \(afterFirstReprobe.reaskInterval))"
        )
        let afterSecondReprobe = afterFirstReprobe.renewed(at: afterFirstReprobe.nextAskAt, for: .awaitingAX)
        check(
            afterSecondReprobe.reaskInterval == 120,
            "the next failed re-probe doubles again to 120 s (interval \(afterSecondReprobe.reaskInterval))"
        )
        var capped = afterSecondReprobe
        for _ in 0..<4 { capped = capped.renewed(at: capped.nextAskAt, for: .awaitingAX) }
        check(
            capped.reaskInterval == RememberedSurface.maxReaskInterval,
            "exponential backoff caps at \(RememberedSurface.maxReaskInterval) s (got \(capped.reaskInterval))"
        )
    }

    /// One window read through the kernel's listing and remembered-surface rules, the way the
    /// platform's scan reads it, with the application's answer under the test's control.
    private final class GaveUpFixture {
        let id = WindowId(996_411)
        let pid: pid_t = 996_412
        var now: CFAbsoluteTime = 1_000
        var onScreen = false
        var answers = false
        private(set) var asked = 0
        let record: WindowRecord
        private var remembered: [WindowId: RememberedSurface] = [:]

        init(monitor: MonitorInfo) {
            record = WindowRecord(
                windowID: id, pid: pid, ownerName: "Give-up fixture", title: "",
                classification: .tiled,
                frame: Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 400)
            )
            record.spaceID = 7
        }

        func scan(known: Set<WindowId>) -> CatalogScan {
            let entry = CGWindowSnapshot(
                id: id, pid: pid, layer: 0, ownerName: record.ownerName, bounds: record.frame, onScreen: onScreen
            )
            let listing = WindowScan.listing(
                [entry], known: known, frames: [:], remembered: remembered, observedAt: now)
            for id in listing.evicted { remembered[id] = nil }
            for entry in listing.added[pid] ?? [] {
                asked += 1
                remembered[entry.id] = remembered[entry.id]?.renewed(at: now, for: .awaitingAX)
                    ?? RememberedSurface(pid: pid, cause: .awaitingAX, since: now)
            }
            var scan = listing.scan
            if answers, listing.added[pid] != nil {
                scan.discovered = [record]
                scan.seen.insert(id)
                remembered[id] = nil
            }
            return scan
        }
    }

    mutating func gaveUpSurfaceIsAskedAgainOnceItComesOnScreen() {
        let monitor = Self.isolatedDisplay(941, x: 140_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let fixture = GaveUpFixture(monitor: monitor)
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in fixture.scan(known: known) }
        defer {
            engine.focusController.cancelPendingFocus()
            ApplicationLane.retire(pid: fixture.pid)
        }

        engine.fullReconcile()
        check(
            fixture.asked == 1 && engine.catalog.records[fixture.id] == nil,
            "give-up fixture: the first scan asks the application and holds nothing"
        )
        fixture.now += 6
        engine.fullReconcile()
        check(fixture.asked == 1, "a surface past its deadline is not asked again while nothing changed")

        fixture.now += 25
        fixture.onScreen = true
        fixture.answers = true
        engine.fullReconcile()
        check(
            fixture.asked == 2,
            "a window that comes on screen after its deadline is asked again"
        )
        check(
            engine.assignment(of: fixture.id) != nil,
            "a window that comes on screen after its deadline is adopted once its application answers"
        )
    }

    mutating func gaveUpSurfaceIsAskedAgainWhileItStaysOnScreen() {
        let monitor = Self.isolatedDisplay(942, x: 141_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let fixture = GaveUpFixture(monitor: monitor)
        fixture.onScreen = true
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in fixture.scan(known: known) }
        defer {
            engine.focusController.cancelPendingFocus()
            ApplicationLane.retire(pid: fixture.pid)
        }

        engine.fullReconcile()
        check(
            fixture.asked == 1 && engine.catalog.records[fixture.id] == nil,
            "give-up fixture: the first scan asks the application and holds nothing"
        )
        fixture.now += 6
        engine.fullReconcile()
        check(fixture.asked == 1, "a surface past its deadline is not asked again while the listing is unchanged")

        fixture.now += 25
        fixture.answers = true
        engine.fullReconcile()
        check(
            fixture.asked == 2,
            "a window that stayed on screen is asked again half a minute after its deadline"
        )
        check(
            engine.assignment(of: fixture.id) != nil,
            "a window whose application answers after the deadline is adopted"
        )
    }

    mutating func minimizedWindowRules() {
        let record = WindowRecord(
            windowID: WindowId(1),
            pid: 111,
            ownerName: "kitty",
            title: "",
            classification: .tiled,
            frame: Box(x: 8, y: 64, width: 800, height: 600)
        )
        record.offScreen = true
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.animationDurationMs = 0
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.catalog.register(record)
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(1), nil, policy: engine.modelPolicy())
        engine.applyFrame(WindowId(1), Box(x: 8, y: 64, width: 800, height: 600))
        check(
            engine.lastApplied[WindowId(1)] == nil,
            "minimized: frame writes are skipped while presumed minimized"
        )
        record.offScreen = false
        engine.applyFrame(WindowId(1), Box(x: 8, y: 64, width: 800, height: 600))
        check(
            engine.lastApplied[WindowId(1)] != nil,
            "minimized: writes resume once a scan sees the window on screen"
        )
    }

    /// The minimized answer behind a demotion is weighed when it lands: it changes nothing for a
    /// window that left the model, for a record that was recreated, or once the context it was asked
    /// in closed.
    mutating func demotionAnswerIsWeighedWhenItLands() {
        let monitor = MonitorInfo(
            id: 903,
            workArea: Box(x: 300_000, y: 0, width: 1200, height: 900),
            frame: Box(x: 300_000, y: 0, width: 1200, height: 900)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let platform = SelfTest.scriptedPlatform(of: engine)
        let left = Self.isolatedRecord(998_021, on: monitor, space: 7, pid: 998_020)
        let recreated = Self.isolatedRecord(998_031, on: monitor, space: 7, pid: 998_030)
        let closed = Self.isolatedRecord(998_041, on: monitor, space: 7, pid: 998_040)
        for record in [left, recreated, closed] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        engine.store.activeWorkspace(for: monitor.id)!.state =
            WorkspaceState(columns: [[left.windowID], [recreated.windowID], [closed.windowID]], focused: left.windowID)

        final class Hold {
            let entered = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
        }
        var holds: [WindowId: Hold] = [:]
        platform.minimized = { record in
            guard let hold = holds[record.windowID] else { return false }
            hold.entered.signal()
            hold.release.wait()
            return true
        }
        func ask(_ record: WindowRecord, _ hold: Hold, _ what: String) {
            holds[record.windowID] = hold
            for _ in 0..<FrameApplier.FailurePolicy.consecutiveFailureLimit {
                engine.applier.onWriteResults?([], [record])
            }
            check(hold.entered.wait(timeout: .now() + 2) == .success, "demotion fixture: the ask owns the lane (\(what))")
        }
        func land() {
            SelfTest.scriptedPlatform(of: engine).lane.sync {}
            Self.drainMainQueue()
        }
        func noAnswer(_ record: WindowRecord, _ what: String) {
            check(!record.offScreen && record.writeFailures == FrameApplier.FailurePolicy.consecutiveFailureLimit,
                  "\(what): the answer changes nothing")
        }
        func owned(_ hold: Hold) {
            hold.release.signal()
            land()
        }
        defer {
            for hold in holds.values { hold.release.signal() }
            SelfTest.scriptedPlatform(of: engine).lane.sync {}
            for pid: pid_t in [998_020, 998_030, 998_040] { ApplicationLane.retire(pid: pid) }
        }

        let leftHold = Hold()
        ask(left, leftHold, "a window that leaves the model")
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
            columns: [[recreated.windowID], [closed.windowID]], focused: recreated.windowID)
        check(engine.assignment(of: left.windowID) == nil, "demotion fixture: the window left the model")
        owned(leftHold)
        noAnswer(left, "a window that left the model")

        let recreatedHold = Hold()
        ask(recreated, recreatedHold, "a record that is recreated")
        engine.windowDestroyedNow(recreated.windowID)
        let fresh = Self.isolatedRecord(recreated.windowID, on: monitor, space: 7, pid: 998_031)
        fresh.offScreen = false
        fresh.writeFailures = FrameApplier.FailurePolicy.consecutiveFailureLimit
        engine.catalog.register(fresh)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
            columns: [[fresh.windowID], [closed.windowID]], focused: fresh.windowID)
        check(engine.catalog.records[fresh.windowID] === fresh
              && engine.assignment(of: fresh.windowID) != nil,
              "demotion fixture: the record was recreated and assigned again")
        owned(recreatedHold)
        noAnswer(fresh, "a recreated record")

        let restoredHold = Hold()
        ask(closed, restoredHold, "a window un-minimized before the answer")
        engine.minimizedNotices[closed.windowID, default: 0] += 1
        owned(restoredHold)
        noAnswer(closed, "a window un-minimized before the answer")
        closed.writeFailures = 0

        let closedHold = Hold()
        ask(closed, closedHold, "a context that closes")
        engine.closeContextWork(on: monitor.id, windowIDs: [])
        owned(closedHold)
        noAnswer(closed, "a context that closed")
    }

    /// A plugin claiming a window ends its drag: a cancelled or refused drop brings nothing back.
    mutating func detachingAClaimedWindowEndsItsDrag() {
        let monitor = Self.isolatedDisplay(945, x: 114_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        let record = Self.isolatedRecord(995_871, on: monitor, space: 0)
        record.offScreen = false
        record.tilingMode = .userFloating
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: monitor.id)!.floating[record.windowID] =
            Box(x: monitor.frame.x + 40, y: 120, width: 320, height: 240)
        engine.relayout(monitor: monitor, animated: false)
        engine.changes.beginDrag(record.windowID)
        let host = PluginHostHandle(engine: engine, owner: "claimant")
        guard let owned = engine.serving("claimant", { host.claimFloatingWindow(record.windowID) }) else {
            check(false, "the plugin claims the floating window")
            return
        }
        check(owned.detach(), "the claimed window leaves the workspace model")
        check(engine.floatingAssignment(of: record.windowID) == nil, "the claimed window left the floats")
        engine.changes.cancelContext(on: monitor.id)
        check(engine.floatingAssignment(of: record.windowID) == nil && engine.audit().isEmpty,
              "a cancelled drag brings the claimed window back to no workspace")
    }

    /// An animated publication writes the floats that need a write when the glide starts, not
    /// one animation later.
    mutating func anAnimatedPublicationWritesItsFloatsAtOnce() {
        let monitor = Self.isolatedDisplay(946, x: 115_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let transitions = ScriptedTransitions()
        transitions.neverSettles = true
        engine.transitionExtension = transitions
        engine.stateWriter = StateWriter { _ in true }
        let tile = Self.isolatedRecord(995_881, on: monitor, space: 0)
        tile.offScreen = false
        let float = Self.isolatedRecord(995_882, on: monitor, space: 0)
        float.offScreen = false
        float.tilingMode = .userFloating
        engine.catalog.register(tile)
        engine.catalog.register(float)
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[tile.windowID]], focused: tile.windowID)
        workspace.floating[float.windowID] = Box(x: monitor.frame.x + 40, y: 120, width: 320, height: 240)
        engine.relayout(monitor: monitor, animated: false)
        Self.scriptedWriter(of: engine).lane(for: tile.pid).sync {}
        var written: [WindowId] = []
        SelfTest.scriptedWriter(of: engine).write = { _, record, _ in
            written.append(record.windowID)
            return true
        }
        engine.lastApplied[float.windowID] = nil
        engine.relayout(monitor: monitor, animated: true)
        Self.scriptedWriter(of: engine).lane(for: tile.pid).sync {}
        check(engine.hasActiveTransition(on: monitor.id) && written.contains(float.windowID),
              "the animated publication writes the float at once (got \(written))")
    }

    /// A window off-screen for another reason than minimize (a hidden application, an ordered-out
    /// window) is asked once per off-screen episode: the flag stays, nothing is rewritten, and the
    /// scan ladder is not pinned at its fast tick.
    mutating func aHiddenWindowIsAskedOnceAndLeftAlone() {
        let monitor = MonitorInfo(
            id: 913, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 21
        engine.spaceOfDisplay = [monitor.id: 21]
        engine.stateWriter = StateWriter { _ in true }
        let hidden = WindowRecord(
            windowID: WindowId(61), pid: 994_001, ownerName: "hidden", title: "", classification: .tiled,
            frame: Box(x: 0, y: 0, width: 1000, height: 800), createdAt: CFAbsoluteTimeGetCurrent() - 10
        )
        hidden.spaceID = 21
        hidden.offScreen = true
        engine.catalog.register(hidden)
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        engine.store.workspaces(for: monitor.id)[1].state =
            WorkspaceState(columns: [[hidden.windowID]], focused: hidden.windowID)
        let platform = SelfTest.scriptedPlatform(of: engine)
        let asks = SelfTestCounter()
        platform.minimized = { _ in asks.next(); return false }
        let seen: Set<WindowId> = [hidden.windowID]
        platform.readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: seen, frameUpdates: [:], discovered: [],
                        observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [hidden.windowID], listed: seen)
        }
        var writes = 0
        SelfTest.scriptedWriter(of: engine).write = { _, record, _ in
            if record.windowID == hidden.windowID { writes += 1 }
            return true
        }
        engine.fullReconcile()
        Self.pumpRunLoop(until: { engine.offScreenChecked.contains(hidden.windowID) })
        check(asks.value == 1 && hidden.offScreen && engine.lastApplied[hidden.windowID] == nil && writes == 0,
              "a window the application says is not minimized keeps its off-screen flag and is not written (asks \(asks.value), writes \(writes))")
        engine.fullReconcile()
        platform.lane.sync {}
        Self.drainMainQueue()
        check(asks.value == 1 && hidden.offScreen && writes == 0 && !engine.catalog.lastScanReportedChange,
              "the next reconcile asks nothing and the scan is quiet (asks \(asks.value), writes \(writes))")
        engine.tell(.deminiaturized(hidden.windowID))
        Self.pumpRunLoop(until: { asks.value == 2 })
        check(asks.value == 2, "an un-minimized window is asked again (asks \(asks.value))")
    }

    mutating func writeFailureDemotionRules() {
        let monitor = MonitorInfo(
            id: 903,
            workArea: Box(x: 300_000, y: 0, width: 1200, height: 900),
            frame: Box(x: 300_000, y: 0, width: 1200, height: 900)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        engine.applier.flushAndWait()

        func makeRecord(_ id: WindowId, pid: pid_t, x: Double) -> WindowRecord {
            let record = WindowRecord(
                windowID: id,
                pid: pid,
                ownerName: "unwritable",
                title: "",
                classification: .tiled,
                frame: Box(x: x, y: 100, width: 400, height: 300)
            )
            record.spaceID = 7
            engine.catalog.register(record)
            return record
        }
        let failing = makeRecord(998_001, pid: 998_000, x: 300_100)
        let recovering = makeRecord(998_011, pid: 998_010, x: 300_600)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
            columns: [[failing.windowID], [recovering.windowID]],
            focused: failing.windowID
        )

        func failedPublication(_ record: WindowRecord, x: Double) {
            engine.applyFrame(
                record.windowID,
                Box(x: x, y: 100, width: 400, height: 300),
                on: monitor.id
            )
            engine.applier.onWriteResults?([], [record])
        }

        func demoted(_ record: WindowRecord) -> Bool {
            Self.scriptedPlatform(of: engine).lane.sync {}
            Self.drainMainQueue()
            return engine.tiledAssignment(of: record.windowID) == nil
        }

        failedPublication(failing, x: 300_110)
        failedPublication(failing, x: 300_120)
        check(
            engine.tiledAssignment(of: failing.windowID) != nil,
            "write failures: one exhausted ladder per publication leaves the window tiled below the limit"
        )
        failedPublication(failing, x: 300_130)
        check(
            demoted(failing),
            "write failures: three consecutive exhausted ladders demote the window"
        )
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        check(
            workspace.floating[failing.windowID] == failing.frame,
            "write failures: the demoted window keeps its own frame as the floating frame"
        )
        check(
            !workspace.state.columns.contains { $0.contains(failing.windowID) },
            "write failures: the demoted window leaves the tiled columns"
        )
        check(
            engine.lastApplied[failing.windowID] == failing.frame,
            "write failures: the demotion republishes the window at its floating frame"
        )

        failedPublication(recovering, x: 300_610)
        failedPublication(recovering, x: 300_620)
        engine.applier.onWriteResults?([recovering], [])
        failedPublication(recovering, x: 300_630)
        failedPublication(recovering, x: 300_640)
        check(
            engine.tiledAssignment(of: recovering.windowID) != nil,
            "write failures: a successful write restarts the consecutive run"
        )
        failedPublication(recovering, x: 300_650)
        check(
            demoted(recovering),
            "write failures: three failures since that success demote the window"
        )

        for closed in [failing, recovering] {
            engine.applier.forget(window: closed.windowID)
            ApplicationLane.retire(pid: closed.pid)
        }
    }

    mutating func writeFailureDemotionParksAWindowOfAnInactiveWorkspace() {
        let monitor = MonitorInfo(
            id: 904,
            workArea: Box(x: 500_000, y: 0, width: 1200, height: 900),
            frame: Box(x: 500_000, y: 0, width: 1200, height: 900)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        engine.applier.flushAndWait()

        let demoted = WindowRecord(
            windowID: 999_001,
            pid: 999_000,
            ownerName: "unwritable",
            title: "",
            classification: .tiled,
            frame: Box(x: 500_020, y: 20, width: 400, height: 300)
        )
        demoted.spaceID = 7
        engine.catalog.register(demoted)
        _ = engine.store.selectWorkspace(id: 2, for: monitor.id)
        engine.store.setActiveWorkspace(index: 0, for: monitor.id)
        let workspaces = engine.store.workspaces(for: monitor.id)
        Model.insert(&workspaces[1].state, demoted.windowID, nil, policy: engine.modelPolicy())
        let park = engine.parkFrame(for: demoted, monitor: monitor)

        engine.demoteToFloating(demoted)

        check(
            workspaces[1].floating[demoted.windowID] == demoted.frame,
            "inactive demotion: the demoted window keeps its own frame as the floating frame"
        )
        check(
            engine.lastApplied[demoted.windowID] == park,
            "inactive demotion: the demoted window is written to the park frame a switch away writes"
        )
        check(
            !(engine.lastApplied[demoted.windowID] ?? demoted.frame)
                .overlaps(engine.tilingArea(for: monitor)),
            "inactive demotion: the inactive workspace leaves nothing visible in the tiling area"
        )
    }

    mutating func fastPathGateRules() {
        check(
            WindowClassification.isLayoutSurface(layer: 0),
            "fast-path: layer 0 is the layout surface the engine may place"
        )
        check(
            !WindowClassification.isLayoutSurface(layer: 3),
            "fast-path: floating layer 3 (Vivaldi PiP measured) is chrome, never a layout surface"
        )
        check(
            !WindowClassification.isLayoutSurface(layer: 25),
            "fast-path: status-bar layer 25 is chrome"
        )
        check(
            WindowClassification.fastPathTiled(subrole: "AXStandardWindow", layer: 0),
            "fast-path: standard windows on a layout layer emit after the single subrole read"
        )
        check(
            !WindowClassification.fastPathTiled(subrole: "AXStandardWindow", layer: 3),
            "fast-path: a floating-level standard window (Vivaldi PiP) never takes the tiled fast path"
        )
        check(
            !WindowClassification.fastPathTiled(subrole: "AXDialog", layer: 0),
            "fast-path: dialog subroles take the full read set (button probe decides)"
        )
        check(
            !WindowClassification.fastPathTiled(subrole: "AXSystemDialog", layer: 0),
            "fast-path: system dialogs take the full read set"
        )
        check(
            !WindowClassification.fastPathTiled(subrole: "AXSheet", layer: 0),
            "fast-path: sheets never tile"
        )
        check(
            !WindowClassification.fastPathTiled(subrole: "", layer: 0),
            "fast-path: unanswered subrole is warm-up, not fast-path fodder"
        )
    }

    /// Every cross at an edge waits for a fresh gesture, not only the first of a held key.
    mutating func everyEdgeCrossWaitsForAFreshGesture() {
        let monitor = MonitorInfo(id: 969, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                                  frame: Box(x: 0, y: 0, width: 1000, height: 800))
        var now = CFAbsoluteTimeGetCurrent()
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor], clock: { now })
        engine.stateWriter = StateWriter { _ in true }
        let id = WindowId(994_031)
        engine.catalog.register(WindowRecord(
            windowID: id, pid: 994_001, ownerName: "Fixture", title: "", classification: .tiled,
            frame: Box(x: 10, y: 10, width: 400, height: 700)
        ))
        Model.insert(&engine.store.activeWorkspace(for: monitor.id)!.state, id, nil, policy: LayoutPolicy(visibleColumns: 1))
        for (wid, workspace) in [(WindowId(994_032), 2), (WindowId(994_033), 3)] {
            engine.catalog.register(WindowRecord(
                windowID: wid, pid: 994_001, ownerName: "Fixture", title: "", classification: .tiled,
                frame: Box(x: 10, y: 10, width: 400, height: 700)
            ))
            let other = engine.store.ensureWorkspace(id: workspace, for: monitor.id)!
            Model.insert(&other.state, wid, nil, policy: LayoutPolicy(visibleColumns: 1))
        }
        engine.work(on: monitor.id).pan.lastFlushAt = now
        now += 0.4
        check(engine.pan(monitorID: monitor.id, direction: 1) == .applied
              && engine.store.activeWorkspace(for: monitor.id)?.id == 2, "the first cross follows the gesture gap")
        now += 0.15
        check(engine.pan(monitorID: monitor.id, direction: 1) == .unchanged
              && engine.store.activeWorkspace(for: monitor.id)?.id == 2,
              "a repeat 150 ms later is the same gesture: no second cross")
        now += 0.4
        let third = engine.pan(monitorID: monitor.id, direction: 1)
        check(third == .applied && engine.store.activeWorkspace(for: monitor.id)?.id == 3,
              "a fresh gesture crosses again: \(third) active=\(String(describing: engine.store.activeWorkspace(for: monitor.id)?.id)) ids=\(engine.store.workspaces(for: monitor.id).map(\.id)) live=\(engine.hasActiveTransition(on: monitor.id))")
    }

    mutating func panCrossWaitsForFreshGesture() {
        let monitor = MonitorInfo(id: 921, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                                  frame: Box(x: 0, y: 0, width: 1000, height: 800))
        var config = Config()
        config.animationDurationMs = 100
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        Self.scriptedPlatform(of: engine).pointer = { Point(x: 500, y: 400) }
        for (id, x) in [(WindowId(61), 10.0), (WindowId(62), 510.0)] {
            let record = WindowRecord(
                windowID: id, pid: 994_001,
                ownerName: "Fixture", title: "", classification: .tiled,
                frame: Box(x: x, y: 10, width: 400, height: 700)
            )
            engine.catalog.register(record)
            let workspace = engine.store.workspaces(for: monitor.id)[0]
            Model.insert(&workspace.state, id, nil, policy: LayoutPolicy(visibleColumns: 1))
        }
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        let start = engine.store.activeWorkspaceIndex(for: monitor.id)

        var crossed = engine.crossWorkspace(monitorID: monitor.id, direction: 1, wheelGap: 0.02)
        check(!crossed, "a mid-burst wheel flush does not cross at the edge")
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == start,
            "the mid-burst cross left the workspace alone"
        )

        Self.holdTransition([61], on: monitor.id, in: engine)
        crossed = engine.crossWorkspace(monitorID: monitor.id, direction: 1, wheelGap: 0.5)
        check(!crossed, "a cross waits while the previous slide is still in flight")
        engine.stopTransitions()
        engine.suspendedDisplays = [monitor.id]
        crossed = engine.crossWorkspace(monitorID: monitor.id, direction: 1, wheelGap: 0.35)
        check(!crossed, "a suspended display does not report a workspace change")
        engine.suspendedDisplays = []
        crossed = engine.crossWorkspace(monitorID: monitor.id, direction: 1, wheelGap: 0.35)
        check(crossed, "a refused switch does not throttle the first eligible gesture")
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) != start,
            "the fresh-gesture cross switched workspaces"
        )

        engine.lastCrossWorkspaceAt[monitor.id] = 0
        crossed = engine.crossWorkspace(monitorID: monitor.id, direction: -1)
        check(crossed, "keyboard edge traversal crosses without a wheel gap")

        let boundary = Self.isolatedEngine(config: Config(), monitors: [monitor])
        boundary.store.selectWorkspace(id: Int.max, for: monitor.id)
        let outcome = boundary.switchToWorkspace(target: .next, monitorID: monitor.id)
        check(!outcome.didApply && boundary.store.activeWorkspace(for: monitor.id)?.id == Int.max,
              "advancing past the largest workspace ID leaves the current workspace unchanged")
    }

    mutating func panStepsThatMeetTheEdgePublishTheColumnsTheyMoved() {
        let monitor = MonitorInfo(id: 925, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                                  frame: Box(x: 0, y: 0, width: 1000, height: 800))
        let ids: [WindowId] = [71, 72, 73]
        func fixture() -> Engine {
            let engine = Self.engineFixture(monitors: [monitor])
            SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
            SelfTest.scriptedPlatform(of: engine).pointer = { Point(x: 500, y: 400) }
            for id in ids {
                engine.catalog.register(
                    WindowRecord(
                        windowID: id, pid: 994_071,
                        ownerName: "Fixture", title: "", classification: .tiled,
                        frame: Box(x: 10, y: 10, width: 400, height: 700)
                    )
                )
            }
            engine.store.workspaces(for: monitor.id)[0].state = WorkspaceState(
                columns: ids.map { [$0] }, focused: ids[0])
            engine.relayout(monitor: monitor, animated: false)
            return engine
        }
        let control = fixture()
        check(control.pan(monitorID: monitor.id, direction: 1).didApply, "pan-step fixture: one column of travel applies")
        control.focusController.cancelPendingFocus()
        let moved = control.lastApplied
        let before = fixture().lastApplied
        check(moved != before, "pan-step fixture: one step moves the published frames")

        let engine = fixture()
        let outcome = engine.pan(monitorID: monitor.id, direction: 1, steps: 2)
        engine.focusController.cancelPendingFocus()
        check(outcome.didApply, "pan +2 answers applied")
        check(engine.lastApplied == moved,
              "pan +2 that meets the edge after one column publishes that column as pan +1 did (\(engine.lastApplied == before ? "frames unchanged" : "frames moved"))")
    }

    mutating func commandOutcomeMatchesWhatItWrote() {
        let monitor = Self.isolatedDisplay(941, x: 0)
        var edgeConfig = Config()
        edgeConfig.visibleColumns = 1
        let edge = Self.engineFixture(monitors: [monitor], config: edgeConfig)
        let record = WindowRecord(
            windowID: 71, pid: 995_001,
            ownerName: "Fixture", title: "", classification: .tiled,
            frame: Box(x: 8, y: 8, width: 400, height: 700)
        )
        edge.catalog.register(record)
        let edgeWorkspace = edge.store.workspaces(for: monitor.id)[0]
        Model.insert(&edgeWorkspace.state, record.windowID, nil, policy: LayoutPolicy(visibleColumns: 1))
        _ = edge.store.ensureWorkspace(id: 2, for: monitor.id)
        let start = edge.store.activeWorkspaceIndex(for: monitor.id)

        check(near(edgeWorkspace.state.viewport, 0), "the edge fixture starts on page 0")
        edge.work(on: monitor.id).pan.lastFlushAt = CFAbsoluteTimeGetCurrent()
        let clamped = edge.pan(monitorID: monitor.id, direction: 1)
        check(clamped == .unchanged, "a pan the edge-cross gesture gap clamps reports unchanged")
        check(
            edge.store.activeWorkspaceIndex(for: monitor.id) == start,
            "the clamped pan left the workspace alone"
        )

        let batchMonitor = Self.isolatedDisplay(943, x: 0)
        var batchConfig = Config()
        batchConfig.visibleColumns = 1
        let batch = Self.engineFixture(monitors: [batchMonitor], config: batchConfig)
        let batchWorkspace = batch.store.workspaces(for: batchMonitor.id)[0]
        for id in WindowId(91)...WindowId(92) {
            Model.insert(&batchWorkspace.state, id, nil, policy: LayoutPolicy(visibleColumns: 1))
        }
        _ = batch.store.ensureWorkspace(id: 2, for: batchMonitor.id)
        let batchStart = batch.store.activeWorkspaceIndex(for: batchMonitor.id)
        batch.work(on: batchMonitor.id).pan.lastFlushAt = CFAbsoluteTimeGetCurrent()
        let batched = batch.pan(monitorID: batchMonitor.id, direction: 1, steps: 2)
        check(batched == .applied, "a batched pan that moved before its refused cross reports applied")
        check(batchWorkspace.state.viewport > 0, "the first step of the batched pan moved the viewport")
        check(
            batch.store.activeWorkspaceIndex(for: batchMonitor.id) == batchStart,
            "the refused cross of the batched pan left the workspace alone"
        )

        edge.work(on: monitor.id).pan.lastFlushAt = 0
        edge.lastCrossWorkspaceAt[monitor.id] = 0
        let crossed = edge.pan(monitorID: monitor.id, direction: 1)
        check(crossed == .applied, "a pan that crossed at the edge reports applied")
        check(
            edge.store.activeWorkspaceIndex(for: monitor.id) != start,
            "the crossing pan switched workspaces"
        )

        var now: CFAbsoluteTime = 1000
        let wide = Self.isolatedDisplay(942, x: 0)
        var wideConfig = Config()
        wideConfig.visibleColumns = 2
        let deferred = Self.engineFixture(monitors: [wide], config: wideConfig, clock: { now })
        let deferredWorkspace = deferred.store.workspaces(for: wide.id)[0]
        for id in WindowId(81)...WindowId(83) {
            Model.insert(&deferredWorkspace.state, id, nil, policy: LayoutPolicy(visibleColumns: 2))
        }
        deferred.work(on: wide.id).pan.lastFlushAt = now
        deferred.work(on: wide.id).pan.burstOriginAt = now
        now += 0.001
        let settled = deferred.pan(monitorID: wide.id, direction: 1)
        check(
            deferred.work(on: wide.id).pan.pending,
            "a mid-burst pan holds its publication for the settle debounce"
        )
        check(settled == .applied, "a pan whose write waits for the settle debounce reports applied")
        check(deferredWorkspace.state.viewport > 0, "the deferred pan moved the viewport")
        deferred.work(on: wide.id).pan.cancel()

        let focusMonitor = Self.isolatedDisplay(951, x: 400_000)
        let firstWindow = Self.isolatedRecord(973, on: focusMonitor, space: 5)
        firstWindow.offScreen = false
        let focusEngine = Self.engineFixture(monitors: [focusMonitor])
        focusEngine.activeSpaceID = 5
        focusEngine.spaceOfDisplay = [focusMonitor.id: 5]
        focusEngine.catalog.register(firstWindow)
        focusEngine.store.activeWorkspace(for: focusMonitor.id)!.state =
            WorkspaceState(columns: [[firstWindow.windowID]])
        focusEngine.focusedWindowID = 974
        let fellBack = focusEngine.focus(direction: .right)
        check(fellBack == .applied, "the focus fallback reports the focus write it made")
        check(
            focusEngine.focusedWindowID == firstWindow.windowID,
            "the focus fallback focused the first available window"
        )

        let emptyMonitor = Self.isolatedDisplay(952, x: 401_000)
        let emptyEngine = Self.engineFixture(monitors: [emptyMonitor])
        let idle = emptyEngine.focus(direction: .right)
        check(idle == .unchanged, "a focus move with no window to fall back to reports unchanged")
    }

    mutating func ghostFloatingCleanup() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let workspace = engine.store.workspaces(for: monitor.id)[0]

        workspace.state.columns = [[WindowId(10)]]
        workspace.floating[WindowId(20)] = Box(x: 100, y: 100, width: 300, height: 200)

        engine.removeWindow(id: WindowId(20))
        check(engine.floatingAssignment(of: WindowId(20)) == nil, "ghost cleanup: floating assignment cleared")
        check(workspace.floating[WindowId(20)] == nil, "ghost cleanup: saved floating frame cleared")

        check(engine.tiledAssignment(of: WindowId(10)) != nil, "ghost cleanup: tiled location derives from columns")
        check(workspace.state.columns == [[WindowId(10)]], "ghost cleanup: columns untouched")

        engine.pinnedPlacements[30] = Engine.PinnedPlacement(
            monitor: monitor.id,
            frame: Box(x: 5, y: 5, width: 50, height: 50)
        )
        check(engine.floatingAssignment(of: 30)?.index == -1, "pinned location derives from typed placement")
        engine.removeWindow(id: 30)
        check(engine.floatingAssignment(of: 30) == nil, "remove clears pinned placement")

        engine.removeWindow(id: WindowId(10))
        check(engine.tiledAssignment(of: WindowId(10)) == nil, "ghost cleanup: tiled assignment cleared")
        check(workspace.state.columns.isEmpty, "ghost cleanup: column removed from model")
    }

    mutating func scanRemovalDisposesPerWindowState() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        _ = Self.claimScriptedRegion(engine, monitor: monitor.id, width: 250, open: false)
        Self.scriptedRegion(of: engine).waitsForTitles = true
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        Self.scriptedPlatform(of: engine).pointer = { Point(x: monitor.frame.x + 200, y: 200) }
        defer {
            engine.focusController.cancelPendingFocus()
            ApplicationLane.retire(pid: 993_001)
        }
        func windowRecord(_ id: WindowId, title: String) -> WindowRecord {
            let record = WindowRecord(
                windowID: id,
                pid: 993_001,
                ownerName: "Scan sweep fixture",
                title: title,
                classification: .tiled,
                frame: Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 400)
            )
            record.spaceID = 7
            return record
        }

        let gone: WindowId = 997_001
        let held: WindowId = 997_002
        engine.catalog.register(windowRecord(gone, title: "gone"))
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[gone]], focused: gone)
        engine.focusedWindowID = gone
        engine.lastApplied[gone] = engine.tilingArea(for: monitor)
        let heldRecord = windowRecord(held, title: "")
        engine.catalog.register(heldRecord)
        engine.adoptCreatedWindow(heldRecord, titleKnown: false)
        check(
            engine.regionHolds(held),
            "sweep fixture: a title-filtered window is held until its title read lands"
        )
        let parked: WindowId = 997_004
        engine.catalog.register(windowRecord(parked, title: "parked"))
        engine.deferred.adoptions = [parked]
        let constraint = Box(x: monitor.frame.x, y: 0, width: 900, height: 700)
        engine.applier.accept(gone, infeasible: constraint)
        engine.changes.beginDrag(gone)
        check(
            engine.applier.isConstrained(gone, frame: constraint) && engine.changes.isDragging(gone),
            "sweep fixture: the dead member carries an accepted constraint and an armed drag"
        )

        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(
                knownAtScanStart: known, seen: [], frameUpdates: [:], discovered: [],
                observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: []
            )
        }
        for _ in 0..<4 {
            engine.fullReconcile()
        }
        check(
            engine.tiledAssignment(of: gone) == nil && engine.floatingAssignment(of: gone) == nil,
            "scan removal: no tiled, floating or pinned membership survives"
        )
        check(
            engine.catalog.records[gone] == nil,
            "scan removal: the dead member leaves the catalog"
        )
        check(
            engine.lastApplied[gone] == nil,
            "scan removal: the dead member's written frame dies with it"
        )
        check(
            !engine.regionHolds(held),
            "scan removal: the dead window's title hold dies with it"
        )
        check(
            !engine.applier.isConstrained(gone, frame: constraint),
            "scan removal: the dead member's accepted constraint dies with it, so a recycled CGWindowID is not skipped"
        )
        check(
            !engine.changes.isDragging(gone),
            "scan removal: the dead member's armed drag dies with it, so a reconcile does not defer on a dead hand"
        )
        check(
            !engine.deferred.adoptions.contains(parked),
            "scan removal: a window parked for adoption that died leaves the queue"
        )

        let docked: WindowId = 997_003
        let dockedRecord = windowRecord(docked, title: "overflow-panel second")
        engine.catalog.register(dockedRecord)
        let region = Self.scriptedRegion(of: engine)
        region.reservation = RegionReservation(
            monitor: monitor.id, width: 250, open: true, reserves: true, maximized: false, selected: docked)
        check(region.claim(dockedRecord), "sweep fixture: the region's owner takes its marked window")
        let reused = windowRecord(held, title: "overflow-panel second")
        engine.catalog.register(reused)
        engine.adoptCreatedWindow(reused)
        engine.applier.flushAndWait()
        check(
            engine.assignment(of: held) != nil,
            "a window reusing the dead window's CGWindowID is tiled, not stranded by its hold"
        )
        check(
            engine.lastApplied[held] == engine.tilingArea(for: monitor),
            "the reusing window is written at its tiling slot"
        )
    }

    mutating func scanRemovalDisposesRecycledCGWindowID() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        _ = Self.claimScriptedRegion(engine, monitor: monitor.id, width: 250, open: false)
        Self.scriptedRegion(of: engine).waitsForTitles = true
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        Self.scriptedPlatform(of: engine).pointer = { Point(x: monitor.frame.x + 200, y: 200) }
        let deadPID: pid_t = 993_201
        let freshPID: pid_t = 993_202
        defer {
            engine.focusController.cancelPendingFocus()
            ApplicationLane.retire(pid: deadPID)
            ApplicationLane.retire(pid: freshPID)
        }
        func windowRecord(
            _ id: WindowId, pid: pid_t, title: String, frame: Box,
            classification: WindowClass = .tiled
        ) -> WindowRecord {
            let record = WindowRecord(
                windowID: id, pid: pid,
                ownerName: "Recycle fixture", title: title,
                classification: classification, frame: frame
            )
            record.spaceID = 7
            return record
        }

        let written: WindowId = 997_011
        let held: WindowId = 997_012
        let writtenFrame = Box(x: monitor.frame.x + 60, y: 100, width: 420, height: 380)
        engine.catalog.register(
            windowRecord(
                written, pid: deadPID, title: "notes", frame: writtenFrame,
                classification: .floatingTracked
            )
        )
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.floating[written] = writtenFrame
        engine.lastApplied[written] = writtenFrame
        let heldRecord = windowRecord(
            held, pid: deadPID, title: "",
            frame: Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 400)
        )
        engine.catalog.register(heldRecord)
        engine.adoptCreatedWindow(heldRecord, titleKnown: false)
        check(
            engine.regionHolds(held),
            "recycle fixture: a title-filtered window is held until its title read lands"
        )

        let fresh = [
            windowRecord(
                written, pid: freshPID, title: "new window",
                frame: Box(x: monitor.frame.x + 20, y: 80, width: 500, height: 400)
            ),
            windowRecord(
                held, pid: freshPID, title: "second window",
                frame: Box(x: monitor.frame.x + 60, y: 140, width: 500, height: 400)
            ),
        ]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            var seen = Set<WindowId>()
            var frames: [WindowId: Box] = [:]
            var discovered: [WindowRecord] = []
            for record in fresh {
                if known.contains(record.windowID) {
                    seen.insert(record.windowID)
                    frames[record.windowID] = record.frame
                } else {
                    discovered.append(record)
                    seen.insert(record.windowID)
                }
            }
            return .init(
                knownAtScanStart: known, seen: seen, frameUpdates: frames,
                discovered: discovered, observedAt: CFAbsoluteTimeGetCurrent(),
                offScreen: [], listed: [written, held],
                ownerPIDs: [written: freshPID, held: freshPID]
            )
        }
        engine.fullReconcile()
        engine.fullReconcile()

        check(
            !engine.regionHolds(held),
            "recycled CGWindowID: the dead window's title hold does not follow the id onto the new window"
        )
        check(
            engine.lastApplied[written] != writtenFrame,
            "recycled CGWindowID: the dead window's written frame does not follow the id"
        )
        let occupant = engine.store.activeWorkspace(for: monitor.id)!
        let tiled = Set(occupant.state.columns.flatMap { $0 })
        check(
            tiled.contains(written) && tiled.contains(held),
            "recycled CGWindowID: both new windows are adopted into the tiling"
        )
        check(
            occupant.floating[written] == nil,
            "recycled CGWindowID: the dead floating placement leaves the workspace"
        )
    }

    mutating func scanRemovalKeepsRecordsWithAnUnreadablePID() {
        func fixture(_ displayID: MonitorId) -> (Engine, MonitorInfo) {
            let monitor = Self.isolatedDisplay(displayID, x: Double(displayID) * 1_000)
            let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            engine.stateWriter = StateWriter { _ in true }
            Self.scriptedPlatform(of: engine).pointer = { Point(x: monitor.frame.x + 200, y: 200) }
            return (engine, monitor)
        }
        func member(
            _ engine: Engine, _ monitor: MonitorInfo, _ id: WindowId, pid: pid_t
        ) -> Box {
            let frame = Box(x: monitor.frame.x + 20, y: 20, width: 100, height: 100)
            let record = WindowRecord(
                windowID: id, pid: pid,
                ownerName: "Unreadable pid fixture", title: "w",
                classification: .floatingTracked, frame: frame
            )
            record.spaceID = 7
            engine.catalog.register(record)
            engine.store.activeWorkspace(for: monitor.id)!.floating[id] = frame
            return frame
        }
        func sweep(_ engine: Engine, id: WindowId, listedOwner: pid_t) {
            SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
                CatalogScan(
                    knownAtScanStart: known, seen: [id], frameUpdates: [:], discovered: [],
                    observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: [id],
                    ownerPIDs: [id: listedOwner]
                )
            }
            engine.fullReconcile()
        }

        let unreadableRecord: WindowId = 997_101
        let (recordFixture, recordMonitor) = fixture(902)
        let recordFrame = member(recordFixture, recordMonitor, unreadableRecord, pid: -1)
        sweep(recordFixture, id: unreadableRecord, listedOwner: 997_201)
        check(
            recordFixture.catalog.records[unreadableRecord] != nil,
            "unreadable pid: a record whose pid is the sentinel survives the sweep"
        )
        check(
            recordFixture.store.activeWorkspace(for: recordMonitor.id)!
                .floating[unreadableRecord] == recordFrame,
            "unreadable pid: the record keeps its floating placement"
        )

        let unreadableOwner: WindowId = 997_102
        let (ownerFixture, ownerMonitor) = fixture(903)
        let ownerFrame = member(ownerFixture, ownerMonitor, unreadableOwner, pid: 997_202)
        sweep(ownerFixture, id: unreadableOwner, listedOwner: -1)
        check(
            ownerFixture.catalog.records[unreadableOwner] != nil,
            "unreadable pid: a listed owner of the sentinel does not read as a recycle"
        )
        check(
            ownerFixture.store.activeWorkspace(for: ownerMonitor.id)!
                .floating[unreadableOwner] == ownerFrame,
            "unreadable pid: the live record keeps its floating placement"
        )
    }

    mutating func scanRemovalKeepsARecordRegisteredDuringTheRead() {
        let monitor = Self.isolatedDisplay(904, x: 904_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        Self.scriptedPlatform(of: engine).pointer = { Point(x: monitor.frame.x + 200, y: 200) }
        let id: WindowId = 997_301
        let frame = Box(x: monitor.frame.x + 60, y: 100, width: 400, height: 300)
        let newcomer = WindowRecord(
            windowID: id, pid: 993_502,
            ownerName: "Fresh fixture", title: "new", classification: .floatingTracked,
            frame: frame
        )
        newcomer.spaceID = 7
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            engine.catalog.register(newcomer)
            workspace.floating[id] = frame
            return CatalogScan(
                knownAtScanStart: known, seen: [id], frameUpdates: [:], discovered: [],
                observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: [id],
                ownerPIDs: [id: 993_501]
            )
        }
        engine.fullReconcile()
        check(
            engine.catalog.records[id] != nil,
            "stale read: a record registered during the read survives the sweep"
        )
        check(
            engine.store.activeWorkspace(for: monitor.id)!.floating[id] == frame,
            "stale read: the newcomer keeps its floating placement"
        )
    }

    mutating func scanRemovalKeepsAKnownIDRecreatedDuringTheRead() {
        let monitor = Self.isolatedDisplay(905, x: 905_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        Self.scriptedPlatform(of: engine).pointer = { Point(x: monitor.frame.x + 200, y: 200) }
        let id: WindowId = 997_401
        let deadPID: pid_t = 993_601
        let newcomerPID: pid_t = 993_602
        defer {
            engine.focusController.cancelPendingFocus()
            ApplicationLane.retire(pid: deadPID)
            ApplicationLane.retire(pid: newcomerPID)
        }
        let dead = WindowRecord(
            windowID: id, pid: deadPID,
            ownerName: "Recreated id fixture", title: "old", classification: .tiled,
            frame: Box(x: monitor.frame.x + 40, y: 120, width: 300, height: 300)
        )
        dead.spaceID = 7
        engine.catalog.register(dead)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
            columns: [[id]], focused: id
        )
        engine.focusedWindowID = id
        var fixtureBoundTheNewcomer = false
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            let observedAt = CFAbsoluteTimeGetCurrent()
            engine.windowDestroyedNow(id)
            engine.windowCreated(
                id,
                draft: NewWindowDraft(
                    windowID: id, pid: newcomerPID,ownerName: "Recreated id fixture", title: "new",
                    classification: .tiled,
                    frame: Box(x: monitor.frame.x + 80, y: 160, width: 640, height: 480)
                )
            )
            fixtureBoundTheNewcomer = engine.catalog.records[id]?.pid == newcomerPID
            return CatalogScan(
                knownAtScanStart: known, seen: [id], frameUpdates: [:], discovered: [],
                observedAt: observedAt, offScreen: [], listed: [id],
                ownerPIDs: [id: deadPID]
            )
        }
        engine.fullReconcile()
        engine.applier.flushAndWait()
        check(
            fixtureBoundTheNewcomer,
            "recreate fixture: the created funnel binds the id to the newcomer before the apply phase"
        )
        check(
            engine.catalog.records[id] != nil,
            "known-id recreate: the record newer than the list survives the sweep"
        )
        check(
            engine.catalog.records[id]?.pid == newcomerPID,
            "known-id recreate: the id stays bound to the window that owns it now"
        )
        check(
            engine.store.activeWorkspace(for: monitor.id)!
                .state.columns.flatMap { $0 }.contains(id),
            "known-id recreate: the newcomer keeps its tiling membership"
        )
        check(
            engine.lastApplied[id] == engine.tilingArea(for: monitor),
            "known-id recreate: the newcomer's frame is written at its tiling slot"
        )
    }

    mutating func workspaceSlideFlowsBothWorkspaces() {
        check(
            Engine.workspaceSlideOffset(workAreaHeight: 1074) == 1074,
            "workspace slide stages one work-area height below the target"
        )
        check(
            Engine.workspaceSlideOffset(workAreaHeight: -1) == 0,
            "workspace slide never derives magnitude from a negative height"
        )
        let forward = Engine.workspaceSlideOffsets(forward: true, workAreaHeight: 1074)
        check(
            forward.incoming == 1074 && forward.outgoing == -1074,
            "next workspace: incoming and outgoing both flow upward"
        )
        let backward = Engine.workspaceSlideOffsets(forward: false, workAreaHeight: 1074)
        check(
            backward.incoming == -1074 && backward.outgoing == 1074,
            "previous workspace: incoming and outgoing both flow downward"
        )
    }

    mutating func dragPreviewNeverWritesTheDraggedWindow() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        for id: WindowId in [1, 2] {
            Model.insert(&workspace.state, id, nil, policy: LayoutPolicy())
            engine.catalog.register(
                WindowRecord(
                    windowID: id, pid: 111,
                    ownerName: "kitty", title: "", classification: .tiled,
                    frame: Box()
                )
            )
        }
        engine.relayout(monitor: monitor, animated: false)
        let before = engine.lastApplied[WindowId(1)]!
        let neighbourBefore = engine.lastApplied[WindowId(2)]!
        engine.dragPreview(id: 1, at: Self.workspaceAddress(engine, monitor.id, 0))
        check(
            engine.lastApplied[WindowId(1)] == before,
            "drag preview: the dragged window is never frame-written mid-drag"
        )
        let neighbourAfter = engine.lastApplied[WindowId(2)]!
        check(
            neighbourAfter != neighbourBefore,
            "drag preview: lifting the window publishes the fill for the remaining neighbour"
        )
        engine.dragPreview(id: 1, at: Self.workspaceAddress(engine, monitor.id, 0))
        check(
            engine.lastApplied[WindowId(1)] == before,
            "drag preview: repeated ticks still never write the dragged window"
        )
    }

    mutating func pointerDragAdvancesTheDropPreview() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var now: CFAbsoluteTime = 100
        let engine = Self.isolatedEngine(
            config: Config(), monitors: [monitor], clock: { now })
        engine.stateWriter = StateWriter { _ in true }
        Self.scriptedWriter(of: engine).write = { _, _, _ in true }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        for id: WindowId in [1, 2, 3] {
            Model.insert(&workspace.state, id, nil, policy: LayoutPolicy())
            engine.catalog.register(
                WindowRecord(
                    windowID: id, pid: 111,
                    ownerName: "kitty", title: "", classification: .tiled,
                    frame: Box()
                )
            )
        }
        engine.relayout(monitor: monitor, animated: false)
        var reports: [DropTarget?] = []
        engine.dropTargets.add { reports.append($0) }
        let platform = Self.scriptedPlatform(of: engine)
        let second = engine.lastApplied[WindowId(2)]!
        var pointer = Point(x: second.x + second.width / 2, y: second.y + second.height / 2)
        platform.pointer = { pointer }

        engine.changes.pointerDragged()
        check(reports.isEmpty, "pointer drag: no armed drag reports no drop target")

        engine.changes.beginDrag(1)
        engine.changes.pointerDragged()
        let firstReport = reports.last ?? nil
        check(
            reports.count == 1 && firstReport?.window == 1,
            "pointer drag: an armed drag previews on the pointer event alone"
        )

        let left = engine.lastApplied[WindowId(2)]!
        pointer = Point(x: left.x + left.width / 2, y: left.y + left.height / 2)
        now += InteractionLatencyPolicy.inputBatchInterval / 2
        engine.changes.pointerDragged()
        check(reports.count == 1, "pointer drag: previews wait for the input batch interval")
        now += InteractionLatencyPolicy.inputBatchInterval
        engine.changes.pointerDragged()
        let secondReport = reports.last ?? nil
        check(
            reports.count == 2 && secondReport?.window == 1
                && firstReport?.slot != secondReport?.slot,
            "pointer drag: moving the pointer re-judges the drop target without another notification"
        )

        let lifted = engine.lastApplied
        now += InteractionLatencyPolicy.inputBatchInterval
        engine.changes.pointerDragged()
        check(
            engine.lastApplied == lifted,
            "pointer drag: a repeated preview rewrites no neighbour while the window stays lifted"
        )
        engine.changes.cancelContext(on: monitor.id)
    }

    mutating func parkUsesEngineWrittenSizeNotScanStaleRecord() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        let policy = LayoutPolicy(visibleColumns: 2)
        Model.insert(&workspace.state, WindowId(1), nil, policy: policy)
        engine.catalog.register(
            WindowRecord(
                windowID: WindowId(1),
                pid: 111,
                ownerName: "kitty",
                title: "",
                classification: .tiled,
                frame: Box()
            )
        )
        engine.relayout(monitor: monitor, animated: false)
        let slot = engine.lastApplied[WindowId(1)]!
        engine.catalog.records[WindowId(1)]!.frame = Box(
            x: -700, y: 799, width: slot.width + 300, height: slot.height
        )
        engine.park(monitorID: monitor.id, workspaceIndex: 0)
        let parked = engine.lastApplied[WindowId(1)]!
        check(
            near(parked.width, slot.width) && near(parked.height, slot.height),
            "park keeps the engine-written size: a scan-stale record frame must not resize the parked window"
        )
    }

    /// A workspace parked while inactive puts every window at the size its layout gives: the
    /// switch that shows it then writes positions alone, and its slide stages no stretched snapshot.
    mutating func parkingAnInactiveWorkspaceResizesToItsLayout() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.transitionExtension = ScriptedTransitions()
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let ids = (1...3).map { WindowId(994_000 + $0) }
        for id in ids {
            let record = Self.isolatedRecord(id, on: monitor, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let first = engine.store.activeWorkspace(for: monitor.id)!
        first.state = WorkspaceState(columns: [[ids[0]]], focused: ids[0])
        let second = engine.store.ensureWorkspace(id: 2, for: monitor.id)!
        second.state = WorkspaceState(columns: [[ids[1]], [ids[2]]], focused: ids[1])
        engine.relayout(monitor: monitor, animated: false)
        let secondIndex = engine.store.index(ofWorkspace: second.id, for: monitor.id) ?? -1
        engine.park(monitorID: monitor.id, workspaceIndex: secondIndex)
        guard let alone = engine.lastApplied[ids[0]], let column = engine.lastApplied[ids[1]] else {
            check(false, "the fixture lays its three windows out")
            return
        }
        check(alone.width > column.width, "the fixture: a window alone is wider than a column of two")
        engine.focusedWindowID = ids[0]
        _ = engine.moveNodeToWorkspace(target: .id(2), follow: false)
        let targets = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: secondIndex)
        for id in ids {
            guard let written = engine.lastApplied[id], let target = targets[id] else {
                check(false, "window \(id) has a written frame and a target")
                continue
            }
            check(
                near(written.width, target.width) && near(written.height, target.height),
                "window \(id) parks at its workspace's layout size (written \(written.width)x\(written.height), layout \(target.width)x\(target.height))"
            )
            check(Parker().isParked(written, monitors: [monitor]), "window \(id) stays parked at the corner")
        }
        check(Self.transitions(of: engine).prewarmed.isEmpty,
              "a park warms nothing by itself: the resizes are queued, and a capture now reads the old size")
        engine.applier.onWriteResults?([engine.catalog.records[ids[0]]!, engine.catalog.records[ids[1]]!], [])
        check(Set(Self.transitions(of: engine).prewarmed) == [ids[0], ids[1]],
              "the windows a park resized warm their slide snapshots once their resize is written (warmed \(Self.transitions(of: engine).prewarmed))")
        engine.applier.onWriteResults?([], [engine.catalog.records[ids[2]]!])
        check(Set(Self.transitions(of: engine).prewarmed) == [ids[0], ids[1]],
              "a resize the app refused warms no snapshot (warmed \(Self.transitions(of: engine).prewarmed))")
    }

    /// Opening or closing a reserved region (the side panel), changing gaps on reload, or
    /// closing a window in a hidden workspace pre-sizes every affected window immediately:
    /// off-screen horizontally scrolled columns in the active workspace and every window (visible
    /// page and off-screen columns) of inactive workspaces, warming slide snapshots whenever
    /// slides animate even while glides are instant.
    mutating func relayoutAllPresizesInactiveWorkspacesAndOffscreenColumns() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 8
        config.outerGap = 8
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let transitions = ScriptedTransitions(glidesInstant: true, slidesInstant: false)
        engine.transitionExtension = transitions
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let region = ScriptedRegion()
        region.reservation = RegionReservation(
            monitor: monitor.id, width: 300, open: false, reserves: false, maximized: false, selected: nil
        )
        guard let source = engine.serving("region-test", { engine.claim(region: region) }) else {
            check(false, "fixture: claims the region")
            return
        }
        let activeIDs = (1...3).map { WindowId(994_100 + $0) }
        let inactiveIDs = (4...6).map { WindowId(994_100 + $0) }
        let distantID = WindowId(994_107)
        for id in activeIDs + inactiveIDs + [distantID] {
            let record = Self.isolatedRecord(id, on: monitor, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let first = engine.store.activeWorkspace(for: monitor.id)!
        first.state = WorkspaceState(columns: activeIDs.map { [$0] }, focused: activeIDs[0])
        let second = engine.store.ensureWorkspace(id: 2, for: monitor.id)!
        second.state = WorkspaceState(columns: inactiveIDs.map { [$0] }, focused: inactiveIDs[0])
        let secondIndex = engine.store.index(ofWorkspace: second.id, for: monitor.id) ?? 1
        let third = engine.store.ensureWorkspace(id: 3, for: monitor.id)!
        third.state = WorkspaceState(columns: [[distantID]], focused: distantID)
        let thirdIndex = engine.store.index(ofWorkspace: third.id, for: monitor.id) ?? 2

        engine.relayoutAll(animated: false)
        let fullColumnWidth = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[activeIDs[0]]!.width
        for id in activeIDs + inactiveIDs {
            let applied = engine.lastApplied[id] ?? Box()
            check(near(applied.width, fullColumnWidth),
                  "baseline: window \(id) starts at full column width (\(applied.width) vs \(fullColumnWidth))")
        }
        check(Parker().isParked(engine.lastApplied[activeIDs[2]] ?? Box(), monitors: [monitor]),
              "baseline: off-screen horizontal-scroll window on active workspace is parked")
        for id in inactiveIDs {
            check(Parker().isParked(engine.lastApplied[id] ?? Box(), monitors: [monitor]),
                  "baseline: inactive workspace window \(id) is parked")
        }
        engine.snapshotWarms.removeAll()

        // Open the side panel: reserves width on monitor 1.
        region.reservation = RegionReservation(
            monitor: monitor.id, width: 300, open: true, reserves: true, maximized: false, selected: nil
        )
        source.relayoutAll(animated: source.transitionsAnimate)
        let narrowColumnWidth = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[activeIDs[0]]!.width
        check(narrowColumnWidth < fullColumnWidth - 50,
              "fixture: opening the region narrows each column (\(narrowColumnWidth) < \(fullColumnWidth))")
        for id in activeIDs {
            let applied = engine.lastApplied[id] ?? Box()
            check(near(applied.width, narrowColumnWidth),
                  "open panel pre-sizes active workspace window \(id) including off-screen scroll (\(applied.width) vs \(narrowColumnWidth))")
        }
        check(Parker().isParked(engine.lastApplied[activeIDs[2]] ?? Box(), monitors: [monitor]),
              "open panel keeps active off-screen scroll window parked")
        for id in inactiveIDs {
            let applied = engine.lastApplied[id] ?? Box()
            check(near(applied.width, narrowColumnWidth) && Parker().isParked(applied, monitors: [monitor]),
                  "open panel pre-sizes inactive workspace window \(id) while parked (\(applied.width) vs \(narrowColumnWidth))")
        }
        let distantNarrow = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: thirdIndex)[distantID]!.width
        let distantApplied = engine.lastApplied[distantID] ?? Box()
        check(near(distantApplied.width, distantNarrow) && Parker().isParked(distantApplied, monitors: [monitor]),
              "open panel also pre-sizes distant inactive workspace window (\(distantApplied.width) vs \(distantNarrow))")
        // Even with glidesInstant == true (default), slidesInstant == false warms snapshots for
        // adjacent workspaces once resizes land, without warming distant workspaces.
        engine.applier.onWriteResults?((inactiveIDs + [distantID]).compactMap { engine.catalog.records[$0] }, [])
        check(Set(transitions.prewarmed) == Set(inactiveIDs),
              "adjacent inactive windows warm slide snapshots with instant glides while distant workspaces do not (warmed \(transitions.prewarmed))")

        // Close the side panel: restores full width across active off-screen and inactive workspaces.
        region.reservation = RegionReservation(
            monitor: monitor.id, width: 300, open: false, reserves: false, maximized: false, selected: nil
        )
        source.relayoutAll(animated: source.transitionsAnimate)
        for id in activeIDs + inactiveIDs {
            let applied = engine.lastApplied[id] ?? Box()
            check(near(applied.width, fullColumnWidth),
                  "close panel restores full width for window \(id) (\(applied.width) vs \(fullColumnWidth))")
        }
        check(Parker().isParked(engine.lastApplied[activeIDs[2]] ?? Box(), monitors: [monitor]),
              "close panel keeps active off-screen scroll window parked")
        for id in inactiveIDs {
            check(Parker().isParked(engine.lastApplied[id] ?? Box(), monitors: [monitor]),
                  "close panel keeps inactive workspace window \(id) parked")
        }

        // Config reload changing gaps (without changing visibleColumns) also pre-sizes inactive workspaces.
        var widerGap = config
        widerGap.outerGap = 40
        engine.reloadConfig(widerGap)
        let widerGapWidth = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: secondIndex)[inactiveIDs[0]]!.width
        check(widerGapWidth < fullColumnWidth - 10, "fixture: larger outer gap narrows columns")
        for id in inactiveIDs {
            let applied = engine.lastApplied[id] ?? Box()
            check(near(applied.width, widerGapWidth) && Parker().isParked(applied, monitors: [monitor]),
                  "reloadConfig gap change pre-sizes inactive window \(id) (\(applied.width) vs \(widerGapWidth))")
        }

        // Closing windows in an inactive workspace until one remains pre-sizes the lone survivor.
        engine.windowDestroyedNow(inactiveIDs[2], verifiedListedOwnerPID: .some(nil))
        engine.windowDestroyedNow(inactiveIDs[1], verifiedListedOwnerPID: .some(nil))
        let soloWidth = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: secondIndex)[inactiveIDs[0]]!.width
        let survivor = engine.lastApplied[inactiveIDs[0]] ?? Box()
        check(near(survivor.width, soloWidth) && Parker().isParked(survivor, monitors: [monitor]),
              "closing windows in an inactive workspace pre-sizes the remaining window (\(survivor.width) vs \(soloWidth))")

        // Visible windows drain before parked windows on the same application lane even though
        // a bottom-left park has a smaller x coordinate.
        let writer = ScriptedWriter()
        let orderLock = NSLock()
        var writtenOrder: [WindowId] = []
        writer.write = { _, record, _ in
            orderLock.lock()
            if writtenOrder.last != record.windowID { writtenOrder.append(record.windowID) }
            orderLock.unlock()
            return true
        }
        let orderedApplier = FrameApplier(writer: writer)
        let parkedRec = WindowRecord(
            windowID: WindowId(994_190), pid: 77_101, ownerName: "kitty", title: "parked",
            classification: .tiled, frame: Box(x: -487, y: 799, width: 488, height: 784)
        )
        let visibleRec = WindowRecord(
            windowID: WindowId(994_191), pid: 77_101, ownerName: "kitty", title: "visible",
            classification: .tiled, frame: Box(x: 8, y: 8, width: 488, height: 784)
        )
        let gate = DispatchSemaphore(value: 0)
        writer.lane(for: 77_101).async { gate.wait() }
        orderedApplier.enqueue(
            parkedRec, frame: Box(x: -333, y: 799, width: 334, height: 784), verifiable: false, background: true
        )
        orderedApplier.enqueue(
            visibleRec, frame: Box(x: 8, y: 8, width: 334, height: 784), verifiable: true, background: false
        )
        gate.signal()
        orderedApplier.flushAndWait()
        check(writtenOrder == [visibleRec.windowID, parkedRec.windowID],
              "visible windows drain before parked windows on the same app lane (got \(writtenOrder))")
    }

    mutating func shutdownRestoresAParkedFloatToItsSavedFrame() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        let saved = Box(x: 300, y: 200, width: 400, height: 300)
        let record = WindowRecord(
            windowID: WindowId(30), pid: 111,
            ownerName: "kitty", title: "", classification: .tiled, frame: saved)
        record.tilingMode = .userFloating
        engine.catalog.register(record)
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        engine.store.workspaces(for: monitor.id)[1].floating[WindowId(30)] = saved
        engine.applyFrame(WindowId(30), saved, on: monitor.id)
        engine.park(monitorID: monitor.id, workspaceIndex: 1)
        check(
            engine.parker.isParked(engine.lastApplied[WindowId(30)] ?? Box(), monitors: engine.store.monitors),
            "fixture: the float of the inactive workspace is parked"
        )
        engine.shutdownRestore()
        let area = engine.tilingArea(for: monitor)
        let restored = engine.lastApplied[WindowId(30)] ?? Box()
        check(
            restored == saved.clamped(into: area)
                && !engine.parker.isParked(restored, monitors: engine.store.monitors),
            "shutdown brings a parked float back to the frame its workspace saved, not to the park corner pushed into the area (got \(restored))"
        )
    }

    /// A drop out of a workspace that is not shown leaves the windows behind in another layout:
    /// a column of one where there were two. That layout is laid out where the workspace is,
    /// parked, or the switch to it writes the resize under the slide.
    mutating func aDropOutOfAnInactiveWorkspaceParksTheWindowsThatStay() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        for asFloat in [false, true] {
            let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            let moved = Self.isolatedRecord(994_021, on: monitor, space: 7)
            let staying = Self.isolatedRecord(994_022, on: monitor, space: 7)
            let host = Self.isolatedRecord(994_023, on: monitor, space: 7)
            for record in [moved, staying, host] {
                record.offScreen = false
                engine.catalog.register(record)
            }
            let shown = engine.store.activeWorkspace(for: monitor.id)!
            shown.state = WorkspaceState(columns: [[host.windowID]], focused: host.windowID)
            let hidden = engine.store.ensureWorkspace(id: 2, for: monitor.id)!
            hidden.state = WorkspaceState(columns: [[moved.windowID], [staying.windowID]], focused: moved.windowID)
            engine.relayout(monitor: monitor, animated: false)
            let hiddenIndex = engine.store.index(ofWorkspace: hidden.id, for: monitor.id) ?? -1
            engine.park(monitorID: monitor.id, workspaceIndex: hiddenIndex)
            let area = engine.tilingArea(for: monitor)
            guard let half = engine.lastApplied[moved.windowID]?.width else {
                check(false, "the fixture parks the two columns")
                continue
            }
            check(half > 0 && half < area.width, "fixture: two columns park at less than the area (\(half))")
            if asFloat { moved.tilingMode = .userFloating }
            check(engine.overviewDrop(id: moved.windowID, into: Self.workspaceAddress(engine, monitor.id, 0),
                                      contentPoint: Point(x: 100, y: 100)),
                  "the drop onto the shown workspace lands (as a float: \(asFloat))")
            let rest = engine.lastApplied[staying.windowID] ?? Box()
            check(near(rest.width, area.width) && Parker().isParked(rest, monitors: [monitor]),
                  "the window left behind takes the size of the layout it keeps, parked (as a float: \(asFloat); got \(rest.width)x\(rest.height), layout \(area.width)x\(area.height))")
            engine.focusController.cancelPendingFocus()
        }
    }

    /// A tile dropped as a float onto another workspace of the same display leaves the shown
    /// workspace a column short: it is laid out again where it is, as a landing on another
    /// display has it. (Dec 18: the float landing laid out no display, and the window that
    /// stayed kept half the area beside a hole.)
    mutating func aFloatLandingLaysOutTheActiveWorkspaceItLeft() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let moved = Self.isolatedRecord(994_031, on: monitor, space: 7)
        let host = Self.isolatedRecord(994_032, on: monitor, space: 7)
        for record in [moved, host] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        let shown = engine.store.activeWorkspace(for: monitor.id)!
        shown.state = WorkspaceState(columns: [[host.windowID], [moved.windowID]], focused: moved.windowID)
        let gridOff = engine.store.ensureWorkspace(id: 2, for: monitor.id)!
        gridOff.grid = .off(kept: WorkspaceState())
        engine.relayout(monitor: monitor, animated: false)
        let hiddenIndex = engine.store.index(ofWorkspace: gridOff.id, for: monitor.id) ?? -1
        engine.park(monitorID: monitor.id, workspaceIndex: hiddenIndex)
        let area = engine.tilingArea(for: monitor)
        guard let half = engine.lastApplied[moved.windowID]?.width else {
            check(false, "the fixture shows two columns")
            return
        }
        check(half > 0 && half < area.width, "fixture: two columns share the area (\(half))")
        check(engine.overviewDrop(id: moved.windowID, into: Self.workspaceAddress(engine, monitor.id, hiddenIndex),
                                  contentPoint: Point(x: 100, y: 100)),
              "the drop onto the workspace without a grid lands as a float")
        let rest = engine.lastApplied[host.windowID] ?? Box()
        check(near(rest.width, area.width) && !Parker().isParked(rest, monitors: [monitor]),
              "the shown workspace the tile left is laid out again: its window takes the whole area (got \(rest.width), area \(area.width))")
        engine.focusController.cancelPendingFocus()
    }

    /// A float dropped from a workspace without a grid onto one with a grid is a column again,
    /// and the workspace it left is seen to: one left empty and not shown on another display is
    /// pruned, as after any drop. (Dec 18: the landing looked for the window's column, found
    /// none, and skipped the display it came from.)
    mutating func aFloatDroppedIntoAGridPrunesWhereItCameFrom() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        let moved = Self.isolatedRecord(994_041, on: b, space: 8)
        let host = Self.isolatedRecord(994_042, on: a, space: 7)
        for record in [moved, host] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        let shown = engine.store.activeWorkspace(for: a.id)!
        shown.state = WorkspaceState(columns: [[host.windowID]], focused: host.windowID)
        let gridOff = engine.store.ensureWorkspace(id: 2, for: b.id)!
        gridOff.grid = .off(kept: WorkspaceState())
        gridOff.floating[moved.windowID] = Box(x: 40, y: 40, width: 400, height: 300)
        moved.tilingMode = .gridOffFloating
        engine.relayout(monitor: a, animated: false)
        engine.relayout(monitor: b, animated: false)
        let hiddenIndex = engine.store.index(ofWorkspace: gridOff.id, for: b.id) ?? -1
        check(hiddenIndex >= 0, "fixture: the float sits on a workspace of its display that is not shown")
        let shownIndex = engine.store.index(ofWorkspace: shown.id, for: a.id) ?? 0
        check(engine.overviewDrop(id: moved.windowID, into: Self.workspaceAddress(engine, a.id, shownIndex),
                                  contentPoint: Point(x: 100, y: 100)),
              "the drop onto the shown workspace with a grid lands")
        check(shown.state.columns.flatMap { $0 }.contains(moved.windowID),
              "the float is a column of the destination (columns \(shown.state.columns))")
        check(engine.store.index(ofWorkspace: gridOff.id, for: b.id) == nil,
              "the workspace the float left, empty and not shown on its display, is pruned (\(engine.store.workspaces(for: b.id).map { $0.id }))")
        engine.focusController.cancelPendingFocus()
    }

    /// A topology that waits for its confirmation holds a timer and a suspended display. The
    /// timer's fire commits a snapshot, writes frames and relayouts, none of which a shut-down
    /// engine may do to windows it just restored.
    mutating func shutdownEndsTheSpaceChangeConfirmation() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        Self.scriptedPlatform(of: engine).spaces = { _ in
            SpaceSight.Snapshot(displays: [monitor.id: .init(id: 8, isUserSpace: true)], focusedSpace: 8, separateSpaces: true)
        }
        engine.sessionSpaceDidChange()
        check(engine.spaceChangeConfirmTimer?.isValid == true, "fixture: the moved topology waits for its confirmation")
        engine.shutdownRestore()
        check(engine.spaceChangeConfirmTimer?.isValid != true, "shutdown ends the timer of the pending confirmation")
    }

    mutating func shutdownUnparksTheWindowsOfOtherSpaces() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        func record(_ id: Int, space: Int) -> WindowRecord {
            let record = WindowRecord(
                windowID: WindowId(id), pid: 111,
                ownerName: "kitty", title: "", classification: .tiled,
                frame: Box(x: 0, y: 0, width: 1000, height: 800)
            )
            record.spaceID = space
            return record
        }
        let shown = record(31, space: 7)
        let hidden = record(32, space: 7)
        let float = record(33, space: 7)
        engine.catalog.register(shown)
        engine.catalog.register(hidden)
        engine.catalog.register(float)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[shown.windowID]], focused: shown.windowID)
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        let parkedWorkspace = engine.store.workspaces(for: monitor.id)[1]
        parkedWorkspace.state = WorkspaceState(columns: [[hidden.windowID]], focused: hidden.windowID)
        let saved = Box(x: 300, y: 200, width: 400, height: 300)
        parkedWorkspace.floating[float.windowID] = saved
        engine.applyFrame(float.windowID, saved, on: monitor.id)
        engine.park(monitorID: monitor.id, workspaceIndex: 1)
        check(
            engine.parker.isParked(engine.lastApplied[hidden.windowID] ?? Box(), monitors: engine.store.monitors),
            "fixture: the window of the inactive workspace is parked"
        )
        engine.commitSpaceChange(to: 8)
        check(
            engine.spaceContexts[Engine.SpaceContextKey(monitor: monitor.id, space: 7)] != nil,
            "fixture: the first Space's workspaces are boxed"
        )
        // The scan after the switch reports the boxed windows off-screen: they are not on the shown Space.
        for id in [shown.windowID, hidden.windowID, float.windowID] { engine.catalog.records[id]?.offScreen = true }
        engine.shutdownRestore()
        let restored = engine.lastApplied[hidden.windowID] ?? Box()
        let area = engine.tilingArea(for: monitor)
        let restoredFloat = engine.lastApplied[float.windowID] ?? Box()
        check(
            !engine.parker.isParked(restored, monitors: engine.store.monitors)
                && restored == restored.clamped(into: area) && restored.width > 1,
            "shutdown brings a window parked in another Space back onto its display (got \(restored))"
        )
        check(
            restoredFloat == saved.clamped(into: area),
            "shutdown gives a float of another Space the frame its workspace saved (got \(restoredFloat))"
        )
    }

    mutating func shutdownUnparksAMinimizedMember() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        func record(_ id: Int) -> WindowRecord {
            WindowRecord(
                windowID: WindowId(id), pid: 111,
                ownerName: "kitty", title: "", classification: .tiled,
                frame: Box(x: 0, y: 0, width: 1000, height: 800)
            )
        }
        let shown = record(41)
        let minimized = record(42)
        engine.catalog.register(shown)
        engine.catalog.register(minimized)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[shown.windowID]], focused: shown.windowID)
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        engine.store.workspaces(for: monitor.id)[1].state = WorkspaceState(columns: [[minimized.windowID]], focused: minimized.windowID)
        engine.park(monitorID: monitor.id, workspaceIndex: 1)
        // Minimized while parked: the listing reports it off-screen from then on.
        minimized.offScreen = true
        engine.shutdownRestore()
        let restored = engine.lastApplied[minimized.windowID] ?? Box()
        check(
            !engine.parker.isParked(restored, monitors: engine.store.monitors) && restored.width > 1,
            "shutdown gives a minimized member of a hidden workspace a frame on the display (got \(restored))"
        )
    }

    mutating func repeatedFollowMouseBailIsOneTraceLinePerSecond() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var now: CFAbsoluteTime = 100
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor], clock: { now })
        engine.stateWriter = StateWriter { _ in true }
        guard let path = Trace.destinationOverride?.logPath else {
            check(false, "fixture: the self-test trace has a fixture destination")
            return
        }
        func traceText() -> String {
            let attributed = try? FileManager.default.attributesOfItem(atPath: path)
            guard (attributed?[.size] as? Int) ?? 0 > 0 else { return "" }
            return (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        }
        func bailLines(since start: Int) -> Int {
            traceText().dropFirst(start).split(separator: "\n").filter { $0.contains("follow-mouse bail") }.count
        }
        let before = traceText().count
        let gap = Point(x: monitor.frame.x + 10, y: monitor.frame.y + 10)
        // A second of pointer travel through the gaps: ten polls and a mouseMoved between each.
        for step in 0..<10 {
            now = 100 + Double(step) / 10
            engine.focusWindow(at: gap)
            engine.focusWindow(at: Point(x: gap.x + Double(step), y: gap.y))
        }
        check(bailLines(since: before) == 1, "a bail for one reason is one trace line a second, however often the pointer asks (wrote \(bailLines(since: before)))")
        now = 101
        engine.focusWindow(at: gap)
        check(bailLines(since: before) == 2, "the same bail is logged again once a second has passed (wrote \(bailLines(since: before)))")
    }

    mutating func parkedWindowKeptByThePlatformIsNotDrift() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let engine = Self.isolatedEngine(config: config, monitors: [monitor],
                                         clock: { CFAbsoluteTimeGetCurrent() + 10 })
        engine.activeSpaceID = 1
        engine.spaceOfDisplay = [monitor.id: 1]
        engine.stateWriter = StateWriter { _ in true }
        let writeLock = NSLock()
        var writes: [WindowId: Int] = [:]
        let writer = SelfTest.scriptedWriter(of: engine)
        writer.write = { _, record, _ in
            let id = record.windowID
            writeLock.lock()
            writes[id, default: 0] += 1
            writeLock.unlock()
            return true
        }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        let policy = LayoutPolicy(visibleColumns: 2)
        let ids: Set<WindowId> = [1, 2, 3]
        var updates: [WindowId: Box] = [:]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: updates,
                  discovered: [], observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: ids)
        }
        let pid: pid_t = 993_001
        for id in [WindowId(1), WindowId(2), WindowId(3)] {
            Model.insert(&workspace.state, id, nil, policy: policy)
            let record = Self.isolatedRecord(id, on: monitor, space: 1, pid: pid)
            record.offScreen = false
            engine.catalog.register(record)
        }
        engine.fullReconcile()
        engine.applier.cancelPending(windowIDs: ids)
        writer.lane(for: pid).sync {}
        for id in ids { engine.applier.forget(window: id) }
        var settled: [WindowId: Box] = [:]
        for id in ids {
            let box = engine.lastApplied[id]!
            engine.catalog.records[id]!.frame = box
            settled[id] = box
        }
        guard let parked = ids.first(where: { (settled[$0]!.x + settled[$0]!.width) <= 1 }) else {
            check(false, "the third column is parked with one point showing")
            return
        }
        let target = settled[parked]!
        func writtenCount(_ id: WindowId) -> Int {
            writeLock.lock()
            defer { writeLock.unlock() }
            return writes[id] ?? 0
        }
        func writesDuring(_ body: () -> Void) -> Int {
            writeLock.lock()
            writes = [:]
            writeLock.unlock()
            body()
            writer.lane(for: pid).sync {}
            engine.applier.cancelPending(windowIDs: ids)
            writer.lane(for: pid).sync {}
            for id in ids { engine.applier.forget(window: id) }
            return writtenCount(parked)
        }
        let kept = Box(x: target.x, y: 768, width: target.width, height: target.height)
        let repeated = writesDuring {
            updates = settled.merging([parked: kept]) { _, new in new }
            engine.catalog.records[parked]!.frame = kept
            engine.fullReconcile()
        }
        check(repeated == 0, "a parked window the platform kept 32 points of is not written again")
        let stray = Box(x: target.x, y: 700, width: target.width, height: target.height)
        let repaired = writesDuring {
            updates = settled.merging([parked: stray]) { _, new in new }
            engine.catalog.records[parked]!.frame = stray
            engine.fullReconcile()
        }
        check(repaired > 0, "a parked window 100 points above the corner is written back")
    }

    mutating func raiseOrderContract() {
        let area = Box(x: 0, y: 0, width: 1000, height: 800)
        let boxes: [WindowId: Box] = [
            10: Box(x: 0, y: 0, width: 500, height: 400),
            11: Box(x: 0, y: 405, width: 500, height: 395),
            20: Box(x: 505, y: 0, width: 495, height: 800),
            30: Box(x: 1005, y: 0, width: 495, height: 800),
        ]
        let columns: [[WindowId]] = [[10, 11], [20], [30]]
        let floating: [(id: WindowId, frame: Box, pinned: Bool)] = [
            (id: 98, frame: Box(x: -600, y: 0, width: 100, height: 100), pinned: true),
            (id: 99, frame: Box(x: -600, y: 0, width: 100, height: 100), pinned: false),
        ]

        let page1 = Engine.raiseOrder(
            columns: columns, boxes: boxes, viewport: 0, area: area,
            floating: floating, focused: 11
        )
        check(
            page1 == [10, 20, 98, 11],
            "raise order: visible reading order, pinned included, off-screen floating and off-viewport columns excluded, focused last"
        )

        let page2 = Engine.raiseOrder(
            columns: columns, boxes: boxes, viewport: 505, area: area,
            floating: floating, focused: nil
        )
        check(page2 == [20, 30, 98], "raise order: panned page raises only its columns")

        check(
            Engine.panFocusTarget(focused: 10, visibleOrder: [20, 30], pageAnchor: 20) == 20,
            "pan focus: hidden first column hands keyboard focus to the new page anchor"
        )
        check(
            Engine.panFocusTarget(focused: 20, visibleOrder: [20, 30], pageAnchor: 20) == nil,
            "pan focus: a window shared by both pages keeps focus"
        )
        check(
            Engine.panFocusTarget(focused: nil, visibleOrder: [20, 30], pageAnchor: 20) == 20,
            "pan focus: nil focus (or floating/off-workspace focus) falls back to the page anchor"
        )
        check(
            Engine.panFocusTarget(focused: 99, visibleOrder: [20, 30], pageAnchor: 20, focusedIsPanel: true) == nil,
            "pan focus: the docked panel keeps focus — it is never in the tiling's raise order"
        )
        check(
            Engine.panFocusTarget(focused: 99, visibleOrder: [20, 30], pageAnchor: 20, focusedIsPanel: false) == 20,
            "pan focus: a non-panel window outside the raise order still hands off to the anchor"
        )

    }

    mutating func hoverTargetsUseLiveWorkspaceMembership() {
        let area = Box(width: 1708, height: 1038)
        let monitor = MonitorInfo(id: 901, workArea: area, frame: area)
        let other = Self.isolatedDisplay(902, x: 2000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor, other])
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        let tiles: [WindowId: Box] = [
            10: Box(x: 0, y: 38, width: 850, height: 1000),
            20: Box(x: 800, y: 38, width: 908, height: 1000),
        ]
        workspace.state.columns = [[20], [10]]
        engine.lastLayoutBoxes = tiles
        engine.lastLayoutBoxes[1] = area
        let floating = Box(x: 400, y: 400, width: 300, height: 200)
        for id: WindowId in [99, 55, 42] {
            let record = Self.isolatedRecord(id, on: monitor, space: 7)
            record.tilingMode = .userFloating
            record.frame = floating
            record.offScreen = false
            engine.catalog.register(record)
            if id == 99 {
                workspace.floating[id] = floating
            } else {
                engine.pinnedPlacements[id] = .init(monitor: id == 55 ? monitor.id : other.id, frame: floating)
            }
        }
        for x in stride(from: -50.0, through: 1750.0, by: 97.0) {
            for y in stride(from: -50.0, through: 1080.0, by: 89.0) {
                let point = Point(x: x, y: y)
                let tile = tiles.filter { $0.value.contains(point) }.keys.min()
                let expected = floating.contains(point) ? WindowId(55) : tile
                check(engine.ringHoverTarget(at: point) == expected,
                      "hover resolves workspace tiles and local floats at (\(Int(x)), \(Int(y)))")
            }
        }
        check(engine.ringHoverTarget(at: Point(x: 810, y: 100)) == 10,
              "overlapping tiles resolve to the lowest matching window id")
        engine.pinnedPlacements[55] = nil
        check(engine.ringHoverTarget(at: Point(x: 500, y: 500)) == 99,
              "the workspace float wins over a tile without a local pin")
    }

    mutating func dropJudgingFollowsCursor() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                            frame: Box(x: 0, y: 0, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        Self.scriptedPlatform(of: engine).pointer = { Point(x: 990, y: 400) }
        let record = WindowRecord(windowID: 77, pid: 993_001,
                                  ownerName: "drop", title: "", classification: .tiled,
                                  frame: Box(x: 100, y: 100, width: 400, height: 300))
        record.spaceID = 1
        engine.catalog.register(record)
        check(engine.dropJudgingPoint(id: 77) == Point(x: 990, y: 400),
            "drop judging follows the cursor, not the dragged body")
    }

    /// A parked window leaves a one-point strip inside a display without an outer gap. The pointer
    /// over that strip moves no focus, as a click there selects no window.
    /// A move to a new workspace while a glide is live lands in the new workspace: settling the
    /// glide's publication must not prune the empty workspace the move is about to fill.
    /// The same move without following parks the workspace it filled, not the entry that took
    /// the pruned one's index.
    mutating func aMoveWithoutFollowDuringAGlideParksTheWorkspaceItFilled() {
        let monitor = Self.isolatedDisplay(968, x: 968_000)
        var config = Config()
        config.visibleColumns = 2
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let transitions = ScriptedTransitions()
        transitions.neverSettles = true
        engine.transitionExtension = transitions
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let ids: [WindowId] = [994_021, 994_022]
        for id in ids {
            let record = Self.isolatedRecord(id, on: monitor, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
        }
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[ids[0]]], focused: ids[0])
        engine.store.ensureWorkspace(id: 3, for: monitor.id)!.state = WorkspaceState(columns: [[ids[1]]], focused: ids[1])
        engine.focusedWindowID = ids[0]
        engine.relayout(monitor: monitor, animated: false)
        engine.relayout(monitor: monitor, animated: true)
        check(engine.hasActiveTransition(on: monitor.id), "fixture: a glide is live")
        check(engine.moveNodeToWorkspace(target: .id(2), follow: false) == .applied, "the move applies")
        let filled = engine.store.workspaces(for: monitor.id)
        check(filled.map(\.id) == [1, 2, 3] && filled.first { $0.id == 2 }?.state.columns.contains([ids[0]]) == true
              && engine.parker.isParked(engine.lastApplied[ids[0]] ?? Box(), monitors: engine.store.monitors)
              && engine.store.workspaces(for: monitor.id).first { $0.id == 3 }?.state.columns == [[ids[1]]],
              "the new workspace holds the window and is the one parked: \(filled.map(\.id)) \(String(describing: filled.first { $0.id == 2 }?.state.columns)) frame=\(String(describing: engine.lastApplied[ids[0]])) parked=\(engine.parker.isParked(engine.lastApplied[ids[0]] ?? Box(), monitors: engine.store.monitors)) ws3=\(String(describing: engine.store.workspaces(for: monitor.id).first { $0.id == 3 }?.state.columns))")
    }

    mutating func aMoveToANewWorkspaceDuringAGlideStillLandsThere() {
        let monitor = Self.isolatedDisplay(967, x: 967_000)
        var config = Config()
        config.visibleColumns = 2
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let transitions = ScriptedTransitions()
        transitions.neverSettles = true
        engine.transitionExtension = transitions
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let id = WindowId(994_011)
        let record = Self.isolatedRecord(id, on: monitor, space: 7)
        record.offScreen = false
        engine.catalog.register(record)
        let first = engine.store.activeWorkspace(for: monitor.id)!
        first.state = WorkspaceState(columns: [[id]], focused: id)
        engine.focusedWindowID = id
        engine.relayout(monitor: monitor, animated: false)
        engine.relayout(monitor: monitor, animated: true)
        check(engine.hasActiveTransition(on: monitor.id), "fixture: a glide is live")
        check(engine.moveNodeToWorkspace(target: .next, follow: true) == .applied, "the move applies")
        let moved = engine.store.workspaces(for: monitor.id).first { $0.id == 2 }
        let assignment = engine.assignment(of: id)
        check(moved?.state.columns.contains([id]) == true && engine.store.activeWorkspace(for: monitor.id) === moved
              && assignment?.index == engine.store.index(ofWorkspace: 2, for: monitor.id),
              "the window sits in the new workspace, which is shown: \(engine.store.workspaces(for: monitor.id).map(\.id)) active=\(String(describing: engine.store.activeWorkspace(for: monitor.id)?.id)) columns=\(String(describing: moved?.state.columns)) assignment=\(String(describing: assignment))")
    }

    mutating func followMouseIgnoresParkedWindows() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                            frame: Box(x: 0, y: 0, width: 1000, height: 800))
        var config = Config()
        config.outerGap = 0
        let engine = Self.isolatedEngine(config: config, monitors: [a])
        engine.activeSpaceID = 1
        engine.spaceOfDisplay = [a.id: 1]
        engine.stateWriter = StateWriter { _ in true }
        let parked: WindowId = 997_801
        let shown: [WindowId] = [997_802, 997_803]
        for id in [parked] + shown {
            engine.catalog.register(Self.isolatedRecord(id, on: a, space: 1))
        }
        engine.store.activeWorkspace(for: a.id)!.state.columns = shown.map { [$0] } + [[parked]]
        engine.focusedWindowID = shown[0]
        let seen: Set<WindowId> = Set([parked] + shown)
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: seen, frameUpdates: [:],
                 discovered: [], observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: seen)
        }
        engine.fullReconcile()
        engine.relayout(monitor: a, animated: false)
        let strip = engine.lastLayoutBoxes[parked]!
        check(strip.x + strip.width == 1 && strip.y == 799, "fixture: the third column is parked at the left edge")
        _ = engine.focusWindow(at: Point(x: 0, y: 799))
        check(engine.focusedWindowID == shown[0], "the pointer over a parked window's strip moves no focus")
    }

    mutating func followMouseMemoRebuildRules() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                            frame: Box(x: 0, y: 0, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        engine.activeSpaceID = 1
        engine.spaceOfDisplay = [a.id: 1]
        engine.stateWriter = StateWriter { _ in true }
        let record = WindowRecord(windowID: 55, pid: 993_001,
                                  ownerName: "memo", title: "", classification: .tiled,
                                  frame: Box(x: 20, y: 60, width: 200, height: 160))
        record.spaceID = 1
        record.offScreen = true
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: a.id)!.state.columns = [[55]]
        engine.focusedWindowID = 55
        let seen: Set<WindowId> = [55]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: seen, frameUpdates: [:],
                 discovered: [], observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: seen)
        }
        engine.fullReconcile()
        engine.relayout(monitor: a, animated: false)
        let inside = Point(x: 120, y: 140)

        _ = engine.focusWindow(at: inside)
        check(engine.followMouseMemo != nil, "follow memo: the first event builds the context")
        let built = engine.followMouseMemo
        _ = engine.focusWindow(at: inside)
        check(engine.followMouseMemo?.key == built?.key, "follow memo: an identical key reuses the cached context")

        let outside = Point(x: 0, y: 0)
        check(engine.focusWindow(at: outside) == nil && engine.followMouseProbe?.point == outside,
              "pointer poll: a pointer over no window is remembered with the state it saw")
        engine.frameEvidenceVersion &+= 1
        _ = engine.focusWindow(at: inside)
        check(engine.followMouseMemo?.key != built?.key, "follow memo: a frame-evidence bump rebuilds")

        engine.store.setActiveWorkspace(index: 0, for: a.id)
        _ = engine.store.ensureWorkspace(id: 2, for: a.id)
        engine.store.setActiveWorkspace(index: 1, for: a.id)
        _ = engine.focusWindow(at: Point(x: 120, y: 700))
        check(engine.followMouseProbe?.key != built?.key, "follow memo: a workspace routing change rebuilds")
    }

    mutating func followMouseSeesFloatMovingIntoEmptyHit() {
        let monitor = Self.isolatedDisplay(981, x: 100_000)
        let point = Point(x: monitor.frame.x + 600, y: 200)
        for pinned in [false, true] {
            let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
            let platform = Self.scriptedPlatform(of: engine)
            platform.surfaces = { [] }
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            let record = Self.isolatedRecord(995_331, on: monitor, space: 7)
            record.tilingMode = .userFloating
            record.offScreen = false
            let id = record.windowID
            engine.catalog.register(record)
            if pinned {
                engine.pinnedPlacements[id] = .init(monitor: monitor.id, frame: record.frame)
            } else {
                engine.store.activeWorkspace(for: monitor.id)?.floating[id] = record.frame
            }
            check(engine.focusWindow(at: point) == nil, "a float away from the pointer does not take focus")
            let moved = Box(x: point.x - 50, y: point.y - 50, width: 300, height: 200)
            platform.readScan = { known, _ in
                .init(knownAtScanStart: known, seen: [id], frameUpdates: [id: moved], discovered: [],
                      observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: [id])
            }
            engine.catalog.refresh()
            check(engine.focusWindow(at: point) == id,
                  "the next pointer poll sees a \(pinned ? "pinned" : "workspace") float move into an empty hit")
            engine.focusController.cancelPendingFocus()
        }
    }

    mutating func focusRaiseUsesWorkspaceOverlap() {
        let monitor = Self.isolatedDisplay(953, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let target = Self.isolatedRecord(995_301, on: monitor, space: 7)
        let previous = Self.isolatedRecord(995_302, on: monitor, space: 7)
        let other = Self.isolatedRecord(995_303, on: monitor, space: 7, pid: 993_002)
        let platform = Self.scriptedPlatform(of: engine)
        platform.runningApplication = { _ in true }
        platform.frontmost = { target.pid }
        let writer = Self.scriptedWriter(of: engine)
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        for record in [target, previous, other] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        workspace.state.columns = [[target.windowID], [previous.windowID]]
        let apart = Box(x: target.frame.x + target.frame.width, y: 100, width: 300, height: 300)
        func raises() -> Bool? {
            let count = writer.focuses.count
            engine.focusedWindowID = previous.windowID
            guard engine.requestFocus(target.windowID).didApply else { return nil }
            engine.focusController.hopQueue.sync {}
            writer.lane(for: target.pid).sync {}
            let writes = writer.focuses
            guard writes.count == count + 1, writes.last?.window == target.windowID else { return nil }
            return writes.last?.raise
        }
        defer { SelfTest.retireFocusLane(for: target.pid) }
        engine.mayHaveUnownedSystemPrompt = false
        check(raises() == true, "an overlapping tile of the same app needs a raise")
        previous.frame = apart
        check(raises() == false, "touching tile edges do not require a raise")
        workspace.floating[other.windowID] = other.frame
        other.tilingMode = .userFloating
        check(raises() == false, "a foreign float does not block a same-app focus switch")
        platform.frontmost = { other.pid }
        check(raises() == true, "a cross-app focus switch raises above an overlapping float")
        other.frame = apart
        workspace.floating[other.windowID] = apart
        check(raises() == false, "cross-app focus skips a raise when all siblings are clear")
        engine.mayHaveUnownedSystemPrompt = true
        check(raises() == true, "a system prompt restores the cross-app raise")
    }

    /// A pinned float belongs to no workspace: it is shown with every one, so a focus asked for
    /// it raises it, as a window of the shown workspace is raised.
    mutating func focusRaisesAPinnedFloat() {
        let monitor = Self.isolatedDisplay(953, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        Self.scriptedPlatform(of: engine).runningApplication = { _ in true }
        let id = WindowId(995_201)
        let record = Self.isolatedRecord(id, on: monitor, space: 7)
        record.offScreen = false
        engine.catalog.register(record)
        engine.pinnedPlacements[id] = Engine.PinnedPlacement(
            monitor: monitor.id, frame: Box(x: 10, y: 10, width: 300, height: 200))
        defer { SelfTest.retireFocusLane(for: record.pid) }
        _ = engine.requestFocus(id)
        engine.focusController.hopQueue.sync {}
        ApplicationLane.of(pid: record.pid).sync {}
        check(Self.scriptedWriter(of: engine).focuses.last?.raise == true
              && Self.scriptedWriter(of: engine).focuses.last?.window == id,
              "a pinned float is raised with its focus (got \(String(describing: Self.scriptedWriter(of: engine).focuses.last)))")
    }

    mutating func followMouseTakesFocusBackFromAnotherApp() {
        let a = MonitorInfo(id: 971, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                            frame: Box(x: 0, y: 0, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        engine.activeSpaceID = 1
        engine.spaceOfDisplay = [a.id: 1]
        engine.stateWriter = StateWriter { _ in true }
        let record = WindowRecord(windowID: 55, pid: 995_001,
                                  ownerName: "front", title: "", classification: .tiled,
                                  frame: Box(x: 20, y: 60, width: 200, height: 160))
        record.spaceID = 1
        record.offScreen = true
        engine.catalog.register(record)
        engine.focusedWindowID = 55
        let seen: Set<WindowId> = [55]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: seen, frameUpdates: [:],
                 discovered: [], observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: seen)
        }
        engine.fullReconcile()
        engine.relayout(monitor: a, animated: false)
        let inside = Point(x: 120, y: 140)

        Self.scriptedPlatform(of: engine).surfaces = { [] }
        Self.scriptedPlatform(of: engine).frontmost = { 995_001 }
        check(
            engine.focusWindow(at: inside) == nil,
            "follow mouse: a still pointer over the frontmost app's window sends no focus")
        Self.scriptedPlatform(of: engine).frontmost = { 995_002 }
        check(
            engine.focusWindow(at: inside) == 55,
            "follow mouse: a stationary pointer takes focus back after the frontmost app changes")
        Self.scriptedPlatform(of: engine).frontmost = { nil }
        check(
            engine.focusWindow(at: inside) == nil,
            "follow mouse: an unknown frontmost app keeps the no-op")
        engine.followMouseProbe = nil
        Self.scriptedPlatform(of: engine).surfaces = { [] }
        Self.scriptedPlatform(of: engine).frontmost = { getpid() }
        check(
            engine.focusWindow(at: inside) == nil,
            "follow mouse: the daemon's own panel keeps the focus it has")
    }

    /// The frontmost application's focused window becomes the kernel's focus when the kernel
    /// has none, a float of a workspace without a grid too. (Dec 18: only a column member was
    /// adopted, and a float or a whole grid-off workspace was never focused.)
    mutating func theFrontmostAppsFloatBecomesTheFocus() {
        let a = MonitorInfo(id: 981, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                            frame: Box(x: 0, y: 0, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        engine.activeSpaceID = 1
        engine.spaceOfDisplay = [a.id: 1]
        engine.stateWriter = StateWriter { _ in true }
        let record = WindowRecord(windowID: 57, pid: 995_003, ownerName: "frontmost", title: "",
                                  classification: .tiled, frame: Box(x: 20, y: 60, width: 200, height: 160))
        record.spaceID = 1
        record.offScreen = false
        record.tilingMode = .userFloating
        engine.catalog.register(record)
        let workspace = engine.store.activeWorkspace(for: a.id)!
        workspace.floating[57] = record.frame
        engine.relayout(monitor: a, animated: false)
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: [57], frameUpdates: [:],
                 discovered: [], observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: [57])
        }
        SelfTest.scriptedPlatform(of: engine).frontmost = { 995_003 }
        SelfTest.scriptedPlatform(of: engine).focusedWindow = { _ in 57 }
        engine.focusedWindowID = nil
        engine.fullReconcile()
        Self.drain(pids: [995_003])
        SelfTest.drainMainQueue()
        check(engine.focusedWindowID == 57,
              "the frontmost app's float becomes the focus (focus \(String(describing: engine.focusedWindowID)))")
        engine.focusController.cancelPendingFocus()
    }

    mutating func followMouseAsksForTheFrontmostAppOnlyForTheHeldWindow() {
        let a = MonitorInfo(id: 981, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                            frame: Box(x: 0, y: 0, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        engine.activeSpaceID = 1
        engine.spaceOfDisplay = [a.id: 1]
        engine.stateWriter = StateWriter { _ in true }
        func tile(_ id: WindowId, pid: pid_t) {
            let record = WindowRecord(windowID: id, pid: pid,
                                      ownerName: "frontmost", title: "", classification: .tiled,
                                      frame: Box(x: 20, y: 60, width: 200, height: 160))
            record.spaceID = 1
            record.offScreen = true
            engine.catalog.register(record)
        }
        tile(55, pid: 995_001)
        tile(56, pid: 995_002)
        engine.store.activeWorkspace(for: a.id)!.state.columns = [[55], [56]]
        engine.focusedWindowID = 55
        let seen: Set<WindowId> = [55, 56]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: seen, frameUpdates: [:],
                 discovered: [], observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: seen)
        }
        engine.fullReconcile()
        engine.relayout(monitor: a, animated: false)
        guard let held = engine.lastLayoutBoxes[55], let other = engine.lastLayoutBoxes[56],
            other.x > held.x + held.width
        else {
            check(false, "fixture: two columns lay out side by side with a gap")
            return
        }
        let heldPoint = Point(x: held.x + held.width / 2, y: held.y + held.height / 2)
        let otherPoint = Point(x: other.x + other.width / 2, y: other.y + other.height / 2)
        let gapPoint = Point(x: (held.x + held.width + other.x) / 2, y: heldPoint.y)
        var reads = 0
        Self.scriptedPlatform(of: engine).frontmost = { reads += 1; return 995_002 }

        check(engine.focusWindow(at: gapPoint) == nil && reads == 0,
              "follow mouse: a pointer over no window does not ask who is frontmost")
        engine.followMouseProbe = nil
        check(engine.focusWindow(at: otherPoint) == 56 && reads == 0,
              "follow mouse: a pointer over another window takes the focus without that read")
        engine.focusedWindowID = 55
        engine.followMouseProbe = nil
        check(engine.focusWindow(at: heldPoint) == 55 && reads == 1,
              "follow mouse: the held window takes the focus back and asks who is frontmost")
        engine.followMouseProbe = nil
        Self.scriptedPlatform(of: engine).frontmost = { reads += 1; return 995_001 }
        check(engine.focusWindow(at: heldPoint) == nil && reads == 2,
              "follow mouse: the held window whose app is frontmost is left alone")
        engine.followMouseProbe = nil
        Self.scriptedPlatform(of: engine).surfaces = { [] }
        Self.scriptedPlatform(of: engine).frontmost = { nil }
        check(engine.focusWindow(at: heldPoint) == nil
                && reads == 2,
              "follow mouse: a frontmost read that answers nil keeps the no-op without the live read")
    }

    mutating func pointerPollSkipsStillState() {
        let a = MonitorInfo(id: 771, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                            frame: Box(x: 0, y: 0, width: 1000, height: 800))
        var now: CFAbsoluteTime = 1_000
        let engine = Self.isolatedEngine(config: Config(), monitors: [a], clock: { now })
        engine.activeSpaceID = 1
        engine.spaceOfDisplay = [a.id: 1]
        engine.stateWriter = StateWriter { _ in true }
        func tile(_ id: WindowId, _ box: Box) {
            let record = WindowRecord(windowID: id, pid: pid_t(994_000 + Int(id)),
                                      ownerName: "poll", title: "", classification: .tiled, frame: box)
            record.spaceID = 1
            record.offScreen = true
            engine.catalog.register(record)
        }
        tile(61, Box(x: 0, y: 38, width: 500, height: 762))
        tile(62, Box(x: 500, y: 38, width: 500, height: 762))
        let seen: Set<WindowId> = [61, 62]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: seen, frameUpdates: [:],
                 discovered: [], observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: seen)
        }
        engine.fullReconcile()
        engine.store.activeWorkspace(for: a.id)!.state.columns = [[61], [62]]
        engine.relayout(monitor: a, animated: false)
        engine.focusedWindowID = 61
        let over62 = Point(x: 700, y: 300)
        let menu = [ScreenSurface(id: 70, pid: 994_700, layer: 101, frame: Box(x: 600, y: 200, width: 300, height: 300))]
        Self.scriptedPlatform(of: engine).surfaces = { menu }
        check(engine.focusWindow(at: over62) == nil && engine.focusedWindowID == 61,
              "pointer poll: a popup over the window under the pointer keeps the focus")
        Self.scriptedPlatform(of: engine).surfaces = { [] }
        now += Engine.followMouseBlockerTTL
        check(engine.focusWindow(at: over62) == 62,
              "pointer poll: the same pointer is evaluated again once the popup is gone")
        check(engine.focusWindow(at: over62) == nil && engine.focusedWindowID == 62,
              "pointer poll: a pointer over the focused window has nothing to follow")
        engine.store.activeWorkspace(for: a.id)!.state.columns = [[61]]
        engine.store.activeWorkspace(for: a.id)!.state.focused = 61
        engine.relayout(monitor: a, animated: false)
        engine.focusedWindowID = 61
        check(engine.focusWindow(at: over62) == nil && engine.focusedWindowID == 61,
              "pointer poll: a pointer over the focused window after a relayout has nothing to follow")
        engine.store.activeWorkspace(for: a.id)!.state.columns = [[61], [62]]
        engine.relayout(monitor: a, animated: false)
        _ = engine.focusWindow(at: over62)
        check(engine.focusedWindowID == 62,
              "pointer poll: a window arriving under a still pointer is followed")
    }

    /// The blocked follow-mouse path: a pointer moving by a pixel per event inside a popup over
    /// an unfocused window. Counts the window-server queries and the time per event.
    public static func popupBlockedBench(iterations: Int) -> (queries: Int, microsPerEvent: Double) {
        let a = MonitorInfo(id: 782, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                            frame: Box(x: 0, y: 0, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        engine.activeSpaceID = 1
        engine.spaceOfDisplay = [a.id: 1]
        engine.stateWriter = StateWriter { _ in true }
        for id in [WindowId(61), WindowId(62)] {
            let record = WindowRecord(windowID: id, pid: pid_t(994_000 + Int(id)),
                                      ownerName: "poll", title: "", classification: .tiled, frame: Box())
            record.spaceID = 1
            record.offScreen = true
            engine.catalog.register(record)
        }
        let seen: Set<WindowId> = [61, 62]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: seen, frameUpdates: [:],
                 discovered: [], observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: seen)
        }
        engine.fullReconcile()
        engine.store.activeWorkspace(for: a.id)!.state.columns = [[61], [62]]
        engine.relayout(monitor: a, animated: false)
        engine.focusedWindowID = 61
        let menu = [ScreenSurface(id: 70, pid: 994_700, layer: 101, frame: a.frame)]
        var queries = 0
        SelfTest.scriptedPlatform(of: engine).surfaces = { queries += 1; return menu }
        let started = CFAbsoluteTimeGetCurrent()
        for step in 0..<iterations {
            _ = engine.focusWindow(at: Point(x: 700 + Double(step % 280), y: 300 + Double((step / 280) % 280)))
        }
        let micros = (CFAbsoluteTimeGetCurrent() - started) / Double(iterations) * 1_000_000
        return (queries, micros)
    }

    mutating func followMouseAsksTheWindowServerForAPopupOncePerTick() {
        let a = MonitorInfo(id: 781, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                            frame: Box(x: 0, y: 0, width: 1000, height: 800))
        var now: CFAbsoluteTime = 1_000
        let engine = Self.isolatedEngine(config: Config(), monitors: [a], clock: { now })
        engine.activeSpaceID = 1
        engine.spaceOfDisplay = [a.id: 1]
        engine.stateWriter = StateWriter { _ in true }
        func tile(_ id: WindowId, _ box: Box) {
            let record = WindowRecord(windowID: id, pid: pid_t(994_000 + Int(id)),
                                      ownerName: "poll", title: "", classification: .tiled, frame: box)
            record.spaceID = 1
            record.offScreen = true
            engine.catalog.register(record)
        }
        tile(61, Box(x: 0, y: 38, width: 500, height: 762))
        tile(62, Box(x: 500, y: 38, width: 500, height: 762))
        let seen: Set<WindowId> = [61, 62]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: seen, frameUpdates: [:],
                 discovered: [], observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: seen)
        }
        engine.fullReconcile()
        engine.store.activeWorkspace(for: a.id)!.state.columns = [[61], [62]]
        engine.relayout(monitor: a, animated: false)
        engine.focusedWindowID = 61
        let menu = [ScreenSurface(id: 70, pid: 994_700, layer: 101, frame: Box(x: 600, y: 200, width: 300, height: 300))]
        var queries = 0
        Self.scriptedPlatform(of: engine).surfaces = { queries += 1; return menu }
        for step in 0..<100 {
            _ = engine.focusWindow(at: Point(x: 700 + Double(step), y: 300))
        }
        check(engine.focusedWindowID == 61 && queries == 1,
              "pointer poll: a pointer moving inside a popup asks the window server about it per tick, not per event (queries \(queries))")
        now += 0.05
        _ = engine.focusWindow(at: Point(x: 650, y: 300))
        check(queries == 1, "pointer poll: inside the tick the popup is not asked about again (queries \(queries))")
        now += 0.2
        _ = engine.focusWindow(at: Point(x: 660, y: 300))
        check(queries == 2, "pointer poll: after the tick the popup is asked about again (queries \(queries))")
        Self.scriptedPlatform(of: engine).surfaces = { queries += 1; return [] }
        now += 0.2
        check(engine.focusWindow(at: Point(x: 660, y: 300)) == 62 && engine.focusedWindowID == 62,
              "pointer poll: a popup gone is noticed within the tick and the window under the pointer takes the focus")

        engine.focusedWindowID = nil
        let front = ScreenSurface(id: 61, pid: 994_061, layer: 0, frame: Box(x: 0, y: 38, width: 820, height: 762))
        Self.scriptedPlatform(of: engine).surfaces = { [front] }
        check(engine.focusWindow(at: Point(x: 700, y: 300)) == nil,
              "the front window covers the right tile beyond its assigned layout box")
        check(engine.focusWindow(at: Point(x: 200, y: 300)) == 61,
              "a front window cannot block its own focus when the pointer crosses tiles within one tick")
    }

    mutating func followMousePopupGateDecisions() {
        let managed = Box(x: 0, y: 38, width: 850, height: 1000)
        let below = Box(x: 858, y: 38, width: 850, height: 1000)
        let menu = Box(x: 700, y: 300, width: 400, height: 300)
        func surface(_ id: WindowId, _ pid: Int, _ layer: Int, _ frame: Box) -> ScreenSurface {
            ScreenSurface(id: id, pid: pid, layer: layer, frame: frame)
        }
        let ownPID = 501
        let menuPID = 502
        let clear = [
            surface(10, menuPID, 0, managed),
            surface(20, menuPID, 0, below),
        ]
        check(
            !Engine.followMouseBlocked(
                point: Point(x: 100, y: 100), target: 10, surfaces: clear, ownPID: ownPID
            ),
            "popup gate: nothing above the target keeps follow-mouse live"
        )
        let withMenu = [surface(30, menuPID, 101, menu)] + clear
        check(
            Engine.followMouseBlocked(
                point: Point(x: 700, y: 400), target: 10, surfaces: withMenu, ownPID: ownPID
            ),
            "popup gate: a context menu above the target blocks follow-mouse"
        )
        check(
            Engine.followMouseBlocked(
                point: Point(x: 900, y: 400), target: 20, surfaces: withMenu, ownPID: ownPID
            ),
            "popup gate: the menu blocks the neighbouring window it spans too"
        )
        check(
            !Engine.followMouseBlocked(
                point: Point(x: 100, y: 100), target: 10, surfaces: withMenu, ownPID: ownPID
            ),
            "popup gate: a popup elsewhere on screen does not block"
        )
        let withLauncher = [surface(40, 503, 3, Box(x: 700, y: 500, width: 300, height: 200))] + clear
        check(
            Engine.followMouseBlocked(
                point: Point(x: 800, y: 600), target: 10, surfaces: withLauncher, ownPID: ownPID
            ),
            "popup gate: the launcher's floating panel blocks follow-mouse"
        )
        let withOwnChrome = [surface(50, ownPID, 25, Box(x: 0, y: 38, width: 850, height: 1000))] + clear
        check(
            !Engine.followMouseBlocked(
                point: Point(x: 100, y: 100), target: 10, surfaces: withOwnChrome, ownPID: ownPID
            ),
            "popup gate: daemon-owned chrome (border/overview) never blocks"
        )
        let withDesktop = [surface(60, 504, -2147483603, Box(x: 0, y: 0, width: 2560, height: 1440))] + clear
        check(
            !Engine.followMouseBlocked(
                point: Point(x: 100, y: 100), target: 10, surfaces: withDesktop, ownPID: ownPID
            ),
            "popup gate: desktop layers never block"
        )
        check(
            !Engine.followMouseBlocked(
                point: Point(x: 4000, y: 4000), target: 77, surfaces: clear, ownPID: ownPID
            ),
            "popup gate: nothing covering the point at all stays unblocked"
        )
    }

    /// The overview's cards read the floating placements once, and a drop plans against the one
    /// workspace it targets: neither walks every workspace of the monitor once per workspace.
    mutating func overviewCardsAndDropWalkOnce() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        for index in 1..<10 { _ = engine.store.ensureWorkspace(id: index + 1, for: monitor.id) }
        let tiled = Self.isolatedRecord(997_301, on: monitor, space: 0)
        let float = Self.isolatedRecord(997_302, on: monitor, space: 0, classification: .floatingTracked)
        for record in [tiled, float] { engine.catalog.register(record) }
        engine.catalog.claimFloating(float.windowID, owner: "test")
        let first = engine.store.workspaces(for: monitor.id)[0]
        first.state = WorkspaceState(columns: [[tiled.windowID]], focused: tiled.windowID)
        first.floating = [float.windowID: float.frame]
        #if DEBUG
        engine.placementWalks = 0
        let cards = engine.overviewWorkspaces(monitorID: monitor.id)?.workspaces ?? []
        check(cards.count == 10 && cards[0].floatingBoxes[float.windowID] != nil,
              "ten workspaces give ten cards, the first with the float")
        check(engine.placementWalks <= 1,
              "the cards read the floating placements once, not once per workspace (walks \(engine.placementWalks))")
        engine.placementWalks = 0
        let planned = engine.planOverviewDrop(
            id: tiled.windowID, into: WorkspaceAddress(monitor: monitor.id, workspaceID: 1),
            contentPoint: Point(x: 500, y: 400))
        check(engine.placementWalks == 0 && planned != nil,
              "a drop into one workspace walks no placement and plans (walks \(engine.placementWalks), planned \(planned != nil))")
        #endif
    }

    mutating func overviewCardsAndEmptyWorkspaceLifecycle() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let policy = LayoutPolicy(visibleColumns: 2)

        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        Model.insert(
            &engine.store.workspaces(for: monitor.id)[0].state,
            WindowId(1), nil, policy: policy
        )
        guard let cards = engine.overviewWorkspaces(monitorID: monitor.id)?.workspaces else {
            check(false, "card fixture produces cards")
            return
        }
        check(
            cards.count == 1 && cards[0].workspaceID == 1,
            "a single real workspace offers exactly one card (no door beyond it)"
        )
        check(
            cards.allSatisfy { $0.contentWidth >= engine.tilingArea(for: monitor).width },
            "cards floor their content width at the tiling area (plugin parity)"
        )

        _ = engine.store.selectWorkspace(id: 5, for: monitor.id)
        _ = engine.store.selectWorkspace(id: 2, for: monitor.id)
        engine.store.setActiveWorkspace(index: 0, for: monitor.id)
        guard let gapped = engine.overviewWorkspaces(monitorID: monitor.id)?.workspaces else {
            check(false, "gapped card fixture produces cards")
            return
        }
        check(
            gapped.map(\.workspaceID) == [1, 2, 5],
            "no cards are offered beyond the ends of the real stack"
        )

        let populated = engine.store.workspaces(for: monitor.id)
        for (offset, workspace) in populated.enumerated() {
            Model.insert(&workspace.state, WindowId(20 + offset), nil, policy: policy)
        }

        engine.switchToWorkspace(target: .id(7), monitorID: monitor.id, forceInstant: true)
        check(
            engine.store.workspaceIDs(for: monitor.id) == [1, 2, 5, 7]
                && engine.store.workspaces(for: monitor.id).last?.id == 7
                && engine.store.activeWorkspaceIndex(for: monitor.id) == 3,
            "switching to a number creates and activates the workspace"
        )
        engine.switchToWorkspace(target: .id(1), monitorID: monitor.id, forceInstant: true)
        check(
            engine.store.workspaceIDs(for: monitor.id) == [1, 2, 5],
            "leaving the empty workspace destroys it again (landing prune)"
        )

        let gateEngine = Self.isolatedEngine(config: config, monitors: [monitor])
        let gateSource = gateEngine.store.workspaces(for: monitor.id)[0]
        Model.insert(&gateSource.state, WindowId(40), nil, policy: policy)
        gateEngine.switchToWorkspace(target: .next, monitorID: monitor.id, forceInstant: true)
        check(
            gateEngine.store.workspaceIDs(for: monitor.id) == [1, 2]
                && gateEngine.store.activeWorkspaceIndex(for: monitor.id) == 1,
            "next from a populated end still creates the one empty workspace"
        )
        gateEngine.switchToWorkspace(target: .next, monitorID: monitor.id, forceInstant: true)
        check(
            gateEngine.store.workspaceIDs(for: monitor.id) == [1, 2]
                && gateEngine.store.activeWorkspaceIndex(for: monitor.id) == 1,
            "next from the empty workspace at the end no-ops (no number inflation)"
        )
        gateEngine.switchToWorkspace(target: .previous, monitorID: monitor.id, forceInstant: true)
        check(
            gateEngine.store.workspaceIDs(for: monitor.id) == [1],
            "leaving the empty workspace toward the stack destroys it"
        )
        gateEngine.switchToWorkspace(target: .next, monitorID: monitor.id, forceInstant: true)
        check(
            gateEngine.store.workspaceIDs(for: monitor.id) == [1, 2],
            "the empty workspace can be re-entered at the same number"
        )
        gateEngine.switchToWorkspace(target: .id(5), monitorID: monitor.id, forceInstant: true)
        check(
            gateEngine.store.workspaceIDs(for: monitor.id) == [1, 5],
            "explicit numeric targets still create (workspace N semantics)"
        )

        let gapEngine = Self.isolatedEngine(config: config, monitors: [monitor])
        for id in [1, 2, 4] {
            _ = gapEngine.store.selectWorkspace(id: id, for: monitor.id)
            let workspace = gapEngine.store.workspace(id: id, for: monitor.id)!
            Model.insert(&workspace.state, WindowId(50 + id), nil, policy: policy)
        }
        gapEngine.switchToWorkspace(target: .id(4), monitorID: monitor.id, forceInstant: true)
        gapEngine.switchToWorkspace(target: .previous, monitorID: monitor.id, forceInstant: true)
        check(
            gapEngine.store.activeWorkspace(for: monitor.id)?.id == 2
                && gapEngine.store.workspaceIDs(for: monitor.id) == [1, 2, 4],
            "relative previous skips the missing id instead of creating an empty gap workspace"
        )
        gapEngine.switchToWorkspace(target: .next, monitorID: monitor.id, forceInstant: true)
        check(
            gapEngine.store.activeWorkspace(for: monitor.id)?.id == 4
                && gapEngine.store.workspaceIDs(for: monitor.id) == [1, 2, 4],
            "relative next across the same gap lands on the existing workspace"
        )
        gapEngine.switchToWorkspace(target: .next, monitorID: monitor.id, forceInstant: true)
        check(
            gapEngine.store.workspaceIDs(for: monitor.id) == [1, 2, 4, 5]
                && gapEngine.store.activeWorkspace(for: monitor.id)?.id == 5,
            "relative next past the END still opens the fresh workspace"
        )
    }

}

extension SelfTest {
    mutating func aMinimizedWindowIsAskedOnce() {
        // A window minimized on an inactive workspace is off-screen for as long as it is minimized:
        // to ask its application at every reconcile is an AX read that repeats for ever.
        let monitor = MonitorInfo(
            id: 912, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 21
        engine.spaceOfDisplay = [monitor.id: 21]
        engine.stateWriter = StateWriter { _ in true }
        let minimized = WindowRecord(
            windowID: WindowId(61), pid: 994_001, ownerName: "min", title: "", classification: .tiled,
            frame: Box(x: 0, y: 0, width: 1000, height: 800), createdAt: CFAbsoluteTimeGetCurrent() - 10
        )
        minimized.spaceID = 21
        minimized.offScreen = true
        engine.catalog.register(minimized)
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        engine.store.workspaces(for: monitor.id)[1].state =
            WorkspaceState(columns: [[minimized.windowID]], focused: minimized.windowID)
        let platform = SelfTest.scriptedPlatform(of: engine)
        let asks = SelfTestCounter()
        platform.minimized = { _ in asks.next(); return true }
        let seen: Set<WindowId> = [minimized.windowID]
        platform.readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: seen, frameUpdates: [:], discovered: [],
                        observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [minimized.windowID], listed: seen)
        }
        engine.fullReconcile()
        Self.pumpRunLoop(until: { engine.minimizedConfirmed.contains(minimized.windowID) })
        check(asks.value == 1, "fixture: the off-screen window of the inactive workspace is asked once (asks \(asks.value))")
        engine.fullReconcile()
        platform.lane.sync {}
        check(asks.value == 1, "a window known minimized is not asked again at the next reconcile (asks \(asks.value))")
        engine.tell(.deminiaturized(minimized.windowID))
        Self.pumpRunLoop(until: { engine.minimizedConfirmed.contains(minimized.windowID) })
        check(asks.value == 2, "an un-minimized window is asked again (asks \(asks.value))")
    }
}

extension SelfTest {
    private mutating func pendingMinimizedAnswer(_ answer: Bool) -> (Engine, WindowRecord, SelfTestCounter) {
        let monitor = MonitorInfo(
            id: 913, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 22
        engine.spaceOfDisplay = [monitor.id: 22]
        engine.stateWriter = StateWriter { _ in true }
        let window = Self.isolatedRecord(62, on: monitor, space: 22, pid: 994_002,
                                         createdAt: CFAbsoluteTimeGetCurrent() - 10)
        engine.catalog.register(window)
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        engine.store.workspaces(for: monitor.id)[1].state =
            WorkspaceState(columns: [[window.windowID]], focused: window.windowID)
        let platform = SelfTest.scriptedPlatform(of: engine)
        let asks = SelfTestCounter()
        platform.minimized = { _ in asks.next() == 1 && answer }
        platform.readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: [window.windowID], frameUpdates: [:], discovered: [],
                        observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [window.windowID], listed: [window.windowID])
        }
        engine.fullReconcile()
        // The lane has queued the answer, but the main queue cannot deliver it until we yield.
        platform.lane.sync {}
        check(asks.value == 1, "fixture: expected one pending minimize answer, got \(asks.value)")
        return (engine, window, asks)
    }

    mutating func aStaleMinimizedAnswerConfirmsNothing() {
        func deliverAfter(_ notice: PlatformEvent, to engine: Engine) {
            // Keep the notice's follow-up scan from changing the record before we check the answer.
            let scanned = DispatchSemaphore(value: 0)
            WindowScan.scanQueue.async { scanned.wait() }
            engine.tell(notice)
            Self.drainMainQueue()
            scanned.signal()
        }

        let (minEngine, minimized, _) = pendingMinimizedAnswer(false)
        deliverAfter(.minimized(minimized.windowID), to: minEngine)
        check(minimized.offScreen, "a stale negative answer cleared the newly minimized window's off-screen flag")
        check(minEngine.lastApplied[minimized.windowID] == nil, "a stale negative answer parked the newly minimized window")

        for answer in [false, true] {
            let (engine, window, _) = pendingMinimizedAnswer(answer)
            let replacement = Self.isolatedRecord(window.windowID, on: engine.store.monitors[0], space: 22, pid: window.pid)
            engine.catalog.forget(window.windowID)
            engine.catalog.register(replacement)
            Self.drainMainQueue()
            check(replacement.offScreen, "a stale \(answer) answer cleared the replacement's off-screen flag")
            check(engine.lastApplied[replacement.windowID] == nil, "a stale \(answer) answer parked the replacement")
            check(!engine.minimizedConfirmed.contains(replacement.windowID),
                  "a stale \(answer) answer confirmed the replacement as minimized")
        }

        let (engine, window, asks) = pendingMinimizedAnswer(true)
        deliverAfter(.deminiaturized(window.windowID), to: engine)
        check(!engine.minimizedConfirmed.contains(window.windowID),
              "an answer that lands after the window was un-minimized does not confirm it as minimized")
        engine.fullReconcile()
        Self.pumpRunLoop(until: { asks.value >= 2 })
        check(asks.value >= 2, "the un-minimized window is asked at the next reconcile (asks \(asks.value))")
    }
}

extension SelfTest {
    mutating func aDragPreviewLaysItsWorkspaceOutOnce() {
        // The preview lays its workspace out for the fill it publishes and once more for the
        // plan it judges; the drop indicator it updates laid the same workspace out a third time.
        #if DEBUG
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        for id: WindowId in [1, 2] {
            Model.insert(&workspace.state, id, nil, policy: LayoutPolicy())
            engine.catalog.register(
                WindowRecord(windowID: id, pid: 111, ownerName: "kitty", title: "", classification: .tiled, frame: Box())
            )
        }
        engine.relayout(monitor: monitor, animated: false)
        SelfTest.scriptedPlatform(of: engine).pointer = { Point(x: 500, y: 400) }
        engine.layoutWalks = 0
        engine.dragPreview(id: 1, at: Self.workspaceAddress(engine, monitor.id, 0))
        check(engine.layoutWalks == 2,
              "the drag preview lays its workspace out once and its plan once (layouts \(engine.layoutWalks))")
        #endif
    }
}

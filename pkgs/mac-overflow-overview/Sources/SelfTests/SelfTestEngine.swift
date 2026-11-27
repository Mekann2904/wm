@testable import OverflowKit
import AppKit
import Foundation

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
            switchEngine.floatingAssignments[77]?.index == 0,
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
        record.presumedMinimized = false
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
            engine.floatingDropContentBox(for: record, monitor: monitor, contentPoint: drop)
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
        FocusController.cancelPendingFocus()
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
        let element = AXUIElementCreateSystemWide()
        for id in [WindowId(1), WindowId(2)] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    element: element,
                    appElement: element,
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
        let element = AXUIElementCreateSystemWide()
        for id in [WindowId(1), WindowId(2), WindowId(3)] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    element: element,
                    appElement: element,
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
            let element = AXUIElementCreateSystemWide()
            let workspace = engine.store.workspaces(for: monitor.id)[0]
            for index in 0..<3 {
                let id = WindowId(index + 1)
                engine.catalog.register(
                    WindowRecord(
                        windowID: id,
                        pid: 111,
                        element: element,
                        appElement: element,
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
        check(onPage.setZen(on: true), "the zen chord pins the focused window")
        check(onPageWorkspace.zen == 3, "zen holds the window on the displayed page")
        let context = onPage.dropPlanContext(monitor: monitor, workspaceIndex: 0)
        check(
            Set(context.targets.keys) == [3],
            "zen offers the centered pane as the only planning target"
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

        let (offPage, offPageWorkspace) = fixture()
        offPage.pan(monitorID: monitor.id, direction: -1)
        let before = offPage.dropPlanContext(monitor: monitor, workspaceIndex: 0)
        check(
            before.targets[3] == nil,
            "fixture: the focused window's column is off the displayed page"
        )
        check(offPage.setZen(on: true), "the zen chord pins the focused off-page window")
        check(offPageWorkspace.zen == 3, "zen holds the window whose slot was parked")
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
        workspace.maximized = 1

        let context = engine.dropPlanContext(monitor: monitor, workspaceIndex: 0)
        check(
            context.targets[1] != nil,
            "the maximized window is a planning target with its column off the page"
        )
        let onMaximized = context.contentPoint(Point(x: 900, y: 400))
        let planned = Model.planInsertion(
            workspace.state, context.targets, onMaximized, dropArea: context.dropArea
        )
        check(
            planned?.referenceColumn == 0 && planned?.column == 1,
            "a drop on the maximized window plans against its column"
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
            let element = AXUIElementCreateSystemWide()
            let ids = (0..<6).map { 7_000 + WindowId($0) }
            for id in ids {
                let record = WindowRecord(
                    windowID: id, pid: 994_001, element: element, appElement: element,
                    ownerName: "density fixture", title: "", classification: .tiled,
                    frame: Box(x: 100, y: 100, width: 400, height: 400)
                )
                record.spaceID = 7
                record.presumedMinimized = false
                engine.catalog.register(record)
            }
            let workspace = engine.store.activeWorkspace(for: monitor.id)!
            workspace.state = WorkspaceState(columns: ids.map { [$0] })
            engine.focusedWindowID = nil
            if density != configDefault {
                engine.setColumns(.count(density), monitorID: monitor.id)
            }
            let dragged = ids[0]
            engine.readPointerLocation = { Point(x: 900, y: 400) }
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
        FocusController.cancelPendingFocus()
    }

    mutating func mouseChordDecisions() {
        let alt = CGEventFlags.maskAlternate
        let altShift: CGEventFlags = [.maskAlternate, .maskShift]
        let altCmd: CGEventFlags = [.maskAlternate, .maskCommand]
        let cmd = CGEventFlags.maskCommand
        let bare = CGEventFlags()

        check(InputController.wheelDecision(flags: alt, dx: -3, dy: 0).step == 1, "wheel: negative axis2 pans right")
        check(InputController.wheelDecision(flags: alt, dx: 0, dy: 4).step == -1, "wheel: positive axis1 pans left")
        check(InputController.wheelDecision(flags: alt, dx: 2, dy: 9).step == -1, "wheel: axis 2 wins when both are set")
        check(InputController.wheelDecision(flags: alt, dx: 0, dy: 0) == (true, 0), "wheel: zero delta is consumed without a step")
        check(!InputController.wheelDecision(flags: altShift, dx: -3, dy: 0).consume, "wheel: Shift+Option is not the pan chord")
        check(!InputController.wheelDecision(flags: altCmd, dx: -3, dy: 0).consume, "wheel: Option+Command is not the pan chord")
        check(!InputController.wheelDecision(flags: cmd, dx: -3, dy: 0).consume, "wheel: Command+wheel passes through")
        check(!InputController.wheelDecision(flags: bare, dx: -3, dy: 0).consume, "wheel: bare wheel passes through")

        check(
            InputController.clickDecision(flags: alt, right: true).action == .workspace(next: true),
            "click: Option+right goes to the next workspace"
        )
        check(
            InputController.clickDecision(flags: alt, right: false).action == .workspace(next: false),
            "click: Option+left goes to the previous workspace"
        )
        check(
            InputController.clickDecision(flags: altShift, right: false).action == .moveNode(next: false, follow: true),
            "click: Option+Shift+left moves the window back with follow"
        )
        check(InputController.clickDecision(flags: altCmd, right: true).action == nil, "click: Option+Command passes through")
        check(InputController.clickDecision(flags: cmd, right: true).action == nil, "click: Command+click passes through")
        check(InputController.clickDecision(flags: bare, right: true).consume == false, "click: bare click passes through")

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
    }

    mutating func keyboardChordDecisions() {
        let cmd = CGEventFlags.maskCommand
        let alt = CGEventFlags.maskAlternate
        check(
            InputController.keyRequest(flags: cmd, keyCode: 4) == Ipc.Request(command: "focus", args: ["left"]),
            "key: Command+H focuses left"
        )
        check(
            InputController.keyRequest(flags: cmd, keyCode: 12) == Ipc.Request(command: "close", args: []),
            "key: Command+Q closes the focused window instead of quitting the app"
        )
        check(
            InputController.keyRequest(flags: [.maskCommand, .maskShift], keyCode: 12) == nil,
            "key: Command+Shift+Q (logout) passes through"
        )
        check(
            InputController.keyRequest(flags: [], keyCode: 12) == nil,
            "key: plain Q passes through"
        )
        check(
            InputController.keyRequest(flags: [.maskCommand, .maskShift], keyCode: 37) == Ipc.Request(command: "move", args: ["right"]),
            "key: Command+Shift+L moves right"
        )
        check(
            InputController.keyRequest(flags: alt, keyCode: 124) == Ipc.Request(command: "workspace", args: ["next"]),
            "key: Option+right moves to next workspace"
        )
        check(
            InputController.keyRequest(flags: [.maskCommand, .maskAlternate], keyCode: 19) == Ipc.Request(command: "columns", args: ["2"]),
            "key: Command+Option+2 changes column count"
        )
        check(
            InputController.launchArguments(
                "@ --to unix:/tmp/mykitty-* launch --type=os-window --cwd=current",
                kittySockets: ["/tmp/mykitty-123"]
            ) == [
                "@", "--to", "unix:/tmp/mykitty-123", "launch", "--type=os-window", "--cwd=current",
            ],
            "Option app launch supports kitty remote-control arguments"
        )
        check(
            InputController.launchArguments(
                "@ --to unix:/tmp/mykitty-* launch --type=os-window --cwd=current",
                kittySockets: []
            ) == ["--single-instance"],
            "Option app launch starts kitty when no remote-control socket exists"
        )
        check(
            InputController.launchWorkingDirectory(homeDirectory: "/Users/test").path == "/Users/test",
            "Option app launch fallback uses HOME instead of launchd cwd=/"
        )
        check(InputController.keyRequest(flags: cmd, keyCode: 9) == nil, "key: Command+V passes through")
        check(
            InputController.keyRequest(flags: [.maskCommand, .maskShift], keyCode: 9) == nil,
            "key: Command+Shift+V passes through (float is unused on macOS)"
        )
    }

    mutating func eisuChordDecisions() {
        func decision(
            keyDown: Bool,
            eisuHeld: Bool,
            flags: CGEventFlags = [],
            keyCode: UInt16
        ) -> (eisuHeld: Bool, consume: Bool, request: Ipc.Request?) {
            InputController.eisuDecision(keyDown: keyDown, eisuHeld: eisuHeld, flags: flags, keyCode: keyCode)
        }
        let press = decision(keyDown: true, eisuHeld: false, keyCode: InputController.eisuKeyCode)
        check(
            press.eisuHeld && press.consume && press.request == nil,
            "eisu: 英数 keyDown starts the hold and is swallowed (a hold never switches the IME)"
        )
        check(
            InputController.eisuResendDecision(duration: 0.1, chordUsed: false),
            "eisu: quick bare tap re-posts the switch"
        )
        check(
            InputController.eisuResendDecision(duration: 1.0, chordUsed: false) == false,
            "eisu: long press never switches the input source"
        )
        check(
            InputController.eisuResendDecision(duration: 0.1, chordUsed: true) == false,
            "eisu: release after a chord key never switches the input source"
        )
        check(
            InputController.eisuResendDecision(duration: nil, chordUsed: false) == false,
            "eisu: an untracked press (tap state lost) re-posts nothing"
        )
        check(
            InputController.eisuResendDecision(duration: 0.3, chordUsed: false),
            "eisu: the window boundary itself counts as a tap"
        )
        check(
            decision(keyDown: true, eisuHeld: true, keyCode: 12)
                .request == Ipc.Request(command: "move", args: ["left"]),
            "eisu: Q moves left"
        )
        check(
            decision(keyDown: true, eisuHeld: true, keyCode: 13)
                .request == Ipc.Request(command: "move", args: ["up"]),
            "eisu: W moves up"
        )
        check(
            decision(keyDown: true, eisuHeld: true, keyCode: 14)
                .request == Ipc.Request(command: "move", args: ["down"]),
            "eisu: E moves down"
        )
        check(
            decision(keyDown: true, eisuHeld: true, keyCode: 15)
                .request == Ipc.Request(command: "move", args: ["right"]),
            "eisu: R moves right"
        )
        check(
            decision(keyDown: true, eisuHeld: true, keyCode: 0)
                .request == Ipc.Request(command: "pan", args: ["-1"]),
            "eisu: A pans left"
        )
        check(
            decision(keyDown: true, eisuHeld: true, keyCode: 3)
                .request == Ipc.Request(command: "pan", args: ["+1"]),
            "eisu: F pans right"
        )
        check(
            decision(keyDown: true, eisuHeld: true, keyCode: 1)
                .request == Ipc.Request(command: "workspace", args: ["prev"]),
            "eisu: S switches to the previous workspace (上)"
        )
        check(
            decision(keyDown: true, eisuHeld: true, keyCode: 2)
                .request == Ipc.Request(command: "workspace", args: ["next"]),
            "eisu: D switches to the next workspace (下)"
        )
        let repeatS = decision(keyDown: true, eisuHeld: true, keyCode: 3)
        check(
            repeatS.consume && repeatS.request == Ipc.Request(command: "pan", args: ["+1"]),
            "eisu: autorepeat keyDown fires another action (holding the key keeps going)"
        )
        check(
            decision(keyDown: true, eisuHeld: true, keyCode: 5).request == nil,
            "eisu: keys outside the chord table pass through to the app"
        )
        check(
            decision(keyDown: true, eisuHeld: true, flags: .maskCommand, keyCode: 0).request == nil,
            "eisu: Command+Eisu+A stays select-all (modifier combos pass through)"
        )
        check(
            decision(keyDown: true, eisuHeld: false, keyCode: 0).request == nil,
            "eisu: A without the hold types normally"
        )
        let release = decision(keyDown: false, eisuHeld: true, keyCode: InputController.eisuKeyCode)
        check(
            !release.eisuHeld && !release.consume && release.request == nil,
            "eisu: 英数 keyUp ends the hold"
        )
        let strayKeyUp = decision(keyDown: false, eisuHeld: true, keyCode: 2)
        check(
            strayKeyUp.eisuHeld && !strayKeyUp.consume && strayKeyUp.request == nil,
            "eisu: keyUp of a chord key passes through without breaking the hold"
        )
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

    }

    mutating func creationReadinessRules() {
        let real = Box(x: 100, y: 100, width: 800, height: 600)
        check(
            WindowCatalog.creationReadiness(subrole: "AXStandardWindow", frame: real),
            "readiness: answered subrole and real frame classify immediately"
        )
        check(
            WindowCatalog.creationReadiness(subrole: "AXDialog", frame: real),
            "readiness: dialog subroles classify immediately (the button probe decides tiling)"
        )
        check(
            !WindowCatalog.creationReadiness(subrole: "", frame: real),
            "readiness: unanswered subrole is warm-up, not a verdict"
        )
        check(
            !WindowCatalog.creationReadiness(subrole: "AXStandardWindow", frame: nil),
            "readiness: unreadable frame defers classification"
        )
        check(
            !WindowCatalog.creationReadiness(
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
        let element = AXUIElementCreateSystemWide()
        for id in [WindowId(1), WindowId(2)] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    element: element,
                    appElement: element,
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
        ) -> AXKernel.CGWindowSnapshot {
            AXKernel.CGWindowSnapshot(
                id: id, pid: pid, layer: layer, ownerName: "t",
                bounds: bounds, onScreen: onScreen
            )
        }
        let intake = WindowCatalog.layoutSurfaceIntake([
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
        let known = WindowCatalog.knownFrameUpdates(
            [snap(20, 500, 0, true, Box(x: 5, y: 0, width: 10, height: 10)),
             snap(21, 500, 0, true, Box(x: 0, y: 0, width: 10, height: 10))],
            known: [20, 21, 22],
            frameSnapshot: [
                20: Box(x: 0, y: 0, width: 10, height: 10),
                21: Box(x: 0, y: 0, width: 10, height: 10),
            ]
        )
        check(
            known.updates.count == 1 && known.updates[20] != nil,
            "scan intake: only a changed frame publishes an update"
        )
        check(
            known.seen == [20, 21],
            "scan intake: every listed known window counts as seen, changed or not"
        )
    }

    mutating func followMouseKeyIncludesPanelRecovery() {
        var base = Engine.EngineFocusSupport.FollowMouseKey(
            monitor: 901, layoutGeneration: 1, frameEvidence: 1,
            workspaceRouting: 0, panelOpen: false, panelSelected: nil,
            panelMaximized: false, panelLaunchPending: false,
            panelRecoveryInFlight: false
        )
        check(
            base != Engine.EngineFocusSupport.FollowMouseKey(
                monitor: 901, layoutGeneration: 1, frameEvidence: 1,
                workspaceRouting: 0, panelOpen: false, panelSelected: nil,
                panelMaximized: false, panelLaunchPending: false,
                panelRecoveryInFlight: true
            ),
            "follow-mouse memo: panel recovery in flight invalidates the key"
        )
        base.panelLaunchPending = true
        check(
            base != Engine.EngineFocusSupport.FollowMouseKey(
                monitor: 901, layoutGeneration: 1, frameEvidence: 1,
                workspaceRouting: 0, panelOpen: false, panelSelected: nil,
                panelMaximized: false, panelLaunchPending: false,
                panelRecoveryInFlight: false
            ),
            "follow-mouse memo: panel launch pending invalidates the key on its own"
        )
    }

    mutating func surfaceDeltaAddsUnknownAndEvictsMissing() {
        let pid: pid_t = 42
        func snap(_ id: WindowId) -> AXKernel.CGWindowSnapshot {
            AXKernel.CGWindowSnapshot(id: id, pid: pid, layer: 0, ownerName: "x", bounds: nil, onScreen: true)
        }
        let remembered: [WindowId: RememberedSurface] = [
            4: RememberedSurface(pid: pid, cause: .awaitingAX, since: 0),
            5: RememberedSurface(pid: pid, cause: .nonWindowRole("AXSheet"), since: 0),
            6: RememberedSurface(pid: pid + 1, cause: .nonWindowRole("AXSheet"), since: 0),
            9: RememberedSurface(pid: pid, cause: .unmanagedProcess, since: 0),
        ]
        let delta = WindowCatalog.surfaceDelta(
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
    }

    mutating func minimizedWindowRules() {
        let element = AXUIElementCreateSystemWide()
        let record = WindowRecord(
            windowID: WindowId(1),
            pid: 111,
            element: element,
            appElement: element,
            ownerName: "kitty",
            title: "",
            classification: .tiled,
            frame: Box(x: 8, y: 64, width: 800, height: 600)
        )
        record.presumedMinimized = true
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
        record.presumedMinimized = false
        engine.applyFrame(WindowId(1), Box(x: 8, y: 64, width: 800, height: 600))
        check(
            engine.lastApplied[WindowId(1)] != nil,
            "minimized: writes resume once a scan sees the window on screen"
        )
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
            let element = AXUIElementCreateSystemWide()
            let record = WindowRecord(
                windowID: id,
                pid: pid,
                element: element,
                appElement: element,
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
            engine.applier.onWriteResults?([], [record.windowID])
        }

        func demoted(_ record: WindowRecord) -> Bool {
            let deadline = Date().addingTimeInterval(1)
            while Date() < deadline, engine.assignments[record.windowID] != nil {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
            return engine.assignments[record.windowID] == nil
        }

        failedPublication(failing, x: 300_110)
        failedPublication(failing, x: 300_120)
        check(
            engine.assignments[failing.windowID] != nil,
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
        engine.applier.onWriteResults?([recovering.windowID], [])
        failedPublication(recovering, x: 300_630)
        failedPublication(recovering, x: 300_640)
        check(
            engine.assignments[recovering.windowID] != nil,
            "write failures: a successful write restarts the consecutive run"
        )
        failedPublication(recovering, x: 300_650)
        check(
            demoted(recovering),
            "write failures: three failures since that success demote the window"
        )

        for closed in [failing, recovering] {
            engine.applier.forget(window: closed.windowID)
            AXKernel.retireLane(for: closed.pid)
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

        let element = AXUIElementCreateSystemWide()
        let demoted = WindowRecord(
            windowID: 999_001,
            pid: 999_000,
            element: element,
            appElement: element,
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
            WindowCatalog.isLayoutSurface(layer: 0),
            "fast-path: layer 0 is the layout surface the engine may place"
        )
        check(
            !WindowCatalog.isLayoutSurface(layer: 3),
            "fast-path: floating layer 3 (Vivaldi PiP measured) is chrome, never a layout surface"
        )
        check(
            !WindowCatalog.isLayoutSurface(layer: 25),
            "fast-path: status-bar layer 25 is chrome"
        )
        check(
            WindowCatalog.fastPathTiled(subrole: "AXStandardWindow", layer: 0),
            "fast-path: standard windows on a layout layer emit after the single subrole read"
        )
        check(
            !WindowCatalog.fastPathTiled(subrole: "AXStandardWindow", layer: 3),
            "fast-path: a floating-level standard window (Vivaldi PiP) never takes the tiled fast path"
        )
        check(
            !WindowCatalog.fastPathTiled(subrole: "AXDialog", layer: 0),
            "fast-path: dialog subroles take the full read set (button probe decides)"
        )
        check(
            !WindowCatalog.fastPathTiled(subrole: "AXSystemDialog", layer: 0),
            "fast-path: system dialogs take the full read set"
        )
        check(
            !WindowCatalog.fastPathTiled(subrole: "AXSheet", layer: 0),
            "fast-path: sheets never tile"
        )
        check(
            !WindowCatalog.fastPathTiled(subrole: "", layer: 0),
            "fast-path: unanswered subrole is warm-up, not fast-path fodder"
        )
    }

    mutating func relayoutSnapSplitRules() {
        let ids: [WindowId] = [1, 2, 3]
        check(
            Engine.relayoutSnapSplit(ids: ids, animated: true, snap: [2]) == [2],
            "snap: adopted window is written immediately while neighbours animate"
        )
        check(
            Engine.relayoutSnapSplit(ids: ids, animated: true, snap: []).isEmpty,
            "snap: ordinary animated relayout animates everything"
        )
        check(
            Engine.relayoutSnapSplit(ids: ids, animated: true, snap: Set(ids)) == Set(ids),
            "snap: every listed window snaps when requested"
        )
        check(
            Engine.relayoutSnapSplit(ids: ids, animated: false, snap: []) == Set(ids),
            "snap: non-animated relayout applies every frame immediately"
        )
        check(
            Engine.relayoutSnapSplit(ids: ids, animated: false, snap: [1]) == Set(ids),
            "snap: instant configuration ignores the snap set (everything snaps)"
        )
    }

    mutating func panCrossWaitsForFreshGesture() {
        let monitor = MonitorInfo(id: 921, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                                  frame: Box(x: 0, y: 0, width: 1000, height: 800))
        var config = Config()
        config.animationDurationMs = 100
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        engine.readPointerLocation = { Point(x: 500, y: 400) }
        let element = AXUIElementCreateSystemWide()
        for (id, x) in [(WindowId(61), 10.0), (WindowId(62), 510.0)] {
            let record = WindowRecord(
                windowID: id, pid: 994_001, element: element, appElement: element,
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

        engine.animator.animate(
            entries: [
                Animator.Entry(
                    id: 61, element: element,
                    from: Box(x: 10, y: 10, width: 400, height: 700),
                    to: Box(x: 510, y: 10, width: 400, height: 700),
                    monitor: monitor.id
                )
            ],
            kind: .glide
        )
        crossed = engine.crossWorkspace(monitorID: monitor.id, direction: 1, wheelGap: 0.5)
        check(!crossed, "a cross waits while the previous slide is still in flight")
        engine.animator.finishAllNow()
        crossed = engine.crossWorkspace(monitorID: monitor.id, direction: 1, wheelGap: 0.5)
        check(crossed, "a fresh-gesture flush crosses once the display is idle")
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) != start,
            "the fresh-gesture cross switched workspaces"
        )

        engine.lastCrossWorkspaceAt[monitor.id] = 0
        crossed = engine.crossWorkspace(monitorID: monitor.id, direction: -1)
        check(crossed, "keyboard edge traversal crosses without a wheel gap")
    }

    mutating func commandOutcomeMatchesWhatItWrote() {
        let monitor = Self.isolatedDisplay(941, x: 0)
        var edgeConfig = Config()
        edgeConfig.visibleColumns = 1
        let edge = Self.engineFixture(monitors: [monitor], config: edgeConfig)
        let element = AXUIElementCreateSystemWide()
        let record = WindowRecord(
            windowID: 71, pid: 995_001, element: element, appElement: element,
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
        firstWindow.presumedMinimized = false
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

    mutating func panSlidePlanRules() {
        let area = Box(x: 0, y: 0, width: 1000, height: 800)
        let monitor = MonitorInfo(id: 1, workArea: area, frame: area)
        let parker = Parker()
        let parked: (Box) -> Bool = { parker.isParked($0, monitors: [monitor]) }
        let slot0 = Box(x: 0, y: 0, width: 500, height: 800)
        let slot1 = Box(x: 500, y: 0, width: 500, height: 800)
        let cornerLeft = Box(x: -499, y: 799, width: 500, height: 800)
        let cornerRight = Box(x: 999, y: 799, width: 500, height: 800)

        for corner in [cornerLeft, cornerRight] {
            for direction in [-1, 1] {
                let right = direction > 0
                let plan = Engine.panSlidePlan(
                    targets: [1: corner, 2: right ? slot0 : slot1, 3: right ? slot1 : slot0],
                    current: [1: right ? slot0 : slot1, 2: right ? slot1 : slot0, 3: corner],
                    area: area, screen: area, dockOnRight: false,
                    panDirection: direction, isParked: parked
                )
                check(plan.steps.count == 3, "safe-corner pan plans all three windows")
                check(plan.steps.allSatisfy { ($0.to.x - $0.from.x) * Double(direction) < 0 },
                      "safe-corner pan: entering and exiting windows follow visible motion (direction=\(direction), corner=\(corner.x))")
                let jump = Engine.panSlidePlan(
                    targets: [1: corner, 3: slot0], current: [1: slot0, 3: corner],
                    area: area, screen: area, dockOnRight: false,
                    panDirection: direction, isParked: parked
                )
                check(jump.steps.count == 2 && jump.steps.allSatisfy {
                    ($0.to.x - $0.from.x) * Double(direction) < 0
                }, "safe-corner pan: full-page jumps preserve direction")
                let dock = Engine.panSlidePlan(
                    targets: [1: corner, 3: right ? slot1 : slot0],
                    current: [1: right ? slot0 : slot1, 3: corner],
                    area: area, screen: area, dockOnRight: true,
                    panDirection: direction, isParked: parked
                )
                check(dock.snaps[right ? 3 : 1] != nil && dock.steps.count == 1,
                      "safe-corner pan: right-side traffic snaps behind dock regardless of parking corner")
            }
        }

        let planRight = Engine.panSlidePlan(
            targets: [1: cornerLeft, 2: slot0, 3: slot1],
            current: [1: slot0, 2: slot1, 3: cornerRight],
            area: area,
            screen: area,
            dockOnRight: false,
            isParked: parked
        )
        check(planRight.steps.count == 3, "pan plan: every moved window plans a step")
        check(
            planRight.steps.map(\.id) == [3, 2, 1],
            "pan plan: entering first, plain slides second, exits last"
        )
        guard let enter = planRight.steps.first(where: { $0.id == 3 }) else {
            check(false, "pan plan: entering step present")
            return
        }
        check(
            planRight.stages[3] == Box(x: 999, y: 0, width: 500, height: 800)
                && enter.from == planRight.stages[3] && enter.to == slot1,
            "pan plan: entering column stages at the right edge and slides in"
        )
        check(
            planRight.steps.first(where: { $0.id == 2 })?.from == slot1
                && planRight.steps.first(where: { $0.id == 2 })?.to == slot0,
            "pan plan: visible column interpolates between slots"
        )
        let exit = planRight.steps.first(where: { $0.id == 1 })
        check(
            exit?.to == Box(x: -499, y: 0, width: 500, height: 800) && exit?.from == slot0,
            "pan plan: exiting column glides to the LEFT edge strip, not the corner"
        )
        check(planRight.snaps.isEmpty, "pan plan: no snaps when every endpoint is visible")

        let planLeft = Engine.panSlidePlan(
            targets: [1: slot0, 2: slot1, 3: cornerRight],
            current: [1: cornerLeft, 2: slot0, 3: slot1],
            area: area,
            screen: area,
            dockOnRight: false,
            isParked: parked
        )
        check(
            planLeft.stages[1] == Box(x: -499, y: 0, width: 500, height: 800),
            "pan plan: left pan stages the entering column at the left edge"
        )
        check(
            planLeft.steps.first(where: { $0.id == 3 })?.to
                == Box(x: 999, y: 0, width: 500, height: 800),
            "pan plan: left pan exits the rightmost column through the right edge"
        )

        let planStay = Engine.panSlidePlan(
            targets: [4: cornerLeft],
            current: [4: cornerRight],
            area: area,
            screen: area,
            dockOnRight: false,
            isParked: parked
        )
        check(
            planStay.snaps[4] == cornerLeft && planStay.steps.isEmpty && planStay.stages.isEmpty,
            "pan plan: park-to-park moves snap directly"
        )

        let strip = Box(x: -499, y: 0, width: 500, height: 800)
        let planResume = Engine.panSlidePlan(
            targets: [1: cornerLeft],
            current: [1: strip],
            area: area,
            screen: area,
            dockOnRight: false,
            isParked: parked
        )
        check(
            planResume.steps.first(where: { $0.id == 1 })?.to == strip,
            "pan plan: a window already at the edge strip holds it until the settle parks"
        )

        let planMixed = Engine.panSlidePlan(
            targets: [5: slot0, 6: slot1],
            current: [5: cornerLeft, 6: cornerRight],
            area: area,
            screen: area,
            dockOnRight: false,
            isParked: parked
        )
        check(
            planMixed.stages[5] == Box(x: -499, y: 0, width: 500, height: 800)
                && planMixed.stages[6] == Box(x: 999, y: 0, width: 500, height: 800),
            "pan plan: mixed-affinity entrances stage on their own corner's side"
        )

        let dockArea = Box(x: 0, y: 0, width: 742, height: 800)
        let screen = Box(x: 0, y: 0, width: 1000, height: 800)
        let planDockClosed = Engine.panSlidePlan(
            targets: [6: Box(x: 242, y: 0, width: 500, height: 800)],
            current: [6: cornerRight],
            area: dockArea,
            screen: screen,
            dockOnRight: false,
            isParked: parked
        )
        check(
            planDockClosed.stages[6] == Box(x: 999, y: 0, width: 500, height: 800),
            "pan plan: dock closed, an entering column stages at the MONITOR edge, not the tiling-area edge"
        )

        let slot = Box(x: 242, y: 0, width: 500, height: 800)
        let planDockEnter = Engine.panSlidePlan(
            targets: [6: slot],
            current: [6: cornerRight],
            area: dockArea,
            screen: screen,
            dockOnRight: true,
            isParked: parked
        )
        check(
            planDockEnter.snaps[6] == slot && planDockEnter.stages.isEmpty
                && planDockEnter.steps.isEmpty,
            "pan plan: dock open, a right-affinity entering column lands at its slot (no sweep across the dock)"
        )
        let planDockExit = Engine.panSlidePlan(
            targets: [6: cornerRight],
            current: [6: slot],
            area: dockArea,
            screen: screen,
            dockOnRight: true,
            isParked: parked
        )
        check(
            planDockExit.snaps[6] == cornerRight && planDockExit.steps.isEmpty
                && planDockExit.stages.isEmpty,
            "pan plan: dock open, a right-affinity exiting column snaps to its corner park (no sweep across the dock)"
        )
        let planDockLeft = Engine.panSlidePlan(
            targets: [5: slot0],
            current: [5: cornerLeft],
            area: dockArea,
            screen: screen,
            dockOnRight: true,
            isParked: parked
        )
        check(
            planDockLeft.stages[5] == Box(x: -499, y: 0, width: 500, height: 800)
                && !planDockLeft.steps.isEmpty,
            "pan plan: dock open, LEFT-affinity traffic keeps its edge sweep"
        )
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
        check(engine.floatingAssignments[WindowId(20)] == nil, "ghost cleanup: floating assignment cleared")
        check(workspace.floating[WindowId(20)] == nil, "ghost cleanup: saved floating frame cleared")

        check(engine.assignments[WindowId(10)] != nil, "ghost cleanup: tiled location derives from columns")
        check(workspace.state.columns == [[WindowId(10)]], "ghost cleanup: columns untouched")

        engine.pinnedPlacements[30] = Engine.PinnedPlacement(
            monitor: monitor.id,
            frame: Box(x: 5, y: 5, width: 50, height: 50)
        )
        check(engine.floatingAssignments[30]?.index == -1, "pinned location derives from typed placement")
        engine.removeWindow(id: 30)
        check(engine.floatingAssignments[30] == nil, "remove clears pinned placement")

        engine.removeWindow(id: WindowId(10))
        check(engine.assignments[WindowId(10)] == nil, "ghost cleanup: tiled assignment cleared")
        check(workspace.state.columns.isEmpty, "ghost cleanup: column removed from model")
    }

    mutating func scanRemovalDisposesPerWindowState() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        var config = Config()
        config.panel.apps = [
            Config.PanelAppConfig(ownerName: "Scan sweep fixture", titleContains: "overflow-panel")
        ]
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        engine.readPointerLocation = { Point(x: monitor.frame.x + 200, y: 200) }
        defer {
            FocusController.cancelPendingFocus()
            AXKernel.retireLane(for: 993_001)
        }
        let element = AXUIElementCreateApplication(993_001)
        func windowRecord(_ id: WindowId, title: String) -> WindowRecord {
            let record = WindowRecord(
                windowID: id,
                pid: 993_001,
                element: element,
                appElement: element,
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
            engine.pendingPanelDecision.contains(held),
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

        engine.catalog.readScan = { known, _ in
            .init(
                knownAtScanStart: known, seen: [], frameUpdates: [:], discovered: [],
                observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: []
            )
        }
        for _ in 0..<4 {
            engine.fullReconcile()
        }
        check(
            engine.assignments[gone] == nil && engine.floatingAssignments[gone] == nil,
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
            !engine.pendingPanelDecision.contains(held),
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
        check(
            engine.adoptPanel(dockedRecord),
            "sweep fixture: the dock slot takes its marked window"
        )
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
        var config = Config()
        config.panel.apps = [
            Config.PanelAppConfig(ownerName: "Recycle fixture", titleContains: "overflow-panel")
        ]
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        engine.readPointerLocation = { Point(x: monitor.frame.x + 200, y: 200) }
        let deadPID: pid_t = 993_201
        let freshPID: pid_t = 993_202
        defer {
            FocusController.cancelPendingFocus()
            AXKernel.retireLane(for: deadPID)
            AXKernel.retireLane(for: freshPID)
        }
        let element = AXUIElementCreateSystemWide()
        func windowRecord(
            _ id: WindowId, pid: pid_t, title: String, frame: Box,
            classification: WindowClass = .tiled
        ) -> WindowRecord {
            let record = WindowRecord(
                windowID: id, pid: pid, element: element, appElement: element,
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
            engine.pendingPanelDecision.contains(held),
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
        engine.catalog.readScan = { known, _ in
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
            !engine.pendingPanelDecision.contains(held),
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
        let element = AXUIElementCreateSystemWide()
        func fixture(_ displayID: MonitorId) -> (Engine, MonitorInfo) {
            let monitor = Self.isolatedDisplay(displayID, x: Double(displayID) * 1_000)
            let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            engine.stateWriter = StateWriter { _ in true }
            engine.readPointerLocation = { Point(x: monitor.frame.x + 200, y: 200) }
            return (engine, monitor)
        }
        func member(
            _ engine: Engine, _ monitor: MonitorInfo, _ id: WindowId, pid: pid_t
        ) -> Box {
            let frame = Box(x: monitor.frame.x + 20, y: 20, width: 100, height: 100)
            let record = WindowRecord(
                windowID: id, pid: pid, element: element, appElement: element,
                ownerName: "Unreadable pid fixture", title: "w",
                classification: .floatingTracked, frame: frame
            )
            record.spaceID = 7
            engine.catalog.register(record)
            engine.store.activeWorkspace(for: monitor.id)!.floating[id] = frame
            return frame
        }
        func sweep(_ engine: Engine, id: WindowId, listedOwner: pid_t) {
            engine.catalog.readScan = { known, _ in
                WindowCatalog.Scan(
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
        engine.readPointerLocation = { Point(x: monitor.frame.x + 200, y: 200) }
        let element = AXUIElementCreateSystemWide()
        let id: WindowId = 997_301
        let frame = Box(x: monitor.frame.x + 60, y: 100, width: 400, height: 300)
        let newcomer = WindowRecord(
            windowID: id, pid: 993_502, element: element, appElement: element,
            ownerName: "Fresh fixture", title: "new", classification: .floatingTracked,
            frame: frame
        )
        newcomer.spaceID = 7
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        engine.catalog.readScan = { known, _ in
            engine.catalog.register(newcomer)
            workspace.floating[id] = frame
            return WindowCatalog.Scan(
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
        engine.readPointerLocation = { Point(x: monitor.frame.x + 200, y: 200) }
        let element = AXUIElementCreateSystemWide()
        let id: WindowId = 997_401
        let deadPID: pid_t = 993_601
        let newcomerPID: pid_t = 993_602
        defer {
            FocusController.cancelPendingFocus()
            AXKernel.retireLane(for: deadPID)
            AXKernel.retireLane(for: newcomerPID)
        }
        let dead = WindowRecord(
            windowID: id, pid: deadPID, element: element, appElement: element,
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
        engine.catalog.readScan = { known, _ in
            let observedAt = CFAbsoluteTimeGetCurrent()
            engine.windowDestroyedNow(id)
            engine.windowCreated(
                id,
                draft: NewWindowDraft(
                    windowID: id, pid: newcomerPID, element: element,
                    appElement: element, ownerName: "Recreated id fixture", title: "new",
                    classification: .tiled,
                    frame: Box(x: monitor.frame.x + 80, y: 160, width: 640, height: 480)
                )
            )
            fixtureBoundTheNewcomer = engine.catalog.records[id]?.pid == newcomerPID
            return WindowCatalog.Scan(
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
        let element = AXUIElementCreateSystemWide()
        for id: WindowId in [1, 2] {
            Model.insert(&workspace.state, id, nil, policy: LayoutPolicy())
            engine.catalog.register(
                WindowRecord(
                    windowID: id, pid: 111, element: element, appElement: element,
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
        let element = AXUIElementCreateSystemWide()
        engine.catalog.register(
            WindowRecord(
                windowID: WindowId(1),
                pid: 111,
                element: element,
                appElement: element,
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

    mutating func animatorAdvancesWithoutGlobalDrainGate() {
        var applied: [Box] = []
        let animator = Animator(
            duration: 0.5,
            easing: BezierCurve.default(),
            apply: { _, frame in applied.append(frame); return true },
            onComplete: { _ in }
        )
        let element = AXUIElementCreateSystemWide()
        animator.animate(
            entries: [
                Animator.Entry(
                    id: 7, element: element,
                    from: Box(x: 0, y: 0, width: 10, height: 10),
                    to: Box(x: 100, y: 0, width: 10, height: 10)
                )
            ]
        )
        animator.tick()
        animator.lastTickAt = 0
        animator.tick()
        check(applied.count == 2, "ticks apply frames regardless of pending cross-app writes")
        check(
            applied.allSatisfy { abs($0.x - 0) > 0.001 || abs($0.x - 100) < 0.001 },
            "applied frames stay on the easing path"
        )
        animator.finishAllNow()
    }

    mutating func animatorSupersedeKeepsCarriedFrames() {
        var applied: [(WindowId, Box)] = []
        let animator = Animator(
            duration: 0.5,
            easing: BezierCurve.default(),
            apply: { entry, frame in
                applied.append((entry.id, frame))
                return true
            },
            onComplete: { _ in }
        )
        let element = AXUIElementCreateSystemWide()
        animator.animate(
            entries: [
                Animator.Entry(
                    id: 7, element: element,
                    from: Box(x: 0, y: 0, width: 10, height: 10),
                    to: Box(x: 100, y: 0, width: 10, height: 10)
                )
            ]
        )
        applied.removeAll()
        animator.animate(
            entries: [
                Animator.Entry(
                    id: 7, element: element,
                    from: Box(x: 40, y: 0, width: 10, height: 10),
                    to: Box(x: 200, y: 0, width: 10, height: 10)
                )
            ]
        )
        check(
            !applied.contains { $0.0 == 7 && abs($0.1.x - 100) < 0.001 },
            "supersede must not snap carried windows to the old target"
        )
        animator.finishAllNow()
    }

    mutating func animatorCrossKindSupersedeSnaps() {
        var applied: [(WindowId, Box)] = []
        let animator = Animator(
            duration: 0.5,
            easing: BezierCurve.default(),
            apply: { entry, frame in
                applied.append((entry.id, frame))
                return true
            },
            onComplete: { _ in }
        )
        let element = AXUIElementCreateSystemWide()

        animator.animate(
            entries: [
                Animator.Entry(
                    id: 7, element: element,
                    from: Box(x: 0, y: 0, width: 10, height: 10),
                    to: Box(x: 100, y: 0, width: 10, height: 10)
                )
            ],
            kind: .glide
        )

        applied.removeAll()
        animator.finishForeignAnimations(kind: .workspaceSlide)
        check(
            applied.contains { $0.0 == 7 && abs($0.1.x - 100) < 0.001 },
            "cross-kind pre-snap lands the old animation's target"
        )
        animator.animate(
            entries: [
                Animator.Entry(
                    id: 7, element: element,
                    from: Box(x: 100, y: 0, width: 10, height: 10),
                    to: Box(x: 100, y: 800, width: 10, height: 10)
                )
            ],
            kind: .workspaceSlide
        )

        applied.removeAll()
        animator.animate(
            entries: [
                Animator.Entry(
                    id: 7, element: element,
                    from: Box(x: 100, y: 400, width: 10, height: 10),
                    to: Box(x: 100, y: 0, width: 10, height: 10)
                )
            ],
            kind: .workspaceSlide
        )
        check(
            !applied.contains { $0.0 == 7 && abs($0.1.y - 800) < 0.001 },
            "same-kind supersede keeps the carried-window contract"
        )

        applied.removeAll()
        animator.animate(
            entries: [
                Animator.Entry(
                    id: 7, element: element,
                    from: Box(x: 0, y: 400, width: 10, height: 10),
                    to: Box(x: 200, y: 400, width: 10, height: 10)
                )
            ],
            kind: .glide
        )
        check(
            applied.contains { $0.0 == 7 && abs($0.1.y - 0) < 0.001 },
            "cross-kind supersede inside animate snaps the old target too"
        )
        animator.finishAllNow()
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

        let hitBoxes: [WindowId: Box] = [
            10: Box(x: 0, y: 38, width: 850, height: 1000),
            20: Box(x: 858, y: 38, width: 850, height: 1000),
        ]
        let hitFloating = [(id: WindowId(99), frame: Box(x: 400, y: 400, width: 300, height: 200))]
        check(Engine.window(at: Point(x: 500, y: 500), floating: hitFloating, boxes: hitBoxes) == 99, "follow mouse: floating window under the pointer wins")
        check(Engine.window(at: Point(x: 100, y: 100), floating: hitFloating, boxes: hitBoxes) == 10, "follow mouse: tiled window matches by containment")
        check(Engine.window(at: Point(x: 4000, y: 4000), floating: hitFloating, boxes: hitBoxes) == nil, "follow mouse: empty space keeps the current focus")

        let prepared = Engine.EngineFocusSupport.followMouseContext(
            columns: [[10, 20]],
            layoutBoxes: hitBoxes,
            tilingArea: Box(x: 0, y: 0, width: 1708, height: 1038),
            floating: hitFloating
        )
        for x in stride(from: -50.0, through: 1750.0, by: 97.0) {
            for y in stride(from: -50.0, through: 1080.0, by: 89.0) {
                let point = Point(x: x, y: y)
                check(
                    Engine.window(at: point, context: prepared)
                        == Engine.window(at: point, floating: hitFloating, boxes: hitBoxes),
                    "follow mouse: prepared-context hit test agrees with the dictionary variant at (\(Int(x)), \(Int(y)))"
                )
            }
        }
        check(
            Engine.EngineFocusSupport.followMouseContext(
                columns: [[10]],
                layoutBoxes: hitBoxes,
                tilingArea: Box(x: 0, y: 0, width: 1708, height: 1038),
                floating: []
            ).boxes.map(\.id) == [10],
            "follow mouse: context filter drops boxes outside the workspace membership"
        )
    }

    mutating func dropJudgingFollowsCursor() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                            frame: Box(x: 0, y: 0, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        engine.readPointerLocation = { Point(x: 990, y: 400) }
        let element = AXUIElementCreateApplication(993_001)
        let record = WindowRecord(windowID: 77, pid: 993_001, element: element, appElement: element,
                                  ownerName: "drop", title: "", classification: .tiled,
                                  frame: Box(x: 100, y: 100, width: 400, height: 300))
        record.spaceID = 1
        engine.catalog.register(record)
        check(engine.dropJudgingPoint(id: 77) == Point(x: 990, y: 400),
            "drop judging follows the cursor, not the dragged body")
    }

    mutating func followMouseMemoRebuildRules() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                            frame: Box(x: 0, y: 0, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        engine.activeSpaceID = 1
        engine.spaceOfDisplay = [a.id: 1]
        engine.stateWriter = StateWriter { _ in true }
        let element = AXUIElementCreateApplication(993_001)
        let record = WindowRecord(windowID: 55, pid: 993_001, element: element, appElement: element,
                                  ownerName: "memo", title: "", classification: .tiled,
                                  frame: Box(x: 20, y: 60, width: 200, height: 160))
        record.spaceID = 1
        record.presumedMinimized = true
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: a.id)!.state.columns = [[55]]
        engine.focusedWindowID = 55
        let seen: Set<WindowId> = [55]
        engine.catalog.readScan = { known, _ in
            WindowCatalog.Scan(knownAtScanStart: known, seen: seen, frameUpdates: [:],
                 discovered: [], observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: seen)
        }
        engine.fullReconcile()
        engine.relayout(monitor: a, animated: false)
        let inside = Point(x: 120, y: 140)

        _ = engine.focusWindow(at: inside, surfaces: { [] })
        let missesAfterFirst = engine.followMemoMisses
        check(engine.followMemoHits == 0 && missesAfterFirst == 1, "follow memo: the first event builds the context")
        _ = engine.focusWindow(at: inside, surfaces: { [] })
        check(engine.followMemoHits == 1 && engine.followMemoMisses == missesAfterFirst, "follow memo: an identical key reuses the cached context")

        engine.frameEvidenceVersion &+= 1
        _ = engine.focusWindow(at: inside, surfaces: { [] })
        check(engine.followMemoMisses == missesAfterFirst + 1, "follow memo: a frame-evidence bump rebuilds")

        engine.store.setActiveWorkspace(index: 0, for: a.id)
        _ = engine.store.ensureWorkspace(id: 2, for: a.id)
        engine.store.setActiveWorkspace(index: 1, for: a.id)
        _ = engine.focusWindow(at: Point(x: 120, y: 700), surfaces: { [] })
        check(engine.followMemoMisses >= missesAfterFirst + 2, "follow memo: a workspace routing change rebuilds")
    }

    mutating func followMousePopupGateDecisions() {
        let managed = Box(x: 0, y: 38, width: 850, height: 1000)
        let below = Box(x: 858, y: 38, width: 850, height: 1000)
        let menu = Box(x: 700, y: 300, width: 400, height: 300)
        func surface(_ id: WindowId, _ pid: Int, _ layer: Int, _ frame: Box) -> AXKernel.ScreenSurface {
            AXKernel.ScreenSurface(id: id, pid: pid, layer: layer, frame: frame)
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

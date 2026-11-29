@testable import OverflowKit
import AppKit
import Foundation

extension SelfTest {
    mutating func zenTargetBoxRules() {
        let area = Box(x: 100, y: 57, width: 986, height: 800)
        let box = Engine.zenTargetBox(area: area, widthFraction: 0.6)
        check(near(box.width, 592), "zen box: 0.6 of the tiling width")
        check(near(box.height, 800), "zen box: full tiling height")
        check(
            near(box.x + box.width / 2, area.x + area.width / 2),
            "zen box: horizontally centered"
        )
        check(near(box.y, area.y), "zen box: vertically pinned to the area")
        check(
            box.x == box.x.rounded() && box.width == box.width.rounded(),
            "zen box: whole pixels"
        )

        let tiny = Engine.zenTargetBox(area: Box(x: 0, y: 0, width: 2, height: 2), widthFraction: 0.1)
        check(tiny.width >= 1 && tiny.height >= 1, "zen box: degenerate fractions stay a box")

        let full = Engine.zenTargetBox(area: area, widthFraction: 1.0)
        check(near(full.width, area.width), "zen box: fraction 1 fills the width")
    }

    mutating func zenPublicationOverrideRules() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        config.zen.widthFraction = 0.6
        let policy = LayoutPolicy(visibleColumns: 2)

        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        for index in 0..<4 {
            engine.catalog.register(
                WindowRecord(
                    windowID: WindowId(index + 1),
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: "Test",
                    title: "window \(index + 1)",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        for index in 0..<4 {
            Model.insert(&workspace.state, WindowId(index + 1), nil, policy: policy)
        }

        let ordinary = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(ordinary.count == 4, "zen setup: ordinary publication covers every window")

        workspace.zen = 2
        let zenBoxes = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        let expected = Engine.zenTargetBox(
            area: Box(x: 10, y: 10, width: 980, height: 780),
            widthFraction: 0.6
        )
        check(
            zenBoxes[2] == expected,
            "zen publication: the target takes the centered 0.6 box"
        )
        var parked = true
        for id: WindowId in [1, 3, 4] {
            guard let box = zenBoxes[id] else {
                parked = false
                continue
            }
            if box.x > 1 && box.x + box.width < monitor.frame.width - 1 {
                parked = false
            }
            if box.y + box.height < monitor.frame.height - 2 {
                parked = false
            }
        }
        check(parked, "zen publication: every other window parks at a bottom corner")

        workspace.zen = nil
        let restored = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        func sortedBoxes(_ boxes: [WindowId: Box]) -> [WindowId: Box] {
            Dictionary(uniqueKeysWithValues: boxes.map { entry in (entry.key, entry.value) })
        }
        check(
            sortedBoxes(restored) == sortedBoxes(ordinary),
            "zen exit: ordinary publication returns verbatim"
        )

        config.panel.apps = [Config.PanelAppConfig()]
        engine.config = config
        engine.panel = Engine.PanelState(windows: [0: WindowId(99)], selected: 0, open: true)
        check(
            engine.panelReservesWidth(on: monitor) == true,
            "zen setup: the open dock reserves tiling width"
        )
        workspace.zen = 2
        let overlapped = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(
            overlapped[2] == expected,
            "zen + panel: the centered box is identical with the dock open"
        )
        workspace.zen = nil
        engine.panel = nil

        workspace.zen = 2
        let lingering = StaticLayoutPins(precedence: 0)
        engine.pins.add(lingering)
        lingering.pin = LayoutPin(window: 3, solitary: false, releasedByPan: false)
        let healedBoxes = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(
            lingering.pin == nil,
            "zen + lingering pin: the lower-precedence pin is released as the stale one"
        )
        check(
            healedBoxes[2] == expected,
            "zen + lingering maximize: the centered box applies"
        )

        workspace.zenMaximized = true
        let zenMaxBoxes = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        let zenArea = Box(x: 10, y: 10, width: 980, height: 780)
        check(
            zenMaxBoxes[2] == zenArea,
            "zen maximize: the target grows to the full zen area"
        )
        workspace.zenMaximized = false
        check(
            engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[2] == expected,
            "zen maximize off: the configured centered width returns"
        )
        workspace.zen = nil
        workspace.zenMaximized = true
        check(
            engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[2]
                == ordinary[2],
            "zen exit: the ordinary column layout returns even with a stale zen maximize"
        )
    }

    mutating func zenMaximizeRoutingRules() {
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
        let element = AXUIElementCreateSystemWide()
        for id: WindowId in [1, 2] {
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
        }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        let policy = LayoutPolicy(visibleColumns: 2)
        Model.insert(&workspace.state, WindowId(1), nil, policy: policy)
        Model.insert(&workspace.state, WindowId(2), nil, policy: policy)
        engine.focusedWindowID = 1

        let held = StaticLayoutPins(precedence: 0)
        engine.pins.add(held)
        held.pin = LayoutPin(window: 1, solitary: false, releasedByPan: false)
        _ = engine.setZen(on: true)
        check(
            workspace.zen == 1 && held.pin == nil && held.released == [1],
            "zen entry converts a held lower-precedence pin into the centered view"
        )

        engine.setLayoutPinFill(.toggle, monitor: monitor.id, workspaceIndex: 0)
        check(
            workspace.zenMaximized,
            "a fill toggle in zen toggles the zen maximize"
        )
        engine.setLayoutPinFill(.toggle, monitor: monitor.id, workspaceIndex: 0)
        check(
            !workspace.zenMaximized,
            "a second fill toggle in zen toggles back to the configured width"
        )

        engine.toggleZen()
        check(
            workspace.zen == nil && !workspace.zenMaximized,
            "zen exit clears the zen maximize with the layout"
        )
        check(engine.setLayoutPinFill(.toggle, monitor: monitor.id, workspaceIndex: 0) == false,
              "outside zen a fill toggle reaches no provider")
    }

    mutating func zenOffAnywhereRules() {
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
        let element = AXUIElementCreateSystemWide()
        for id: WindowId in [1, 2, 3] {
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
        }
        _ = engine.store.selectWorkspace(id: 2, for: monitor.id)
        engine.store.setActiveWorkspace(index: 0, for: monitor.id)
        let workspaces = engine.store.workspaces(for: monitor.id)
        let policy = LayoutPolicy(visibleColumns: 2)
        Model.insert(&workspaces[0].state, WindowId(1), nil, policy: policy)
        Model.insert(&workspaces[0].state, WindowId(2), nil, policy: policy)
        Model.insert(&workspaces[1].state, WindowId(3), nil, policy: policy)
        let slot = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 1)[WindowId(3)]

        engine.store.setActiveWorkspace(index: 1, for: monitor.id)
        engine.focusedWindowID = WindowId(3)
        check(engine.setZen(on: true), "zen off setup: the focused window becomes the target")
        engine.setZenMaximize(on: true)
        check(workspaces[1].zenMaximized, "zen off setup: the target grew to the full area")
        engine.switchWorkspace(monitorID: monitor.id, toIndex: 0, forceInstant: true)
        engine.focusedWindowID = WindowId(1)
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == 0,
            "zen off setup: the user is on workspace 1"
        )

        check(engine.setZen(on: false), "zen off from another workspace ends the target")
        check(workspaces[1].zen == nil, "zen off clears the target on the workspace that held it")
        check(!workspaces[1].zenMaximized, "zen off clears that workspace's full-area growth")

        engine.switchWorkspace(monitorID: monitor.id, toIndex: 1, forceInstant: true)
        check(
            engine.lastApplied[WindowId(3)] == slot,
            "switching back applies the column slot, not the centered zen box"
        )
        check(
            engine.lastLayoutBoxes[WindowId(3)] == slot,
            "the stored layout holds the column slot"
        )

        check(!engine.setZen(on: false), "zen off with no target left reports nothing was ended")
    }

    mutating func zenOffCoverOtherDisplayRules() {
        let a = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let b = MonitorInfo(
            id: 2,
            workArea: Box(x: 1000, y: 0, width: 1000, height: 800),
            frame: Box(x: 1000, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        config.animationDurationMs = 300
        let engine = Self.isolatedEngine(config: config, monitors: [a, b])
        let element = AXUIElementCreateSystemWide()
        for id: WindowId in [1, 3, 4, 5, 6] {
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
        }
        let policy = LayoutPolicy(visibleColumns: 2)
        let aw = engine.store.workspaces(for: a.id)
        Model.insert(&aw[0].state, WindowId(1), nil, policy: policy)
        _ = engine.store.selectWorkspace(id: 2, for: b.id)
        engine.store.setActiveWorkspace(index: 0, for: b.id)
        let bw = engine.store.workspaces(for: b.id)
        Model.insert(&bw[0].state, WindowId(3), nil, policy: policy)
        Model.insert(&bw[0].state, WindowId(5), nil, policy: policy)
        Model.insert(&bw[1].state, WindowId(4), nil, policy: policy)

        engine.focusedWindowID = WindowId(3)
        check(engine.setZen(on: true), "cover fixture: B's active workspace carries the target")

        _ = engine.store.selectWorkspace(id: 2, for: a.id)
        let aw2 = engine.store.workspaces(for: a.id)[1]
        Model.insert(&aw2.state, WindowId(6), nil, policy: policy)
        engine.focusedWindowID = WindowId(6)
        check(engine.setZen(on: true), "cover fixture: A's second workspace carries a target")

        engine.switchWorkspace(monitorID: b.id, toIndex: 1, forceInstant: true)
        engine.switchWorkspace(monitorID: b.id, toIndex: 0)
        engine.switchWorkspace(monitorID: a.id, toIndex: 0)
        defer {
            engine.stopTransitions()
            Self.transitions(of: engine).cancel(on: nil, except: [])
        }
        check(
            Self.transitions(of: engine).coverActive(on: b.id),
            "cover fixture: switching back leaves B's slide cover in flight"
        )
        check(
            engine.store.activeWorkspaceIndex(for: a.id) == 0,
            "cover fixture: A's target sits on an inactive workspace"
        )

        let cover = engine.slideCoverRegion(for: b)
        let framesBefore = engine.lastApplied
        engine.focusedWindowID = WindowId(1)
        check(engine.setZen(on: false), "zen off from another display ends both targets")

        check(
            !Self.transitions(of: engine).coverActive(on: b.id),
            "the anywhere clear lands B's cover before it relayouts"
        )
        let slots = engine.resolveTargetBoxes(monitor: b, workspaceIndex: 0)
        check(
            engine.lastApplied[WindowId(3)] == slots[WindowId(3)]
                && engine.lastApplied[WindowId(5)] == slots[WindowId(5)],
            "B's windows are written at the restored column slots"
        )
        let written = [WindowId(3), WindowId(5)].compactMap { engine.lastApplied[$0] }
        check(
            written.count == 2
                && written.allSatisfy { $0.x >= cover.x && $0.x + $0.width <= cover.x + cover.width },
            "no written frame for B lands beyond the cover's edge"
        )
        engine.stopTransitions()
        let aWrites = [WindowId(1), WindowId(6)].filter { engine.lastApplied[$0] != framesBefore[$0] }
        check(
            aWrites.isEmpty,
            "the monitor whose target sat only on an inactive workspace publishes no frame "
                + "(wrote \(aWrites.map(String.init)))"
        )
        check(bw[0].zen == nil && aw2.zen == nil, "both targets are cleared")
    }

    mutating func zenSwapClosesTheDockAfterTheCoverLands() {
        let monitor = Self.isolatedDisplay(911, x: 300_000)
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        config.animationDurationMs = 200
        config.panel.apps = [Config.PanelAppConfig()]
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        engine.activeSpaceID = 5
        engine.spaceOfDisplay = [monitor.id: 5]
        defer {
            engine.stopTransitions()
            Self.transitions(of: engine).cancel(on: nil, except: [])
        }
        let dock = Self.isolatedRecord(52, on: monitor, space: 5)
        dock.offScreen = false
        engine.catalog.register(dock)
        let target = Self.isolatedRecord(51, on: monitor, space: 5)
        target.offScreen = false
        engine.catalog.register(target)
        Model.insert(
            &engine.store.workspaces(for: monitor.id)[0].state,
            target.windowID,
            nil,
            policy: LayoutPolicy(visibleColumns: 2)
        )
        engine.focusedWindowID = target.windowID
        engine.panel = Engine.PanelState(windows: [0: dock.windowID], selected: 0, open: false)
        engine.snapPanelBackToDock()
        check(engine.setPanel(.on), "fixture opens the dock on the monitor")
        guard let openFrame = engine.lastApplied[dock.windowID] else {
            check(false, "fixture writes the open dock frame")
            return
        }
        let park = engine.parkFrame(for: dock, monitor: monitor, corner: .bottomRight)

        var dockWhenTheCoverLanded: Box?
        let armed = Self.transitions(of: engine).cover(
            monitor: monitor,
            viewport: engine.slideCoverRegion(for: monitor),
            entries: [TransitionEntry(id: dock.windowID, from: openFrame, to: openFrame)],
            reveal: { dockWhenTheCoverLanded = engine.lastApplied[dock.windowID] },
            settled: {}
        )
        check(
            armed && Self.transitions(of: engine).coverActive(on: monitor.id),
            "fixture leaves a slide cover in flight on the dock's display"
        )

        check(
            engine.swapZenTarget(target.windowID, startIfAbsent: true),
            "the selection starts zen on the target"
        )
        check(
            dockWhenTheCoverLanded == openFrame,
            "the zen entry lands the cover while the dock is still open"
        )
        check(
            engine.lastApplied[dock.windowID] == park,
            "the zen entry writes the dock's closed frame after the landing"
        )
    }

    mutating func zenOverviewCommitRules() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        _ = engine.store.selectWorkspace(id: 2, for: monitor.id)
        engine.store.setActiveWorkspace(index: 0, for: monitor.id)
        let element = AXUIElementCreateSystemWide()
        for id: WindowId in [1, 2, 3, 4] {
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
        }
        let workspaces = engine.store.workspaces(for: monitor.id)
        let policy = LayoutPolicy(visibleColumns: 2)
        Model.insert(&workspaces[0].state, WindowId(1), nil, policy: policy)
        Model.insert(&workspaces[0].state, WindowId(2), nil, policy: policy)
        Model.insert(&workspaces[1].state, WindowId(3), nil, policy: policy)
        Model.insert(&workspaces[1].state, WindowId(4), nil, policy: policy)

        workspaces[0].zen = 1
        engine.focusedWindowID = 1
        engine.commitOverviewSelection(WindowId(2))
        check(
            workspaces[0].zen == WindowId(2),
            "overview commit swaps the zen target (same workspace)"
        )
        check(
            engine.focusedWindowID == WindowId(2),
            "overview commit focuses the selected zen target"
        )

        workspaces[0].zenMaximized = true
        engine.focusedWindowID = WindowId(1)
        _ = engine.swapZenTarget(WindowId(1))
        check(
            workspaces[0].zen == WindowId(1) && !workspaces[0].zenMaximized,
            "zen swap resets the previous target's full-area growth"
        )

        engine.commitOverviewSelection(WindowId(3))
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == 1,
            "overview commit still switches the clicked window's workspace"
        )
        check(
            workspaces[1].zen == WindowId(3),
            "overview commit starts zen on the destination workspace"
        )

        let held = StaticLayoutPins(precedence: 0)
        engine.pins.add(held)
        held.pin = LayoutPin(window: WindowId(3), solitary: false, releasedByPan: false)
        engine.commitOverviewSelection(WindowId(4))
        check(
            workspaces[1].zen == WindowId(4) && held.pin == nil,
            "overview zen commit converts a held lower-precedence pin (setZen parity)"
        )

        workspaces[1].zen = nil
        workspaces[0].zen = nil
        engine.commitOverviewSelection(WindowId(1))
        check(
            workspaces[0].zen == nil,
            "overview commit from a non-zen browse leaves zen off"
        )
    }

    mutating func zenExternalSelectionRules() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        _ = engine.store.selectWorkspace(id: 2, for: monitor.id)
        engine.store.setActiveWorkspace(index: 0, for: monitor.id)
        let element = AXUIElementCreateSystemWide()
        for id: WindowId in [1, 2, 3] {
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
        }
        let workspaces = engine.store.workspaces(for: monitor.id)
        let policy = LayoutPolicy(visibleColumns: 2)
        Model.insert(&workspaces[0].state, WindowId(1), nil, policy: policy)
        Model.insert(&workspaces[0].state, WindowId(2), nil, policy: policy)
        Model.insert(&workspaces[1].state, WindowId(3), nil, policy: policy)

        engine.focusArbiter.noteUserInteraction(selection: .window(3))
        engine.acknowledgeFocusReport(WindowId(3), acknowledgeWorkspace: true, reveal: false)
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == 1,
            "external selection of a parked window switches the workspace"
        )
        check(
            engine.focusedWindowID == WindowId(3),
            "external selection keeps focus on the selected window"
        )

        workspaces[1].zen = WindowId(3)
        engine.focusArbiter.noteUserInteraction(selection: .window(2))
        engine.acknowledgeFocusReport(WindowId(2), acknowledgeWorkspace: true, reveal: false)
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == 0,
            "selection back onto a non-zen workspace switches without touching zen"
        )
        check(workspaces[1].zen == WindowId(3), "a non-zen destination keeps its (absent) zen untouched")

        workspaces[0].zen = WindowId(1)
        engine.focusArbiter.noteUserInteraction(selection: .window(2))
        engine.acknowledgeFocusReport(WindowId(2), acknowledgeWorkspace: true, reveal: false)
        check(
            workspaces[0].zen == WindowId(2),
            "same-workspace external selection becomes the zen target"
        )
        check(
            engine.focusedWindowID == WindowId(2),
            "the zen swap keeps focus on the selection"
        )

        workspaces[0].state.focused = WindowId(1)
        engine.focusArbiter.noteUserInteraction(selection: .window(2))
        engine.acknowledgeFocusReport(WindowId(2), acknowledgeWorkspace: true, reveal: false)
        check(
            workspaces[0].state.focused == WindowId(2),
            "re-selecting the centered target acknowledges it in the stored workspace"
        )

        workspaces[1].zen = WindowId(3)
        engine.focusArbiter.noteUserInteraction(selection: .window(3))
        engine.acknowledgeFocusReport(WindowId(3), acknowledgeWorkspace: true, reveal: false)
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == 1,
            "selection into a zen workspace switches to it"
        )
        check(
            workspaces[1].zen == WindowId(3),
            "selection into a zen workspace targets the selection"
        )
    }

    mutating func externalSelectionMidSlideSwitchesWorkspace() {
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        config.animationDurationMs = 300
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        engine.readPointerLocation = { Point(x: 120, y: 120) }
        let element = AXUIElementCreateSystemWide()
        for id: WindowId in [1, 2, 3, 4] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 994_101,
                    element: element,
                    appElement: element,
                    ownerName: "Selection fixture",
                    title: "",
                    classification: .tiled,
                    frame: Box(x: 40, y: 40, width: 400, height: 400)
                )
            )
        }
        _ = engine.store.selectWorkspace(id: 2, for: monitor.id)
        engine.store.setActiveWorkspace(index: 0, for: monitor.id)
        let workspaces = engine.store.workspaces(for: monitor.id)
        let policy = LayoutPolicy(visibleColumns: 2)
        for id: WindowId in [1, 2, 4] {
            Model.insert(&workspaces[0].state, id, nil, policy: policy)
        }
        Model.insert(&workspaces[1].state, 3, nil, policy: policy)
        engine.focusedWindowID = 1

        engine.pan(monitorID: monitor.id, direction: 1)
        defer { engine.stopTransitions() }
        check(
            engine.slideInFlight(forWindow: 3),
            "fixture: the production pan left a glide in flight on the display"
        )

        engine.focusArbiter.noteUserInteraction(selection: .window(3))
        engine.acknowledgeFocusReport(
            WindowId(3),
            acknowledgeWorkspace: !engine.slideInFlight(forWindow: 3),
            reveal: false
        )
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == 1,
            "a selection mid-slide switches to the selected window's workspace"
        )
        check(
            workspaces[1].state.focused == WindowId(3),
            "the selected window is the destination workspace's stored focus"
        )
        check(
            !engine.focusArbiter.consumeSelection(for: WindowId(3)),
            "the one-shot permit is spent by the report that interpreted it"
        )

        engine.landCover(on: monitor.id)
        let slot = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 1)[WindowId(3)]
        check(
            slot != nil && engine.lastApplied[WindowId(3)] == slot,
            "the selected window is written at its stored slot, not a corner park"
        )
        FocusController.cancelPendingFocus()
    }

    mutating func zenExternalSelectionRevealRules() {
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
        let element = AXUIElementCreateSystemWide()
        for index in 0..<5 {
            engine.catalog.register(
                WindowRecord(
                    windowID: WindowId(index + 1),
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: "Test",
                    title: "window \(index + 1)",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        for index in 0..<5 {
            Model.insert(&workspace.state, WindowId(index + 1), nil, policy: policy)
        }
        _ = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        engine.catalog.records[WindowId(5)]?.frame = Box(x: 999, y: 799, width: 1, height: 1)
        let before = workspace.state.viewport

        let area = engine.tilingArea(for: monitor)
        let parker = engine.parker
        check(
            !Engine.selectionIsVisible(
                Box(x: 9, y: 789, width: 1, height: 1),
                area: area,
                monitors: [monitor],
                parker: parker
            ),
            "selection visibility: parked slivers are not visible"
        )
        check(
            !Engine.selectionIsVisible(
                Box(x: 2000, y: 100, width: 400, height: 400),
                area: area,
                monitors: [monitor],
                parker: parker
            ),
            "selection visibility: frames outside the tiling area are not visible"
        )
        check(
            Engine.selectionIsVisible(
                Box(x: 100, y: 100, width: 300, height: 300),
                area: area,
                monitors: [monitor],
                parker: parker
            ),
            "selection visibility: on-page frames are visible"
        )
        check(
            !FocusArbiter.recentInteraction(last: nil, now: 100),
            "recent interaction: none recorded is not recent"
        )
        check(
            FocusArbiter.recentInteraction(last: 99, now: 100),
            "recent interaction: within the window is recent"
        )
        check(
            !FocusArbiter.recentInteraction(last: 90, now: 100),
            "recent interaction: beyond the window is not recent"
        )

        engine.acknowledgeFocusReport(WindowId(5), acknowledgeWorkspace: true, reveal: false)
        check(
            workspace.state.viewport == before,
            "same-workspace report without a recent interaction never pans"
        )

        engine.focusArbiter.noteUserInteraction(selection: .window(5))
        engine.acknowledgeFocusReport(WindowId(5), acknowledgeWorkspace: true, reveal: false)
        check(
            workspace.state.viewport != before,
            "same-workspace selection after a real interaction reveals the page"
        )
        let geometry = engine.layoutGeometry(workspace.state, monitor: monitor)
        let selected = geometry.boxes[WindowId(5)] ?? Box()
        check(
            selected.x >= workspace.state.viewport - 0.5
                && selected.x + selected.width <= workspace.state.viewport + area.width + 0.5,
            "the revealed page puts the selected window inside the viewport"
        )
    }

    mutating func zenPersistenceRules() {
        var state = WorkspaceState()
        state.columns = [[1, 2], [3]]

        let snapshot = StatePersistence.WorkspaceSnapshot(id: 1, state: state, zen: 2)
        check(snapshot.zen == 2, "zen snapshot: the flag round-trips the initializer")

        let store = WorkspaceStore(
            monitors: [MonitorInfo(id: 7, workArea: Box(), frame: Box())]
        )
        check(
            store.install(
                workspaces: [(1, state, [:], 2, true)],
                activeID: 1,
                for: 7
            ) && store.workspaces(for: 7)[0].zen == 2
                && store.workspaces(for: 7)[0].zenMaximized,
            "zen snapshot: install carries the flag and zen maximize"
        )

        let invalid = StatePersistence.WorkspaceSnapshot(id: 1, state: state, zen: 99)
        let monitor = StatePersistence.MonitorSnapshot(
            monitorID: 7,
            activeWorkspaceID: 1,
            workspaces: [invalid]
        )
        let full = StatePersistence.Snapshot(monitors: [monitor])
        check(!StatePersistence.isValid(full), "zen snapshot: a zen id outside the columns is invalid")

        var live = StatePersistence.Snapshot(
            monitors: [
                StatePersistence.MonitorSnapshot(
                    monitorID: 7,
                    activeWorkspaceID: 1,
                    workspaces: [StatePersistence.WorkspaceSnapshot(id: 1, state: state, zen: 3)]
                )
            ]
        )
        live = StatePersistence.liveFiltered(live, liveIds: [1, 2])
        check(
            live.monitors[0].workspaces[0].zen == nil,
            "zen snapshot: a dead zen id is filtered out"
        )

        do {
            let data = try JSONEncoder().encode(
                StatePersistence.Snapshot(
                    version: 6,
                    monitors: [
                        StatePersistence.MonitorSnapshot(
                            monitorID: 7,
                            activeWorkspaceID: 1,
                            workspaces: [StatePersistence.WorkspaceSnapshot(id: 1, state: state)]
                        )
                    ]
                )
            )
            let decoded = StatePersistenceMigration.decode(data)
            check(
                decoded?.version == StatePersistence.currentVersion
                    && decoded?.monitors[0].workspaces[0].zen == nil,
                "zen snapshot: v6 files migrate with zen = nil"
            )
        } catch {
            check(false, "zen snapshot: migration encoding threw \(error)")
        }
    }
}

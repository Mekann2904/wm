import AppKit
import Foundation
import WmCore
import WmKernel

/// The engine's side of a solitary pin: one window takes a frame of its
/// provider's choosing and every other window parks. Zen is one provider of it.
extension SelfTest {
    private struct SolitaryFixture {
        let engine: Engine
        let monitor: MonitorInfo
        let workspaces: [Workspace]
        let policy = LayoutPolicy(visibleColumns: 2)

        init(config: Config, monitor: MonitorInfo, workspaceCount: Int = 1, windows: [WindowId], columns: [[WindowId]]) {
            self.monitor = monitor
            let engine = SelfTest.isolatedEngine(config: config, monitors: [monitor])
            for id in windows {
                engine.catalog.register(
                    WindowRecord(
                        windowID: id, pid: 111,
                        ownerName: "Test", title: "window \(id)", classification: .tiled,
                        frame: Box(x: 0, y: 0, width: 100, height: 100)
                    )
                )
            }
            if workspaceCount > 1 { _ = engine.store.selectWorkspace(id: 2, for: monitor.id) }
            engine.store.setActiveWorkspace(index: 0, for: monitor.id)
            workspaces = engine.store.workspaces(for: monitor.id)
            for (index, columnSet) in columns.enumerated() {
                for id in columnSet {
                    Model.insert(&workspaces[index].state, id, nil, policy: policy)
                }
            }
            engine.focusedWindowID = columns.first?.first
            self.engine = engine
        }

        /// A zen-like provider for one workspace: a centered box of the area.
        func solitary(_ workspace: Workspace, window: WindowId, fraction: Double = 0.6) -> StaticLayoutPins {
            let pins = StaticLayoutPins(precedence: 1)
            pins.workspace = workspace
            pins.centeredFraction = fraction
            pins.pin = LayoutPin(window: window, solitary: true, releasedByPan: true)
            engine.pins.add(pins)
            return pins
        }
    }

    mutating func solitaryPinPublicationRules() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let fixture = SolitaryFixture(
            config: config, monitor: monitor, windows: [1, 2, 3, 4, 99], columns: [[1, 2, 3, 4]]
        )
        let engine = fixture.engine
        let workspace = fixture.workspaces[0]
        let writer = SelfTest.scriptedWriter(of: engine)

        let ordinary = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(ordinary.count == 4, "solitary setup: ordinary publication covers every window")

        let zen = fixture.solitary(workspace, window: 2)
        let zenBoxes = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        let expected = Box(x: 206, y: 10, width: 588, height: 780)
        check(zenBoxes[2] == expected, "solitary publication: the target takes the provider's centered box of the tiling area")
        var parked = true
        for id: WindowId in [1, 3, 4] {
            guard let box = zenBoxes[id] else {
                parked = false
                continue
            }
            if box.x > 1 && box.x + box.width < monitor.frame.width - 1 { parked = false }
            if box.y + box.height < monitor.frame.height - 2 { parked = false }
        }
        check(parked, "solitary publication: every other window parks at a bottom corner")

        zen.pin = nil
        let restored = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(
            restored.mapValues { $0 } == ordinary,
            "solitary exit: ordinary publication returns verbatim"
        )

        // A region the owner reserves shifts the tiling area the provider centers in.
        let region = Self.claimScriptedRegion(engine, 
            monitor: monitor.id, width: 250, selected: WindowId(99), windows: [WindowId(99)])
        check(region != nil, "solitary setup: the region's owner claims")
        check(
            engine.region.regionReservation?.monitor == monitor.id && engine.region.regionReservation?.reserves == true,
            "solitary setup: the open region reserves tiling width"
        )
        zen.pin = LayoutPin(window: 2, solitary: true, releasedByPan: true)
        let docked = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        let dockArea = engine.tilingArea(for: monitor)
        check(
            docked[2] == Box(x: (dockArea.x + (dockArea.width - (dockArea.width * 0.6).rounded()) / 2).rounded(),
                             y: dockArea.y.rounded(), width: (dockArea.width * 0.6).rounded(), height: dockArea.height.rounded()),
            "solitary + dock: the provider sees the reserved tiling area, and may center in it or ignore it"
        )
        let raisesBeforeDock = writer.raises.count
        engine.raiseReservedRegionAboveSolitaryPin()
        ApplicationLane.of(pid: 111).sync {}
        check(writer.raises.count == raisesBeforeDock + 1 && writer.raises.last?.window == WindowId(99)
              && writer.raises.last?.byRecord == true,
              "solitary + dock: the dock's window is raised above the solitary pin")
        zen.pin = nil
        region?.reservation = nil
        engine.raiseReservedRegionAboveSolitaryPin()
        ApplicationLane.of(pid: 111).sync {}
        check(writer.raises.count == raisesBeforeDock + 1,
              "solitary + dock: nothing is raised once the pin or the reservation is gone")

        zen.pin = LayoutPin(window: 2, solitary: true, releasedByPan: true)
        let lingering = StaticLayoutPins(precedence: 0)
        engine.pins.add(lingering)
        lingering.pin = LayoutPin(window: 3, solitary: false, releasedByPan: false)
        let healedBoxes = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(lingering.pin == nil, "solitary + lingering pin: the lower-precedence pin is released as the stale one")
        check(healedBoxes[2] == expected, "solitary + lingering pin: the centered box applies")

        // A fill action reaches the provider of the solitary pin.
        engine.setLayoutPinFill(.toggle, monitor: monitor.id, workspaceIndex: 0)
        check(zen.fills == [.toggle], "a fill toggle reaches the solitary provider")
        engine.setLayoutPinFill(.on, monitor: monitor.id, workspaceIndex: 0)
        check(zen.fills == [.toggle, .on], "a fill on reaches the solitary provider")
        zen.pin = nil
        check(engine.setLayoutPinFill(.toggle, monitor: monitor.id, workspaceIndex: 0) == false,
              "a fill with no pin reaches no provider")
    }

    /// `releaseSolitaryPins` ends every solitary pin wherever it is, relayouting
    /// only the monitors whose active workspace held one.
    mutating func solitaryPinAnywhereReleaseRules() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let fixture = SolitaryFixture(
            config: config, monitor: monitor, workspaceCount: 2, windows: [1, 2, 3], columns: [[1, 2], [3]]
        )
        let engine = fixture.engine
        let workspaces = fixture.workspaces
        let slot = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 1)[WindowId(3)]

        engine.store.setActiveWorkspace(index: 1, for: monitor.id)
        engine.focusedWindowID = WindowId(3)
        let zen = fixture.solitary(workspaces[1], window: 3)
        check(engine.layoutPin(monitor: monitor.id, workspaceIndex: 1)?.solitary == true, "anywhere setup: the second workspace carries a target")
        engine.switchWorkspace(monitorID: monitor.id, toIndex: 0, forceInstant: true)
        engine.focusedWindowID = WindowId(1)
        check(engine.store.activeWorkspaceIndex(for: monitor.id) == 0, "anywhere setup: the user is on workspace 1")

        check(engine.releaseSolitaryPins(), "the anywhere release ends the target on the other workspace")
        check(zen.pin == nil && zen.released == [3], "the anywhere release reaches the provider")
        check(!engine.releaseSolitaryPins(), "a second anywhere release reports nothing was ended")

        engine.switchWorkspace(monitorID: monitor.id, toIndex: 1, forceInstant: true)
        check(
            engine.lastApplied[WindowId(3)] == slot,
            "switching back applies the column slot, not the centered box"
        )
    }

    mutating func solitaryPinReleaseLandsCovers() {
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
        for id: WindowId in [1, 3, 4, 5, 6] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id, pid: 111,
                    ownerName: "Test", title: "window \(id)", classification: .tiled,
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

        func solitary(_ workspace: Workspace, _ window: WindowId) -> StaticLayoutPins {
            let pins = StaticLayoutPins(precedence: 1)
            pins.workspace = workspace
            pins.pin = LayoutPin(window: window, solitary: true, releasedByPan: true)
            engine.pins.add(pins)
            return pins
        }
        engine.focusedWindowID = WindowId(3)
        let onB = solitary(bw[0], WindowId(3))
        check(engine.layoutPin(monitor: b.id, workspaceIndex: 0)?.solitary == true, "cover fixture: B's active workspace carries the target")

        _ = engine.store.selectWorkspace(id: 2, for: a.id)
        let aw2 = engine.store.workspaces(for: a.id)[1]
        Model.insert(&aw2.state, WindowId(6), nil, policy: policy)
        engine.focusedWindowID = WindowId(6)
        let onA = solitary(aw2, WindowId(6))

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

        check(engine.region.cover(of: b.workArea, on: b) == nil, "fixture: no region bounds B's frames")
        let framesBefore = engine.lastApplied
        engine.focusedWindowID = WindowId(1)
        check(engine.releaseSolitaryPins(), "the anywhere release ends both targets")

        check(
            !Self.transitions(of: engine).coverActive(on: b.id),
            "the anywhere release lands B's cover before it relayouts"
        )
        let slots = engine.resolveTargetBoxes(monitor: b, workspaceIndex: 0)
        check(
            engine.lastApplied[WindowId(3)] == slots[WindowId(3)]
                && engine.lastApplied[WindowId(5)] == slots[WindowId(5)],
            "B's windows are written at the restored column slots"
        )
        let written = [WindowId(3), WindowId(5)].compactMap { engine.lastApplied[$0] }
        check(written.count == 2, "B's two windows are written")

        let aWrites = [WindowId(1), WindowId(6)].filter { engine.lastApplied[$0] != framesBefore[$0] }
        check(
            aWrites.isEmpty,
            "the monitor whose target sat only on an inactive workspace publishes no frame "
                + "(wrote \(aWrites.map(String.init)))"
        )
        engine.stopTransitions()
        check(
            !engine.hasActiveTransition() && !engine.parker.isParked(engine.lastApplied[WindowId(1)]!, monitors: engine.store.monitors)
                && engine.parker.isParked(engine.lastApplied[WindowId(6)]!, monitors: engine.store.monitors),
            "the kernel's own stop lands the switch it still held: window 1 shown, window 6 parked"
        )
        check(onB.pin == nil && onA.pin == nil, "both targets are cleared")
    }

    /// An overview click while browsing a solitary pin goes into the pin; the
    /// provider may follow the click into a workspace it does not pin yet.
    mutating func solitaryPinOverviewCommitRules() {
        let display = Self.isolatedDisplay(931, x: 0)
        let local = SolitaryFixture(config: Config(), monitor: display, windows: [1, 2], columns: [[1, 2]])
        local.engine.stateWriter = StateWriter { _ in true }
        let provider = local.solitary(local.workspaces[0], window: 1)
        let address = Self.workspaceAddress(local.engine, display.id, 0)
        check(local.engine.overviewDrop(id: 1, into: address, contentPoint: Point(x: 700, y: 250)),
              "fixture: an overview drop can reorder a pinned window on its own workspace")
        check(provider.carried.isEmpty && provider.released.isEmpty && provider.pin?.window == 1,
              "a local overview reorder neither transfers nor releases the pin")

        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let fixture = SolitaryFixture(
            config: config, monitor: monitor, workspaceCount: 2, windows: [1, 2, 3, 4], columns: [[1, 2], [3, 4]]
        )
        let engine = fixture.engine
        let workspaces = fixture.workspaces

        let first = fixture.solitary(workspaces[0], window: 1)
        first.follows = true
        engine.focusedWindowID = 1
        engine.commitOverviewSelection(WindowId(2))
        check(first.pin?.window == 2 && first.selections == [2], "overview commit selects into the solitary pin (same workspace)")
        check(engine.focusedWindowID == 2, "overview commit focuses the selected target")

        engine.commitOverviewSelection(WindowId(3))
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == 1,
            "overview commit still switches the clicked window's workspace"
        )
        check(
            first.pin?.window == 3 && first.workspace === workspaces[1],
            "overview commit follows the selection into the destination workspace when the provider allows it"
        )
        check(engine.focusedWindowID == 3, "the followed selection is focused")

        let second = StaticLayoutPins(precedence: 0)
        engine.pins.add(second)
        second.pin = LayoutPin(window: 4, solitary: false, releasedByPan: false)
        engine.commitOverviewSelection(WindowId(4))
        check(second.pin == nil && first.pin?.window == 4, "overview commit converts a held lower-precedence pin")

        first.pin = nil
        engine.commitOverviewSelection(WindowId(1))
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == 0 && first.pin == nil && engine.focusedWindowID == 1,
            "overview commit from a non-solitary browse only switches and focuses"
        )
    }

    /// A focus report on a window of a solitary-pinned workspace selects it into the pin.
    /// An external selection of a tiled window beside a solitary pin on another workspace moves
    /// the pin to it and gives it the keyboard: the old pin target is parked, not focused.
    mutating func externalSelectionIntoAForeignSolitaryPinFocusesTheSelection() {
        let monitor = MonitorInfo(
            id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let fixture = SolitaryFixture(
            config: config, monitor: monitor, workspaceCount: 2, windows: [1, 2, 3], columns: [[1], [2, 3]]
        )
        let engine = fixture.engine
        let workspaces = fixture.workspaces
        let zen = fixture.solitary(workspaces[1], window: 2)
        check(engine.store.activeWorkspaceIndex(for: monitor.id) == 0 && zen.pin?.window == 2,
              "fixture: the second workspace is zen on window 2")
        engine.focusArbiter.noteUserInteraction(selection: .window(3))
        engine.acknowledgeFocusReport(WindowId(3), acknowledgeWorkspace: true, reveal: false)
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == 1 && zen.pin?.window == 3
                && zen.selections == [3],
            "the selection moves the pin to the selected window and switches to its workspace"
        )
        check(
            engine.focusedWindowID == 3 && workspaces[1].state.focused == 3
                && engine.focusReportIsVisible(WindowId(3)),
            "the selected window holds the keyboard focus, not the parked pin target (got \(String(describing: engine.focusedWindowID)))"
        )
    }

    mutating func externalSelectionIntoSolitaryPinRules() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let fixture = SolitaryFixture(
            config: config, monitor: monitor, workspaceCount: 2, windows: [1, 2, 3], columns: [[1, 2], [3]]
        )
        let engine = fixture.engine
        let workspaces = fixture.workspaces

        engine.focusArbiter.noteUserInteraction(selection: .window(3))
        engine.acknowledgeFocusReport(WindowId(3), acknowledgeWorkspace: true, reveal: false)
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == 1,
            "external selection of a parked window switches the workspace"
        )
        check(engine.focusedWindowID == 3, "external selection keeps focus on the selected window")

        let onSecond = fixture.solitary(workspaces[1], window: 3)
        engine.focusArbiter.noteUserInteraction(selection: .window(2))
        engine.acknowledgeFocusReport(WindowId(2), acknowledgeWorkspace: true, reveal: false)
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == 0,
            "selection back onto a workspace without a pin switches without touching the other"
        )
        check(onSecond.pin?.window == 3, "a workspace without a pin leaves the other workspace's pin untouched")

        let onFirst = fixture.solitary(workspaces[0], window: 1)
        engine.focusArbiter.noteUserInteraction(selection: .window(2))
        engine.acknowledgeFocusReport(WindowId(2), acknowledgeWorkspace: true, reveal: false)
        check(onFirst.pin?.window == 2 && onFirst.selections == [2], "same-workspace external selection becomes the pin")
        check(engine.focusedWindowID == 2, "the selection keeps focus")

        workspaces[0].state.focused = WindowId(1)
        engine.focusArbiter.noteUserInteraction(selection: .window(2))
        engine.acknowledgeFocusReport(WindowId(2), acknowledgeWorkspace: true, reveal: false)
        check(
            workspaces[0].state.focused == WindowId(2),
            "re-selecting the pinned target acknowledges it in the stored workspace"
        )

        engine.focusArbiter.noteUserInteraction(selection: .window(3))
        engine.acknowledgeFocusReport(WindowId(3), acknowledgeWorkspace: true, reveal: false)
        check(
            engine.store.activeWorkspaceIndex(for: monitor.id) == 1 && onSecond.pin?.window == 3,
            "selection into a pinned workspace switches to it and keeps its pin"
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
        Self.scriptedPlatform(of: engine).pointer = { Point(x: 120, y: 120) }
        for id: WindowId in [1, 2, 3, 4] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id, pid: 994_101,
                    ownerName: "Selection fixture", title: "", classification: .tiled,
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
        engine.focusController.cancelPendingFocus()
    }

    mutating func selectionRevealRules() {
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
        for index in 0..<5 {
            engine.catalog.register(
                WindowRecord(
                    windowID: WindowId(index + 1), pid: 111,
                    ownerName: "Test", title: "window \(index + 1)", classification: .tiled,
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
            !Engine.selectionIsVisible(Box(x: 9, y: 789, width: 1, height: 1), area: area, monitors: [monitor], parker: parker),
            "selection visibility: parked slivers are not visible"
        )
        check(
            !Engine.selectionIsVisible(Box(x: 2000, y: 100, width: 400, height: 400), area: area, monitors: [monitor], parker: parker),
            "selection visibility: frames outside the tiling area are not visible"
        )
        check(
            Engine.selectionIsVisible(Box(x: 100, y: 100, width: 300, height: 300), area: area, monitors: [monitor], parker: parker),
            "selection visibility: on-page frames are visible"
        )
        check(!FocusArbiter.recentInteraction(last: nil, now: 100), "recent interaction: none recorded is not recent")
        check(FocusArbiter.recentInteraction(last: 99, now: 100), "recent interaction: within the window is recent")
        check(FocusArbiter.recentInteraction(last: 98.5, now: 100), "selection lasts through its 1.5 second deadline")
        check(!FocusArbiter.recentInteraction(last: 98.5, now: 100.0.nextUp), "selection expires just after its deadline")
        check(!FocusArbiter.recentInteraction(last: 90, now: 100), "recent interaction: beyond the window is not recent")

        engine.acknowledgeFocusReport(WindowId(5), acknowledgeWorkspace: true, reveal: false)
        check(workspace.state.viewport == before, "same-workspace report without a recent interaction never pans")

        engine.focusArbiter.noteUserInteraction(selection: .window(5))
        engine.acknowledgeFocusReport(WindowId(5), acknowledgeWorkspace: true, reveal: false)
        check(workspace.state.viewport != before, "same-workspace selection after a real interaction reveals the page")
        let geometry = engine.layoutGeometry(workspace.state, monitor: monitor)
        let selected = geometry.boxes[WindowId(5)] ?? Box()
        check(
            selected.x >= workspace.state.viewport - 0.5
                && selected.x + selected.width <= workspace.state.viewport + area.width + 0.5,
            "the revealed page puts the selected window inside the viewport"
        )
    }
}

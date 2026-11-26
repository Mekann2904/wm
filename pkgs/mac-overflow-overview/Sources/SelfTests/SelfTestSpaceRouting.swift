@testable import OverflowKit
import ApplicationServices
import Foundation

extension SelfTest {
    private static func routingRecord(_ id: WindowId, monitor: MonitorInfo, space: Int) -> WindowRecord {
        let element = AXUIElementCreateSystemWide()
        let record = WindowRecord(
            windowID: id, pid: 992_001, element: element, appElement: element,
            ownerName: "Routing fixture", title: "", classification: .tiled,
            frame: Box(x: monitor.frame.x + 100, y: monitor.frame.y + 100, width: 400, height: 400)
        )
        record.spaceID = space
        record.presumedMinimized = true
        return record
    }

    mutating func nativeSpaceDisplayIsolation() {
        let primary = MonitorInfo(
            id: 901, workArea: Box(x: -1_000_000, y: -1_000_000, width: 2_000_000, height: 2_000_000),
            frame: Box(x: -1_000_000, y: -1_000_000, width: 2_000_000, height: 2_000_000)
        )
        let secondary = MonitorInfo(
            id: 902, workArea: Box(x: 3_000_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 3_000_000, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [primary, secondary])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [primary.id: 7, secondary.id: 8]
        engine.store.selectWorkspace(id: 9, for: primary.id)
        engine.store.selectWorkspace(id: 5, for: secondary.id)
        let original = engine.store.activeWorkspace(for: primary.id)!
        let unchanged = engine.store.activeWorkspace(for: secondary.id)!
        let first = Self.routingRecord(992_101, monitor: primary, space: 7)
        let second = Self.routingRecord(992_102, monitor: secondary, space: 8)
        engine.catalog.register(first)
        engine.catalog.register(second)
        original.state = WorkspaceState(columns: [[first.windowID]], focused: first.windowID)
        unchanged.state = WorkspaceState(columns: [[second.windowID]], focused: second.windowID)
        original.zen = first.windowID
        unchanged.maximized = second.windowID
        engine.focusedWindowID = second.windowID
        let primaryEpoch = engine.contextEpoch(on: primary.id)
        let secondaryEpoch = engine.contextEpoch(on: secondary.id)
        engine.commitSpaceChange(to: 8)
        check(engine.isCurrent(primaryEpoch), "focus flips do not expire an unchanged context's work")
        var primarySpace = 9
        engine.readSpaceSnapshot = { _ in SpaceSight.Snapshot(displays: [
            primary.id: .init(id: primarySpace, isUserSpace: true),
            secondary.id: .init(id: 8, isUserSpace: true)
        ], focusedSpace: 8, separateSpaces: true) }
        engine.spaceDidChange(to: 8)
        engine.spaceChangeConfirmTimer?.fire()
        check(!engine.isCurrent(primaryEpoch) && engine.isCurrent(secondaryEpoch), "a native switch expires only its display's epoch")
        check(engine.store.activeWorkspace(for: secondary.id) === unchanged, "native switch preserves the unchanged display's exact workspace")
        check(engine.store.activeWorkspace(for: secondary.id)?.maximized == second.windowID, "native switch preserves unchanged-display maximize")
        check(engine.focusedWindowID == second.windowID, "switching one display preserves acknowledged focus owned by another")
        unchanged.state.viewport = 123
        primarySpace = 7
        engine.spaceDidChange(to: 8)
        engine.spaceChangeConfirmTimer?.fire()
        check(engine.store.activeWorkspace(for: primary.id) === original, "focus flip does not change the owning key used for native Space restoration")
        check(engine.store.activeWorkspace(for: primary.id)?.zen == first.windowID, "native return restores original zen target")
        check(!engine.isCurrent(primaryEpoch), "return to the same Space never revives outgoing callbacks")
        check(engine.store.activeWorkspace(for: secondary.id) === unchanged && unchanged.state.viewport == 123, "native return never rolls back another display's edits")
    }

    mutating func nativeSpaceCancelsQueuedFrames() {
        let monitor = MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800), frame: Box(x: 100_000, y: 0, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let record = Self.routingRecord(992_111, monitor: monitor, space: 7)
        record.presumedMinimized = false
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: monitor.id)!.state.columns = [[record.windowID]]
        let lane = AXKernel.lane(for: record.pid)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        lane.async { entered.signal(); release.wait() }
        check(entered.wait(timeout: .now() + 2) == .success, "queued-frame fixture owns the app lane")
        engine.applyFrame(record.windowID, Box(x: 100_200, y: 120, width: 400, height: 400))
        check(engine.applier.hasPendingWork, "outgoing frame was enqueued")
        engine.commitSpaceChange(to: 8)
        check(!engine.applier.hasPendingWork, "native Space switch removes outgoing queued frames before the app lane unblocks")
        engine.applier.forget(window: record.windowID)
        release.signal()
        lane.sync {}
    }

    mutating func latePanelTitleRespectsNativeSpace() {
        let monitor = MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800), frame: Box(x: 100_000, y: 0, width: 1000, height: 800))
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Routing fixture", titleContains: "dedicated")]
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let record = Self.routingRecord(992_121, monitor: monitor, space: 7)
        engine.catalog.register(record)
        engine.adoptCreatedWindow(record, titleKnown: false)
        check(engine.pendingPanelDecision.contains(record.windowID), "title-filtered new window waits for its title")
        engine.commitSpaceChange(to: 8)
        record.title = "ordinary window"
        engine.panelTitleCompleted(record.windowID)
        check(engine.assignment(of: record.windowID) == nil, "late ordinary title cannot adopt outgoing native-Space window")
        check(record.spaceID == 7, "late title does not falsify native Space membership")
    }

    mutating func rejectedFocusAnchorIsAtomic() {
        let monitor = MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800), frame: Box(x: 100_000, y: 0, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let foreign = Self.routingRecord(992_131, monitor: monitor, space: 8)
        engine.catalog.register(foreign)
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[foreign.windowID]])
        engine.focusWorkspaceAnchor(monitorID: monitor.id, workspaceIndex: 0)
        check(engine.focusedWindowID == nil && workspace.state.focused == nil, "rejected anchor changes neither engine nor workspace focus")
        FocusController.cancelPendingFocus()
    }

    mutating func panelAdmissionValidatesDestinationSpace() {
        let primary = MonitorInfo(id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800), frame: Box(x: 0, y: 0, width: 1000, height: 800))
        let secondary = MonitorInfo(id: 902, workArea: Box(x: 1000, y: 0, width: 1000, height: 800), frame: Box(x: 1000, y: 0, width: 1000, height: 800))
        var config = Config()
        config.panel.apps = [Config.PanelAppConfig(ownerName: "Routing fixture", titleContains: "dedicated")]
        let engine = Self.isolatedEngine(config: config, monitors: [primary, secondary])
        engine.activeSpaceID = 8
        engine.spaceOfDisplay = [primary.id: 7, secondary.id: 8]
        engine.readPointerLocation = { Point(x: 1200, y: 200) }
        let record = Self.routingRecord(992_141, monitor: secondary, space: 8)
        record.title = "dedicated"
        engine.catalog.register(record)
        check(engine.belongsToActiveSpace(record), "secondary-display candidate is visible")
        engine.adoptCreatedWindow(record)
        check(!engine.isPanelWindow(record.windowID), "panel cannot occupy a primary-display slot with a secondary native-Space window")
        check(engine.belongsToActiveSpace(record), "rejected panel claim preserves candidate membership")
        check(!engine.panelReservesWidth(on: primary), "rejected panel claim creates no invisible reservation")
        check(record.spaceID == 8, "panel rejection never retags the window to pretend AX moved it between Spaces")
        record.spaceID = nil
        record.presumedMinimized = false
        engine.spaceOfDisplay = [primary.id: 7]
        check(!engine.adoptPanel(record) && record.spaceID == nil, "unlearned secondary Space cannot authorize a primary dock or forge the primary tag")
        let target = engine.admissionTarget(for: record)
        check(target?.monitor.id == secondary.id && target?.space == nil, "own-display admission keeps unlearned membership unknown until observed")
    }

    mutating func nativeSpaceCancelsGestureOrigins() {
        let monitor = MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800), frame: Box(x: 100_000, y: 0, width: 1000, height: 800))
        for resize in [false, true] {
            let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            let record = Self.routingRecord(992_151, monitor: monitor, space: 7)
            engine.catalog.register(record)
            let source = engine.store.activeWorkspace(for: monitor.id)!
            source.state = WorkspaceState(columns: [[record.windowID]], focused: record.windowID)
            let original = source.state
            engine.panelWidthsByDisplay[monitor.display] = 300
            if resize { engine.changes.beginResize(record.windowID) }
            else { engine.changes.beginDrag(record.windowID) }
            source.state.columns = []
            engine.panelWidthsByDisplay[monitor.display] = 160
            engine.commitSpaceChange(to: 8, on: monitor.id)
            check(!engine.changes.hasActiveDrags, "native switch cancels armed drag and resize state")
            check(source.state == original, "hibernation restores the gesture's origin before saving it")
            let incoming = engine.store.activeWorkspace(for: monitor.id)!
            incoming.state.viewport = 42
            engine.changes.cancelContext(on: monitor.id)
            check(incoming.state.viewport == 42, "late gesture cancellation cannot restore outgoing state into incoming workspace")
            engine.commitSpaceChange(to: 7, on: monitor.id)
            check(engine.store.activeWorkspace(for: monitor.id) === source && source.state == original, "return restores a complete model, not a lifted-out preview")
            if resize { check(engine.panelWidthsByDisplay[monitor.display] == 300, "resize cancellation restores context-owned panel width") }
        }
    }

    mutating func nativeSpaceKeepsOtherDisplayGesture() {
        let first = MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800), frame: Box(x: 100_000, y: 0, width: 1000, height: 800))
        let second = MonitorInfo(id: 902, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800), frame: Box(x: 101_000, y: 0, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [first, second])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [first.id: 7, second.id: 8]
        let record = Self.routingRecord(992_161, monitor: second, space: 8)
        engine.catalog.register(record)
        let source = engine.store.activeWorkspace(for: second.id)!
        source.state = WorkspaceState(columns: [[record.windowID]])
        engine.changes.beginDrag(record.windowID)
        source.state.columns = []
        engine.commitSpaceChange(to: 9, on: first.id)
        check(engine.changes.isDragging(record.windowID), "switching another display does not cancel its neighbour's gesture")
        check(engine.store.activeWorkspace(for: second.id) === source && source.state.columns.isEmpty, "another display's live preview remains untouched")
        engine.changes.cancelContext(on: second.id)
        check(source.state.columns == [[record.windowID]], "remaining gesture still restores its own workspace")
    }

    mutating func displayLossRestoresTheResizeOriginsDisplayWidth() {
        let a = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-4000-8000-0000000A0A0A"
        )
        let b = MonitorInfo(
            id: 902, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 101_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-4000-8000-0000000B0B0B"
        )
        var config = Config()
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0.25
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let engine = Self.isolatedEngine(config: config, monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        let element = AXUIElementCreateSystemWide()
        let dock = WindowRecord(
            windowID: 992_201, pid: 992_001, element: element, appElement: element,
            ownerName: "Vivaldi", title: "", classification: .tiled,
            frame: Box(x: a.frame.x + 742, y: 8, width: 250, height: 784)
        )
        engine.catalog.register(dock)
        check(engine.adoptPanelWindowsIfVacant(), "fixture: the dock adopts its window")
        dock.frame = Box(x: a.frame.x + 392, y: 8, width: 600, height: 784)
        engine.applyPanelUserResize(dock.windowID)
        check(near(engine.panelWidth(for: a), 600), "fixture: the dock carries a saved width")

        engine.changes.beginResize(dock.windowID)
        dock.frame = Box(x: a.frame.x + 832, y: 8, width: 160, height: 784)
        engine.previewPanelUserResize(dock.windowID)
        check(near(engine.panelWidth(for: a), 160), "fixture: the live preview moves the saved width")

        _ = engine.updateDisplayContexts(to: [b])
        check(!engine.changes.hasActiveDrags, "a lost display cancels the resize gesture")
        check(
            near(engine.panelWidth(for: a), 600),
            "the cancelled resize writes the pre-gesture width back under the gesture display"
        )

        let returned = MonitorInfo(id: 911, workArea: a.workArea, frame: a.frame, uuid: a.uuid)
        _ = engine.updateDisplayContexts(to: [b, returned])
        check(
            near(engine.panelWidth(for: returned), 600),
            "the restored width follows the display to its new runtime id"
        )

        FocusController.cancelPendingFocus()
    }

    mutating func frameCancellationSuppressesLateResults() {
        let monitor = MonitorInfo(id: 901, workArea: Box(), frame: Box())
        let record = Self.routingRecord(992_171, monitor: monitor, space: 7)
        let applier = FrameApplier(applyFrame: { _, _, _, _, _ in true })
        let lane = AXKernel.lane(for: record.pid)
        let target = Box(x: 100, y: 100, width: 400, height: 400)
        var reports = 0
        applier.onWriteResults = { _, _ in reports += 1 }
        applier.enqueue(record, frame: target, verifiable: false)
        lane.sync {}
        applier.cancelPending(windowIDs: [record.windowID])
        applier.enqueue(record, frame: target, verifiable: false)
        lane.sync {}
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        check(reports == 0, "cancelled write's delayed success cannot affect an equal-frame new request")
        applier.forget(window: record.windowID)
    }

    mutating func nativeReturnPrunesOnlyItsTransferredMembers() {
        let first = MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800), frame: Box(x: 100_000, y: 0, width: 1000, height: 800))
        let second = MonitorInfo(id: 902, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800), frame: Box(x: 101_000, y: 0, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [first, second])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [first.id: 7, second.id: 8]
        let stayed = Self.routingRecord(992_181, monitor: first, space: 7)
        let tiled = Self.routingRecord(992_182, monitor: first, space: 7)
        let floating = Self.routingRecord(992_183, monitor: first, space: 7)
        let pinned = Self.routingRecord(992_184, monitor: first, space: 7)
        floating.tilingMode = .userFloating
        pinned.tilingMode = .userFloating
        for record in [stayed, tiled, floating, pinned] { engine.catalog.register(record) }
        let original = engine.store.activeWorkspace(for: first.id)!
        original.state = WorkspaceState(columns: [[stayed.windowID], [tiled.windowID]], focused: tiled.windowID)
        original.floating[floating.windowID] = floating.frame
        original.maximized = tiled.windowID
        original.zen = tiled.windowID
        original.zenMaximized = true
        engine.pinnedPlacements[pinned.windowID] = Engine.PinnedPlacement(monitor: first.id, frame: pinned.frame)
        engine.commitSpaceChange(to: 9, on: first.id)
        let destination = engine.store.activeWorkspace(for: second.id)!
        destination.state = WorkspaceState(columns: [[tiled.windowID]], focused: tiled.windowID)
        for record in [tiled, floating, pinned] {
            record.spaceID = 8
            record.frame.x += 1000
            check(engine.belongsToActiveSpace(record) && !engine.canPublish(record, to: first.id), "visible membership never authorizes a foreign publication destination")
        }
        destination.floating[floating.windowID] = floating.frame
        engine.pinnedPlacements[pinned.windowID] = Engine.PinnedPlacement(monitor: second.id, frame: pinned.frame)
        engine.focusedWindowID = tiled.windowID
        engine.commitSpaceChange(to: 7, on: first.id)
        check(original.state.columns == [[stayed.windowID]] && original.floating.isEmpty, "incoming list removes only members no longer on its native Space")
        check(original.maximized == nil && original.zen == nil && !original.zenMaximized, "incoming pruning removes foreign publication overrides")
        check(destination.state.columns == [[tiled.windowID]] && destination.floating[floating.windowID] == floating.frame, "incoming pruning never deletes the other display's legitimate membership")
        check(engine.pinnedPlacements[pinned.windowID]?.monitor == second.id, "hibernated pinned placement cannot overwrite its new visible owner")
        check(engine.focusedWindowID == tiled.windowID, "pruning a stale copy preserves visible destination focus")
    }
}

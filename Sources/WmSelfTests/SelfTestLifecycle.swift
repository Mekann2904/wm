import ApplicationServices
import Foundation
import WmCore
import WmKernel

extension SelfTest {
    private static func lifecycleRecord(
        _ id: WindowId,
        frame: Box,
        space: Int? = nil,
        classification: WindowClass = .tiled,
        owner: String = "Lifecycle fixture"
    ) -> WindowRecord {
        let record = WindowRecord(
            windowID: id, pid: 991_001,
            ownerName: owner, title: "", classification: classification, frame: frame
        )
        record.spaceID = space
        return record
    }

    private static func coverEngineFixture(monitors: [MonitorInfo]) -> Engine {
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        config.animationDurationMs = 200
        let engine = Self.engineFixture(monitors: monitors, config: config)
        return engine
    }

    mutating func nativeSpaceSwitchRoundTrip() {
        let monitor = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let first = Self.lifecycleRecord(991_001, frame: Box(x: 0, y: 0, width: 400, height: 600), space: 7)
        first.offScreen = true
        engine.catalog.register(first)
        let originalStore = engine.store
        originalStore.selectWorkspace(id: 9, for: monitor.id)
        let originalWorkspace = originalStore.activeWorkspace(for: monitor.id)!
        originalWorkspace.state = WorkspaceState(columns: [[first.windowID]], focused: first.windowID)
        let pins = StaticLayoutPins(precedence: 1)
        pins.workspace = originalWorkspace
        pins.pin = LayoutPin(window: first.windowID, solitary: true, releasedByPan: true)
        engine.pins.add(pins)
        engine.focusedWindowID = first.windowID
        _ = Self.claimScriptedRegion(engine, monitor: monitor.id, width: 300, open: false)
        engine.regionWidthsByDisplay[monitor.display] = 300
        let outgoing = engine.beginTransition(kind: .cover, on: monitor.id) { _ in }
        engine.work(on: monitor.id).pan.pending = true
        engine.work(on: monitor.id).pan.monitorID = monitor.id
        engine.deferred.parks = [(monitor.id, workspaceID: 9)]

        engine.commitSpaceChange(to: 8)
        check(engine.activeSpaceID == 8, "switch updates the active native Space")
        check(engine.spaceOfDisplay[monitor.id] == 8, "single-display switch updates its Space map even with no attributable focus or cursor")
        let firstKey = Engine.SpaceContextKey(monitor: monitor.id, space: 7)
        let secondKey = Engine.SpaceContextKey(monitor: monitor.id, space: 8)
        check(engine.spaceContexts[firstKey]?.workspaces.workspaces.contains { $0 === originalWorkspace } == true, "outgoing display context retains its exact workspaces")
        check(engine.spaceContexts[secondKey] == nil, "incoming context is not replaced by the outgoing context")
        check(engine.store === originalStore && engine.tiledPlacements().isEmpty && engine.store.activeWorkspace(for: monitor.id) !== originalWorkspace, "first visit installs a fresh display list, not a second global store")
        check(engine.focusedWindowID == nil, "first visit does not retain outgoing focus")
        check(!engine.work(on: monitor.id).pan.pending && engine.work(on: monitor.id).pan.monitorID == nil && engine.deferred.parks.isEmpty, "outgoing pan and parking work cannot settle into the incoming context")
        check(engine.transitionSettled(outgoing, cancelled: false) == .ignore, "outgoing publication completion is invalid after a native Space switch")

        let secondStore = engine.store
        let second = Self.lifecycleRecord(991_002, frame: Box(x: 0, y: 0, width: 400, height: 600), space: 8)
        second.offScreen = true
        engine.catalog.register(second)
        let secondWorkspace = secondStore.activeWorkspace(for: monitor.id)!
        secondWorkspace.state = WorkspaceState(columns: [[second.windowID]], focused: second.windowID)
        engine.focusedWindowID = second.windowID
        engine.regionWidthsByDisplay[monitor.display] = 220

        engine.commitSpaceChange(to: 7)
        check(engine.store.activeWorkspace(for: monitor.id) === originalWorkspace, "return restores the exact original workspace object")
        check(engine.store.activeWorkspace(for: monitor.id)?.id == 9, "return restores the original virtual workspace")
        check(engine.tiledAssignment(of: first.windowID) != nil && engine.tiledAssignment(of: second.windowID) == nil, "contexts never mix their window membership")
        check(engine.focusedWindowID == first.windowID, "return restores original focus")
        check(engine.layoutPin(monitor: monitor.id, workspaceIndex: engine.store.activeWorkspaceIndex(for: monitor.id))?.solitary == true,
              "return preserves a pin the provider keys by the workspace object")
        check(engine.regionWidthsByDisplay[monitor.display] == 300, "return restores the width archived with the context")
        check(engine.spaceContexts[secondKey]?.workspaces.workspaces.contains { $0 === secondWorkspace } == true, "return hibernates the second display context under its owning key")

        engine.commitSpaceChange(to: 8)
        check(engine.store.activeWorkspace(for: monitor.id) === secondWorkspace && engine.tiledAssignment(of: second.windowID) != nil, "subsequent visits restore the second context too")
        check(engine.focusedWindowID == second.windowID, "subsequent visits restore incoming focus, not just its membership")
    }

    mutating func nativeSpaceFlipKeepsContext() {
        let primary = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800)
        )
        let secondary = MonitorInfo(
            id: 902, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 101_000, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [primary, secondary])
        engine.activeSpaceID = 7
        let map: [MonitorId: Int] = [primary.id: 7, secondary.id: 8]
        engine.spaceOfDisplay = map
        let originalStore = engine.store
        for space in [8, 7, 8] {
            engine.commitSpaceChange(to: space)
            check(engine.store === originalStore, "cross-display focus flip keeps the installed model")
            check(engine.spaceContexts.isEmpty, "focus flip never creates hibernated contexts")
            check(engine.spaceOfDisplay == map, "focus flip preserves both display mappings")
        }
        engine.commitSpaceChange(to: 8)
        check(engine.store === originalStore && engine.spaceContexts.isEmpty, "duplicate Space confirmation is a no-op")
    }

    mutating func foreignFocusAndQueuedFocusAreRejected() {
        let monitor = MonitorInfo(
            id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let frame = Box(x: 100, y: 100, width: 400, height: 400)
        let local = Self.lifecycleRecord(991_061, frame: frame, space: 7)
        let foreign = Self.lifecycleRecord(991_062, frame: frame, space: 8)
        for record in [local, foreign] {
            record.offScreen = true
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[local.windowID], [foreign.windowID]], focused: local.windowID)
        engine.focusedWindowID = local.windowID
        engine.focusWindow(foreign.windowID)
        check(engine.focusedWindowID == local.windowID, "explicit focus cannot activate a foreign native Space")
        check(workspace.state.focused == local.windowID, "rejected foreign focus does not mutate workspace focus")
        engine.focusController.cancelPendingFocus()

        let lane = ApplicationLane.of(pid: local.pid)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        lane.async {
            entered.signal()
            release.wait()
        }
        check(entered.wait(timeout: .now() + 2) == .success, "focus fixture owns the app lane")
        var applied = false
        let controller = engine.focusController
        Self.scriptedWriter(of: engine).focus = { _, _ in applied = true }
        controller.focusAsync(local, raise: false)
        controller.hopQueue.sync {}
        engine.commitSpaceChange(to: 8)
        release.signal()
        lane.sync {}
        check(!applied, "native Space switch cancels outgoing focus already queued on an app lane")
    }

    mutating func spaceRestampIgnoresInvisibleWindows() {
        let monitor = MonitorInfo(
            id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let frame = Box(x: 100, y: 100, width: 400, height: 400)
        let invisible = Self.lifecycleRecord(991_011, frame: frame, space: 8)
        invisible.offScreen = true
        let visible = Self.lifecycleRecord(991_012, frame: frame, space: 8)
        engine.catalog.register(invisible)
        engine.catalog.register(visible)

        engine.restampDisplaySpaces()
        check(invisible.spaceID == 8, "off-screen records keep their native Space tag despite stale visible-looking bounds")
        check(!engine.belongsToActiveSpace(invisible), "off-screen foreign windows remain foreign after reconcile restamping")
        check(visible.spaceID == 7, "a composited window can heal a stale native Space tag")

        let neighbor = MonitorInfo(
            id: 902, workArea: Box(x: 1000, y: 800, width: 1000, height: 800),
            frame: Box(x: 1000, y: 800, width: 1000, height: 800)
        )
        let diagonal = Self.isolatedEngine(config: Config(), monitors: [monitor, neighbor])
        diagonal.activeSpaceID = 7
        diagonal.spaceOfDisplay = [monitor.id: 7, neighbor.id: 8]
        let parked = Self.lifecycleRecord(
            991_013,
            frame: diagonal.parker.parkedFrame(windowSize: (400, 400), monitor: monitor, corner: .bottomRight),
            space: 7
        )
        diagonal.catalog.register(parked)
        diagonal.store.activeWorkspace(for: monitor.id)!.state.columns = [[parked.windowID]]
        diagonal.restampDisplaySpaces()
        check(parked.spaceID == 7, "a parked center inside another display cannot retag its native Space")
    }

    mutating func parkedWindowsKeepDisplaySpaceMembership() {
        let primary = MonitorInfo(
            id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let secondary = MonitorInfo(
            id: 902, workArea: Box(x: 1000, y: 0, width: 1000, height: 800),
            frame: Box(x: 1000, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [primary, secondary])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [primary.id: 7, secondary.id: 8]
        for (offset, corner) in [ParkCorner.bottomLeft, .bottomRight].enumerated() {
            let parked = Self.lifecycleRecord(
                WindowId(991_021 + offset),
                frame: engine.parker.parkedFrame(windowSize: (400, 400), monitor: secondary, corner: corner),
                space: 8
            )
            engine.catalog.register(parked)
            check(engine.belongsToActiveSpace(parked), "parked window uses its owning display's Space, not the globally focused Space")
        }
        let retreated = Self.lifecycleRecord(
            991_023, frame: Box(x: 1100, y: 799, width: 400, height: 400), space: 8
        )
        engine.catalog.register(retreated)
        engine.store.activeWorkspace(for: secondary.id)!.state.columns = [[retreated.windowID]]
        check(engine.belongsToActiveSpace(retreated), "publication-only retreat retains model-owned display attribution")
        engine.pruneForeignWindows()
        check(engine.tiledAssignment(of: retreated.windowID)?.monitor == secondary.id, "foreign prune does not remove a visible secondary display's retreated tile")
    }

    mutating func createdAndFloatingWindowsRespectDisplaySpaces() {
        let primary = MonitorInfo(
            id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let secondary = MonitorInfo(
            id: 902, workArea: Box(x: 1000, y: 0, width: 1000, height: 800),
            frame: Box(x: 1000, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        let engine = Self.isolatedEngine(config: config, monitors: [primary, secondary])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [primary.id: 7, secondary.id: 8]
        Self.scriptedPlatform(of: engine).pointer = { Point(x: 1200, y: 200) }
        let frame = Box(x: 1100, y: 100, width: 400, height: 400)
        for (offset, space) in [Int?(8), nil].enumerated() {
            let created = Self.lifecycleRecord(WindowId(991_031 + offset), frame: frame, space: space)
            engine.catalog.register(created)
            engine.adoptCreatedWindow(created)
            check(created.spaceID == 8, "created window is tagged with its own display's native Space")
            check(engine.tiledAssignment(of: created.windowID)?.monitor == secondary.id, "created window on the non-focused visible display is adopted on that display")
        }

        let foreign = Self.lifecycleRecord(991_033, frame: frame, space: 9, classification: .floatingTracked)
        engine.catalog.register(foreign)
        engine.anchorFloatingWindow(foreign)
        check(engine.floatingAssignment(of: foreign.windowID) == nil, "floating intake cannot bypass the foreign-Space gate")

        let floating = Self.lifecycleRecord(991_034, frame: frame, classification: .floatingTracked)
        engine.catalog.register(floating)
        engine.anchorFloatingWindow(floating)
        check(floating.spaceID == 8, "floating intake stamps its owning display's native Space")
        check(engine.floatingAssignment(of: floating.windowID)?.monitor == secondary.id, "visible secondary-display floating window is anchored there")

        for (offset, classification) in [WindowClass.tiled, .floatingTracked].enumerated() {
            let unseen = Self.lifecycleRecord(WindowId(991_035 + offset), frame: frame, classification: classification)
            unseen.offScreen = true
            engine.catalog.register(unseen)
            engine.adoptCreatedWindow(unseen)
            check(unseen.spaceID == nil && engine.assignment(of: unseen.windowID) == nil, "untagged off-screen intake waits until its native Space becomes observable")
        }
        let overlayOwned = Self.lifecycleRecord(991_037, frame: frame, classification: .floatingTracked)
        engine.catalog.register(overlayOwned)
        engine.catalog.claimFloating(overlayOwned.windowID, owner: "overlay")
        engine.anchorFloatingWindow(overlayOwned)
        check(engine.assignment(of: overlayOwned.windowID) == nil, "caps overlay ownership stays outside floating workspace membership")
    }

    /// A display `menuBar` points tall above its work area, as a laptop's is.
    static func placementDisplay(_ id: MonitorId, x: Double, width: Double = 1000, height: Double = 800,
                                 menuBar: Double = 0) -> MonitorInfo {
        MonitorInfo(id: id, workArea: Box(x: x, y: menuBar, width: width, height: height - menuBar),
                    frame: Box(x: x, y: 0, width: width, height: height))
    }

    /// A kit engine on `monitors` whose first display tiles `tiled`, one column each, with `focused`
    /// or the last of them focused and shown, and whose pointer rests at `pointer`.
    static func creationFixture(
        monitors: [MonitorInfo], tiled: [WindowId], pointer: Point, focused: WindowId? = nil,
        config: Config = Config()
    ) -> (engine: Engine, workspace: Workspace, parent: WindowRecord) {
        let engine = Self.engineFixture(monitors: monitors, config: config)
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let monitor = monitors[0]
        var records: [WindowRecord] = []
        for window in tiled {
            let record = Self.isolatedRecord(window, on: monitor, space: 0)
            record.offScreen = false
            engine.catalog.register(record)
            records.append(record)
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        for window in tiled {
            Model.insert(&workspace.state, window, nil, policy: engine.modelPolicy(on: monitor.id))
        }
        workspace.state.focused = focused ?? tiled.last
        engine.focusedWindowID = focused ?? tiled.last
        Self.scriptedPlatform(of: engine).pointer = { pointer }
        engine.relayout(monitor: monitor, animated: false)
        return (engine, workspace, records.last!)
    }

    /// Opens `id` from `parent`'s application at `frame`, as the daemon's first sight of it does.
    static func open(_ id: WindowId, from parent: WindowRecord, at frame: Box, in engine: Engine,
                     classification: WindowClass = .tiled) {
        engine.windowCreated(id, draft: Self.draft(
            windowID: id, pid: parent.pid, ownerName: parent.ownerName, title: "opened",
            classification: classification, frame: frame))
    }

    /// The columns of `workspace` the engine shows on the display, in order: a window the engine
    /// parks has a frame off the display, which is not shown.
    static func shownColumns(_ workspace: Workspace, of engine: Engine, on monitor: MonitorInfo) -> [[WindowId]] {
        let boxes = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        return workspace.state.columns.filter { column in
            column.contains { id in
                boxes[id].map { !engine.parker.isParked($0, monitors: engine.store.monitors) } == true
            }
        }
    }

    mutating func aWindowOpenedWithThePointerAtTheCentreOfAColumnTakesTheColumnBesideIt() {
        let monitor = Self.placementDisplay(981, x: 981_000, width: 1200, height: 800)
        let first = WindowId(981_001)
        let fixture = Self.creationFixture(
            monitors: [monitor], tiled: [first], pointer: Point(x: monitor.frame.x + 600, y: 400))
        let opened = WindowId(981_002)
        Self.open(opened, from: fixture.parent,
                   at: Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 300), in: fixture.engine)
        let columns = fixture.workspace.state.columns
        check(columns == [[first], [opened]],
              "a window opened with the pointer at the centre of a wide window takes the column beside it (columns \(columns))")
        let beside = fixture.engine.lastApplied[first]
        let landed = fixture.engine.lastApplied[opened]
        check(landed.map { $0.height } == beside.map { $0.height } && landed.map { $0.y } == beside.map { $0.y },
              "the opened window and the window beside it share a top edge and a height (opened \(String(describing: landed)), beside \(String(describing: beside)))")
    }

    mutating func aWindowTheFocusedApplicationOpensStaysOnTheFocusedWindowsDisplay() {
        let a = Self.isolatedDisplay(982_901, x: 982_000)
        let b = Self.isolatedDisplay(982_902, x: 983_000)
        let focused = WindowId(982_001)
        let fixture = Self.creationFixture(
            monitors: [a, b], tiled: [focused], pointer: Point(x: b.frame.x + 500, y: 400))
        let opened = WindowId(982_002)
        Self.open(opened, from: fixture.parent, at: Box(x: a.frame.x + 100, y: 100, width: 400, height: 300),
                   in: fixture.engine)
        let landed = fixture.engine.tiledAssignment(of: opened)?.monitor
        let frame = fixture.engine.lastApplied[opened]
        check(landed == a.id,
              "a window its focused application opened on its own display stays there though the pointer rests on another (landed on monitor \(String(describing: landed)), a=\(a.id) b=\(b.id), frame \(String(describing: frame)))")
    }

    mutating func aWindowOpenedWhileThePointerIsInTheMenuBarTakesTheColumnBesideTheFocusedOne() {
        let monitor = Self.placementDisplay(983, x: 983_000, width: 1200, height: 900, menuBar: 25)
        let left = WindowId(983_001), focused = WindowId(983_002), right = WindowId(983_003)
        let fixture = Self.creationFixture(
            monitors: [monitor], tiled: [left, focused, right],
            pointer: Point(x: monitor.frame.x + 600, y: monitor.workArea.y + 400), focused: focused)
        let engine = fixture.engine
        let workspace = fixture.workspace
        _ = engine.pan(monitorID: monitor.id, direction: 1)
        Self.scriptedPlatform(of: engine).pointer = { Point(x: monitor.frame.x + 600, y: 10) }
        let before = Self.shownColumns(workspace, of: engine, on: monitor)
        let opened = WindowId(983_004)
        Self.open(opened, from: fixture.parent, at: Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 300),
                   in: engine)
        let columns = workspace.state.columns
        let after = Self.shownColumns(workspace, of: engine, on: monitor)
        let focus = columns.firstIndex(of: [focused])
        let beside = focus.map { focus in
            columns.indices.contains { column in abs(column - focus) == 1 && columns[column] == [opened] }
        } ?? false
        check(beside,
              "a window opened while the pointer is in the menu bar takes the column beside the focused one (columns \(columns))")
        check(after.contains { $0.contains(focused) },
              "the focused window stays on the display (shown before \(before), after \(after), viewport \(workspace.state.viewport))")
    }

    mutating func aDialogItsParentOpensOnItsOwnDisplayStaysBesideItsParent() {
        let a = Self.placementDisplay(985_901, x: 985_000)
        for (index, b) in [Self.placementDisplay(985_902, x: 986_000),
                           Self.placementDisplay(985_903, x: 986_000, width: 700, height: 500)].enumerated() {
            let parent = WindowId(985_001)
            let fixture = Self.creationFixture(
                monitors: [a, b], tiled: [parent], pointer: Point(x: b.frame.x + 300, y: 200))
            let dialog = WindowId(985_002)
            let opened = Box(x: a.frame.x + 620, y: 300, width: 300, height: 200)
            Self.open(dialog, from: fixture.parent, at: opened, in: fixture.engine,
                      classification: .floatingTracked)
            let landed = fixture.engine.floatingAssignment(of: dialog)?.monitor
            let frame = fixture.engine.lastApplied[dialog]
            check(landed == a.id && frame == opened,
                  "a dialog its parent opens beside it on its own display stays there though the pointer rests on another (display \(index): assignment \(String(describing: landed)), a=\(a.id) b=\(b.id), frame \(String(describing: frame)), opened at \(opened))")
        }
    }

    mutating func settledSlidePrewarmsAdjacentWorkspaces() {
        let monitor = MonitorInfo(
            id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.animationDurationMs = 100
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let below = Self.lifecycleRecord(991_075, frame: Box(x: 0, y: 0, width: 300, height: 300))
        let above = Self.lifecycleRecord(991_076, frame: Box(x: 0, y: 0, width: 300, height: 300))
        for record in [below, above] { engine.catalog.register(record) }
        _ = engine.store.ensureWorkspace(id: 1, for: monitor.id)
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        _ = engine.store.ensureWorkspace(id: 3, for: monitor.id)
        engine.store.selectWorkspace(id: 2, for: monitor.id)
        engine.store.workspace(id: 1, for: monitor.id)!.state.columns = [[below.windowID]]
        engine.store.workspace(id: 3, for: monitor.id)!.state.columns = [[above.windowID]]
        let cover = engine.beginTransition(kind: .cover, on: monitor.id) { _ in
            engine.coverEnded(focusMonitor: monitor.id, focusRequest: nil)
        }
        check(engine.transitionSettled(cover, cancelled: false) == .commit, "the cover's settle runs its handling")
        check(Set(Self.transitions(of: engine).prewarmed) == [below.windowID, above.windowID],
              "a settled slide captures the neighboring workspaces' windows for the next switch")
        engine.focusController.cancelPendingFocus()
    }

    mutating func coverLandsBeforePublicationRules() {
        let monitor = MonitorInfo(
            id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let other = MonitorInfo(
            id: 902, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800)
        )
        let engine = Self.coverEngineFixture(monitors: [monitor, other])
        defer {
            engine.stopTransitions()
            Self.transitions(of: engine).cancel(on: nil, except: [])
        }
        for id: WindowId in [11, 12] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id, pid: 112,
                    ownerName: "cover-close", title: "w\(id)",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let policy = LayoutPolicy(visibleColumns: 2)
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(11), nil, policy: policy)
        Model.insert(&workspace.state, WindowId(12), nil, policy: policy)
        engine.focusedWindowID = WindowId(11)
        engine.relayout(monitor: monitor, animated: false)
        let covered = engine.lastApplied[WindowId(11)]

        let armed = Self.transitions(of: engine).cover(
            monitor: monitor,
            viewport: monitor.workArea,
            entries: [
                TransitionEntry(
                    id: WindowId(12),
                    from: Box(x: 500, y: 0, width: 490, height: 800),
                    to: Box(x: 500, y: 0, width: 490, height: 800)
                )
            ],
            operation: FixtureTransitionOperation(),
            reveal: {},
            settled: {}
        )
        check(
            armed && Self.transitions(of: engine).coverActive(on: monitor.id),
            "cover fixture: a proxy cover is live"
        )

        engine.windowDestroyedNow(WindowId(12))
        check(
            !Self.transitions(of: engine).coverActive(on: monitor.id),
            "the close publication lands the monitor's cover before it writes"
        )
        let survivor = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[WindowId(11)]
        let written = engine.lastApplied[WindowId(11)]
        check(
            written != nil && written == survivor && written != covered,
            "the survivor is written at its one-column slot, not left at the covered frame"
        )

        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        engine.switchWorkspace(monitorID: monitor.id, toIndex: 1)
        engine.relayout(monitor: monitor, animated: false)
        check(
            !Self.transitions(of: engine).coverActive(on: monitor.id),
            "a bare relayout lands the switch's cover"
        )
        let parkedRecord = engine.catalog.records[WindowId(11)]
        check(
            parkedRecord != nil
                && engine.lastApplied[WindowId(11)] == engine.parkFrame(for: parkedRecord!, monitor: monitor),
            "the frames the cover was hiding are written at their targets"
        )

        Self.transitions(of: engine).cancel(on: nil, except: [])
        let parked = engine.lastApplied[WindowId(11)] ?? Box(x: 0, y: 0, width: 490, height: 800)
        let rearmed = Self.transitions(of: engine).cover(
            monitor: monitor,
            viewport: monitor.workArea,
            entries: [TransitionEntry(id: WindowId(11), from: parked, to: parked)],
            operation: FixtureTransitionOperation(),
            reveal: {},
            settled: {}
        )
        engine.relayout(monitor: monitor, animated: true)
        check(
            rearmed && !Self.transitions(of: engine).coverActive(on: monitor.id),
            "an animated publication lands the cover too"
        )

        engine.stopTransitions()
        Self.transitions(of: engine).cancel(on: nil, except: [])
        let firstArmed = Self.transitions(of: engine).cover(
            monitor: monitor,
            viewport: monitor.workArea,
            entries: [TransitionEntry(id: WindowId(11), from: parked, to: parked)],
            operation: FixtureTransitionOperation(),
            reveal: {},
            settled: {}
        )
        let otherArmed = Self.transitions(of: engine).cover(
            monitor: other,
            viewport: other.workArea,
            entries: [
                TransitionEntry(
                    id: WindowId(21),
                    from: Box(x: 100_500, y: 0, width: 490, height: 800),
                    to: Box(x: 100_500, y: 0, width: 490, height: 800)
                )
            ],
            operation: FixtureTransitionOperation(),
            reveal: {},
            settled: {}
        )
        engine.relayout(monitor: monitor, animated: false)
        check(
            firstArmed && otherArmed && Self.transitions(of: engine).coverActive(on: other.id),
            "the landing is scoped to the publishing monitor"
        )
    }

    mutating func capsSettleLandsTheCoverBeforePublishing() {
        let monitor = MonitorInfo(
            id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let other = MonitorInfo(
            id: 902, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800)
        )
        let engine = Self.coverEngineFixture(monitors: [monitor, other])
        defer {
            engine.stopTransitions()
            Self.transitions(of: engine).cancel(on: nil, except: [])
            SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false }
        }
        for id: WindowId in [11, 12] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id, pid: 112,
                    ownerName: "caps-settle", title: "w\(id)",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let policy = LayoutPolicy(visibleColumns: 2)
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(11), nil, policy: policy)
        Model.insert(&workspace.state, WindowId(12), nil, policy: policy)
        engine.focusedWindowID = WindowId(11)

        let transitions = Self.transitions(of: engine)
        let writeLock = NSLock()
        var writes: [(id: WindowId, frame: Box, covered: Bool)] = []
        SelfTest.scriptedWriter(of: engine).frames = { _ in [:] }
        SelfTest.scriptedWriter(of: engine).write = { _, record, frame in
            let id = record.windowID
            writeLock.lock()
            writes.append((id, frame, transitions.coverActive(on: monitor.id)))
            writeLock.unlock()
            return true
        }
        engine.relayout(monitor: monitor, animated: false)
        ApplicationLane.of(pid: 112).sync {}

        func cover() {
            _ = Self.transitions(of: engine).cover(
                monitor: monitor,
                viewport: monitor.workArea,
                entries: [
                    TransitionEntry(
                        id: WindowId(12),
                        from: Box(x: 500, y: 0, width: 490, height: 800),
                        to: Box(x: 500, y: 0, width: 490, height: 800)
                    )
                ],
                operation: FixtureTransitionOperation(),
                reveal: {},
                settled: {}
            )
        }

        engine.setOverlayRetreat(on: true, monitorID: monitor.id)
        check(workspace.overlayRetreat, "caps settle fixture: the retreat is armed")
        let retreatBoxes = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        cover()
        check(
            Self.transitions(of: engine).coverActive(on: monitor.id),
            "caps settle fixture: the switch's cover is live"
        )
        engine.setOverlayRetreat(on: true, monitorID: monitor.id)
        check(
            !Self.transitions(of: engine).coverActive(on: monitor.id),
            "the caps settlement lands the monitor's cover before it publishes"
        )

        engine.setOverlayRetreat(on: false, monitorID: monitor.id)
        ApplicationLane.of(pid: 112).sync {}
        Self.transitions(of: engine).cancel(on: nil, except: [])
        cover()
        writeLock.lock()
        writes.removeAll()
        writeLock.unlock()
        engine.setOverlayRetreat(on: true, monitorID: monitor.id)
        ApplicationLane.of(pid: 112).sync {}
        writeLock.lock()
        let covered = writes.filter(\.covered)
        let tiled = writes.filter { $0.id == 11 || $0.id == 12 }
        writeLock.unlock()
        check(
            covered.isEmpty,
            "no real frame write reaches the kernel under a presenting cover "
                + "(wrote \(covered.map { "\($0.id)" }))"
        )
        check(
            Set(tiled.map(\.id)) == [WindowId(11), WindowId(12)]
                && tiled.allSatisfy { retreatBoxes[$0.id] == $0.frame },
            "the settlement publishes its retreat frames after the cover closes"
        )

        engine.setOverlayRetreat(on: false, monitorID: monitor.id)
        Self.transitions(of: engine).cancel(on: nil, except: [])
        cover()
        let otherArmed = Self.transitions(of: engine).cover(
            monitor: other,
            viewport: other.workArea,
            entries: [
                TransitionEntry(
                    id: WindowId(21),
                    from: Box(x: 100_500, y: 0, width: 490, height: 800),
                    to: Box(x: 100_500, y: 0, width: 490, height: 800)
                )
            ],
            operation: FixtureTransitionOperation(),
            reveal: {},
            settled: {}
        )
        engine.setOverlayRetreat(on: true, monitorID: monitor.id)
        check(
            otherArmed && Self.transitions(of: engine).coverActive(on: other.id),
            "a caps settlement on one display leaves another display's switch cover alone"
        )

        engine.setOverlayRetreat(on: false, monitorID: monitor.id)
        Self.transitions(of: engine).cancel(on: nil, except: [])
        engine.setOverlayRetreat(on: true, monitorID: monitor.id)
        check(
            workspace.overlayRetreat
                && [WindowId(11), WindowId(12)].allSatisfy { engine.lastApplied[$0] == retreatBoxes[$0] },
            "a settlement with no cover publishes the retreat frames"
        )
    }

    mutating func chordDuringSlideKeepsThePublishedBoxes() {
        let monitor = MonitorInfo(
            id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.innerGap = 5
        config.outerGap = 10
        config.animationDurationMs = 400
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        defer {
            engine.stopTransitions()
            Self.transitions(of: engine).cancel(on: nil, except: [])
            engine.focusController.cancelPendingFocus()
        }
        for id: WindowId in [11, 12, 13] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id, pid: 113,
                    ownerName: "cover-chord", title: "w\(id)",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        _ = engine.store.ensureWorkspace(id: 25, for: monitor.id)
        _ = engine.store.ensureWorkspace(id: 30, for: monitor.id)
        let policy = LayoutPolicy(visibleColumns: 2)
        let first = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&first.state, WindowId(11), nil, policy: policy)
        Model.insert(&engine.store.workspace(id: 2, for: monitor.id)!.state, WindowId(12), nil, policy: policy)
        Model.insert(&engine.store.workspace(id: 30, for: monitor.id)!.state, WindowId(13), nil, policy: policy)

        _ = engine.switchWorkspace(monitorID: monitor.id, toIndex: 3)
        check(
            Self.transitions(of: engine).coverActive(on: monitor.id),
            "cover fixture: the switch left a live proxy cover"
        )

        _ = engine.setColumns(.count(3), monitorID: monitor.id)
        check(
            engine.store.workspaceIDs(for: monitor.id) == [1, 2, 30]
                && engine.store.activeWorkspaceIndex(for: monitor.id) == 2,
            "landing fixture: the prune removed the empty workspace and shifted the active index"
        )
        let written = engine.lastApplied[WindowId(13)]
        check(
            written != nil && engine.lastLayoutBoxes[WindowId(13)] == written,
            "a publication that lands a cover publishes the box it wrote"
        )
    }

    mutating func nativeSpaceChangeDropsTheCoverBeforeParking() {
        let monitor = MonitorInfo(
            id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.coverEngineFixture(monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        defer {
            engine.stopTransitions()
            Self.transitions(of: engine).cancel(on: nil, except: [])
        }
        for id: WindowId in [11, 12] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id, pid: 112,
                    ownerName: "native-space", title: "w\(id)",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let policy = LayoutPolicy(visibleColumns: 2)
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(11), nil, policy: policy)
        engine.focusedWindowID = WindowId(11)
        engine.relayout(monitor: monitor, animated: false)

        engine.commitSpaceChange(to: 8, on: monitor.id)
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        let incoming = engine.store.workspace(id: 2, for: monitor.id)!
        Model.insert(&incoming.state, WindowId(12), nil, policy: policy)
        engine.relayout(monitor: monitor, animated: false)
        engine.commitSpaceChange(to: 7, on: monitor.id)

        var landed = false
        var realFramesRan = false
        let armed = Self.transitions(of: engine).cover(
            monitor: monitor,
            viewport: monitor.workArea,
            entries: [
                TransitionEntry(
                    id: WindowId(11),
                    from: Box(x: 500, y: 0, width: 490, height: 800),
                    to: Box(x: 500, y: 0, width: 490, height: 800)
                )
            ],
            operation: FixtureTransitionOperation(),
            reveal: { realFramesRan = true },
            settled: { landed = true }
        )
        check(
            armed && Self.transitions(of: engine).coverActive(on: monitor.id),
            "cover fixture: a proxy cover is live"
        )

        engine.deferred.parks = [(monitor.id, workspaceID: 2)]
        engine.commitSpaceChange(to: 8, on: monitor.id)
        check(
            !landed && !realFramesRan,
            "the native-Space change drops the monitor's cover instead of landing it"
        )
        let park = engine.catalog.records[WindowId(12)]
            .map { engine.parkFrame(for: $0, monitor: monitor) }
        check(
            park != nil && engine.lastApplied[WindowId(12)] != park,
            "the native-Space change writes no park frame for the workspace it hibernates"
        )
    }

    mutating func spaceSnapshotDropsTheCoverBeforeParking() {
        let monitor = MonitorInfo(
            id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.coverEngineFixture(monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        defer {
            engine.stopTransitions()
            Self.transitions(of: engine).cancel(on: nil, except: [])
        }
        for id: WindowId in [11, 12] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id, pid: 112,
                    ownerName: "native-space", title: "w\(id)",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let policy = LayoutPolicy(visibleColumns: 2)
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(11), nil, policy: policy)
        engine.focusedWindowID = WindowId(11)
        engine.relayout(monitor: monitor, animated: false)

        engine.commitSpaceChange(to: 8, on: monitor.id)
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        let incoming = engine.store.workspace(id: 2, for: monitor.id)!
        Model.insert(&incoming.state, WindowId(12), nil, policy: policy)
        engine.relayout(monitor: monitor, animated: false)
        engine.commitSpaceChange(to: 7, on: monitor.id)

        var landed = false
        var realFramesRan = false
        let armed = Self.transitions(of: engine).cover(
            monitor: monitor,
            viewport: monitor.workArea,
            entries: [
                TransitionEntry(
                    id: WindowId(11),
                    from: Box(x: 500, y: 0, width: 490, height: 800),
                    to: Box(x: 500, y: 0, width: 490, height: 800)
                )
            ],
            operation: FixtureTransitionOperation(),
            reveal: { realFramesRan = true },
            settled: { landed = true }
        )
        check(
            armed && Self.transitions(of: engine).coverActive(on: monitor.id),
            "cover fixture: a proxy cover is live"
        )

        engine.deferred.parks = [(monitor.id, workspaceID: 2)]
        engine.commitSpaceSnapshot(
            .init(
                displays: [monitor.id: .init(id: 8, isUserSpace: true)],
                focusedSpace: 8, separateSpaces: true
            )
        )
        check(
            !landed && !realFramesRan,
            "the space-monitor entry drops the monitor's cover instead of landing it"
        )
        let park = engine.catalog.records[WindowId(12)]
            .map { engine.parkFrame(for: $0, monitor: monitor) }
        check(
            park != nil && engine.lastApplied[WindowId(12)] != park,
            "the space-monitor entry writes no park frame for the workspace it hibernates"
        )
    }

    mutating func deferredAdoptionRespectsSpaceMembership() {
        let monitor = MonitorInfo(
            id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let foreign = Self.lifecycleRecord(991_071, frame: Box(x: 100, y: 100, width: 400, height: 400), space: 8)
        foreign.offScreen = true
        engine.catalog.register(foreign)
        engine.deferred.adoptions = [foreign.windowID]
        let cover = engine.beginTransition(kind: .cover, on: monitor.id) { _ in
            engine.coverEnded(focusMonitor: monitor.id, focusRequest: nil)
        }
        engine.transitionSettled(cover, cancelled: false)
        check(engine.assignment(of: foreign.windowID) == nil, "publication settle rechecks native Space membership before adopting a queued window")
        check(engine.catalog.records[foreign.windowID] != nil, "rejected deferred adoption retains the foreign window's catalog record")
    }

    mutating func snapshotSurvivesOutOfModelFocus() {
        let monitor = MonitorInfo(
            id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[991_081]], focused: 991_081)
        let overlay = Self.lifecycleRecord(991_082, frame: Box(x: 100, y: 100, width: 400, height: 400), classification: .floatingTracked)
        engine.catalog.register(overlay)
        engine.catalog.claimFloating(overlay.windowID, owner: "overlay")
        engine.acknowledgeFocusReport(overlay.windowID, acknowledgeWorkspace: true, reveal: false)
        check(engine.focusedWindowID == overlay.windowID, "fixture acknowledges caps overlay focus outside the workspace model")
        var snapshot = engine.snapshotForPersistence()
        check(snapshot.focusedWindowID == nil, "caps overlay focus does not enter the persisted membership graph")
        check(StatePersistence.isValid(snapshot), "caps overlay focus cannot poison the entire saved layout")

        engine.focusedWindowID = 991_081
        snapshot = engine.snapshotForPersistence()
        check(snapshot.focusedWindowID == 991_081, "ordinary tiled focus remains persisted")
        let floating = Self.lifecycleRecord(991_083, frame: overlay.frame, classification: .floatingTracked)
        engine.catalog.register(floating)
        workspace.floating[floating.windowID] = floating.frame
        engine.focusedWindowID = floating.windowID
        snapshot = engine.snapshotForPersistence()
        check(snapshot.focusedWindowID == floating.windowID && StatePersistence.isValid(snapshot), "ordinary floating focus remains persisted")
    }
}

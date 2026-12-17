import AppKit
import Foundation
import WmCore
import WmKernel
import WmRuntime

extension SelfTest {
    public static func isolatedDisplay(_ id: MonitorId, x: Double) -> MonitorInfo {
        MonitorInfo(id: id, workArea: Box(x: x, y: 0, width: 1000, height: 800),
                    frame: Box(x: x, y: 0, width: 1000, height: 800))
    }

    public static func isolatedRecord(_ id: WindowId, on monitor: MonitorInfo, space: Int,
                               classification: WindowClass = .tiled, pid: pid_t = 993_001,
                               createdAt: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> WindowRecord {
        let record = WindowRecord(windowID: id, pid: pid,
                                  ownerName: "Display fixture", title: "", classification: classification,
                                  frame: Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 400),
                                  createdAt: createdAt)
        record.spaceID = space
        record.offScreen = true
        return record
    }

    /// A window as a suite describes it, before the kernel has seen it.
    public static func record(
        windowID: WindowId, pid: pid_t, ownerName: String, title: String,
        classification: WindowClass, frame: Box
    ) -> WindowRecord {
        WindowRecord(
            windowID: windowID, pid: pid, ownerName: ownerName,
            title: title, classification: classification, frame: frame)
    }

    /// A new window as the daemon's first sight of one hands it to the kernel.
    public static func draft(
        windowID: WindowId, pid: pid_t, ownerName: String, title: String?,
        classification: WindowClass, frame: Box
    ) -> NewWindowDraft {
        NewWindowDraft(
            windowID: windowID, pid: pid, ownerName: ownerName,
            title: title, classification: classification, frame: frame)
    }

    /// Changes what a suite said of a recorded window: its frame, whether it is on screen, how it
    /// tiles, or its title. An argument left out keeps its value.
    public static func update(
        _ record: WindowRecord, frame: Box? = nil, offScreen: Bool? = nil, tilingMode: TilingMode? = nil,
        title: String? = nil
    ) {
        if let frame { record.frame = frame }
        if let offScreen { record.offScreen = offScreen }
        if let tilingMode { record.tilingMode = tilingMode }
        if let title { record.title = title }
    }

    /// Moves a recorded window to the Space that holds it; nil for none.
    public static func update(_ record: WindowRecord, space: Int?) {
        record.spaceID = space
    }

    /// Tiles `windows` in a workspace's columns, as the layout a suite starts from.
    public static func tile(_ windows: [WindowId], in workspace: Workspace, policy: LayoutPolicy) {
        for window in windows { Model.insert(&workspace.state, window, nil, policy: policy) }
    }

    /// Stacks `window` under the windows of one column of a workspace.
    public static func stack(_ window: WindowId, inColumn index: Int, of workspace: Workspace) {
        workspace.state.columns[index].append(window)
    }

    /// Puts a workspace back into the state a suite recorded before it moved on.
    public static func restore(_ state: WorkspaceState, to workspace: Workspace) {
        workspace.state = state
    }

    public static let fixtureWindowList: (Set<WindowId>) -> [CGWindowSnapshot]? = { known in
        known.map {
            CGWindowSnapshot(
                id: $0, pid: -1, layer: 0, ownerName: nil, bounds: nil, onScreen: true
            )
        }
    }

    /// An engine that answers from the kit's tables: it reads nothing of the session, and a suite
    /// writes what its test is about through `Self.scriptedPlatform(of:)`.
    static func isolatedEngine(config: Config, monitors: [MonitorInfo]? = nil,
                               clock: @escaping () -> CFAbsoluteTime = CFAbsoluteTimeGetCurrent,
                               uptime: @escaping () -> TimeInterval = { 0 },
                               windowList: @escaping (Set<WindowId>) -> [CGWindowSnapshot]?
                                   = Self.fixtureWindowList,
                               deadlines: DeadlineScheduler = .never,
                               laneClock: LaneClock = .lane,
                               pictures: any PicturePort = ScriptedPictures(),
                               watch: any WindowWatch = ScriptedWatch()) -> Engine {
        let platform = ScriptedPlatform()
        platform.monitorList = monitors ?? [isolatedDisplay(901, x: 100_000)]
        let engine = Engine(
            ports: KernelPorts(
                platform: platform, writer: ScriptedWriter(), pictures: pictures, watch: watch),
            config: config,
            clock: clock, uptime: uptime, deadlines: deadlines, laneClock: laneClock
        )
        platform.listKnownWindows(through: windowList)
        if config.animationDurationMs > 0 {
            engine.transitionExtension = ScriptedTransitions()
        }
        return engine
    }

    /// A daemon delegate whose engine answers from the kit's tables, as `isolatedEngine` does.
    static func isolatedDaemon(
        load: ConfigLoad, configPath: String,
        plugins: [(name: String, daemon: (any WmPlugin.Type)?, bar: (any BarPlugin.Type)?)] = [],
        monitors: [MonitorInfo]? = nil
    ) -> DaemonDelegate {
        let platform = ScriptedPlatform()
        platform.monitorList = monitors ?? [isolatedDisplay(901, x: 100_000)]
        let delegate = DaemonDelegate(
            load: load, configPath: configPath, plugins: plugins,
            ports: KernelPorts(
                platform: platform, writer: ScriptedWriter(), pictures: ScriptedPictures(),
                watch: ScriptedWatch()),
            monitors: platform.monitorList)
        platform.listKnownWindows(through: fixtureWindowList)
        return delegate
    }

    /// A fixture engine whose deadlines the test fires by hand, the region owner's timers
    /// included: nothing in it waits for time to pass.
    static func timedFixture(
        monitors: [MonitorInfo], config: Config = Config(),
        windowList: @escaping (Set<WindowId>) -> [CGWindowSnapshot]? = Self.fixtureWindowList,
        laneClock: LaneClock = .lane
    ) -> (engine: Engine, deadlines: RecordingDeadlines) {
        let deadlines = RecordingDeadlines()
        let engine = Self.isolatedEngine(
            config: config, monitors: monitors, windowList: windowList, deadlines: deadlines.scheduler,
            laneClock: laneClock
        )
        engine.stateWriter = StateWriter { _ in true }
        return (engine, deadlines)
    }

    mutating func selfTestEngineIgnoresTheSessionPointer() {
        let engine = Self.isolatedEngine(config: Config())
        check(engine.pointerLocation() == nil, "a self-test engine does not read the session's pointer")
    }

    static func engineFixture(monitors: [MonitorInfo], config: Config = Config(),
                              clock: @escaping () -> CFAbsoluteTime = CFAbsoluteTimeGetCurrent,
                              windowList: @escaping (Set<WindowId>) -> [CGWindowSnapshot]?
                                  = Self.fixtureWindowList,
                              laneClock: LaneClock = .lane) -> Engine {
        let engine = Self.isolatedEngine(
            config: config, monitors: monitors, clock: clock, windowList: windowList, laneClock: laneClock
        )
        engine.stateWriter = StateWriter { _ in true }
        return engine
    }

    mutating func nativeSwitchPreservesQueuedNeighbourFocus() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        Self.scriptedPlatform(of: engine).runningApplication = { _ in true }
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        let record = Self.isolatedRecord(993_710, on: b, space: 8)
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: b.id)!.state.columns = [[record.windowID]]
        let lane = ApplicationLane.of(pid: record.pid)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        lane.async { entered.signal(); release.wait() }
        check(entered.wait(timeout: .now() + 2) == .success, "queued neighbour-focus fixture owns the app lane")
        var applied = false
        let controller = engine.focusController
        Self.scriptedWriter(of: engine).focus = { _, _ in applied = true }
        controller.focusAsync(record, raise: false)
        controller.hopQueue.sync {}
        engine.commitSpaceChange(to: 9, on: a.id)
        release.signal()
        lane.sync {}
        check(applied, "switching A cannot cancel B focus already waiting on the same app lane")
        engine.focusController.cancelPendingFocus()
    }

    mutating func suspendedReconfigurationRetainsItsProjection() {
        let uuid = "00000000-0000-0000-0000-000000000001"
        let a = MonitorInfo(id: 901, workArea: Box(x: 100_000, width: 1000, height: 800),
                            frame: Box(x: 100_000, width: 1000, height: 800), uuid: uuid)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        let tiled = Self.isolatedRecord(993_620, on: a, space: 7)
        let floating = Self.isolatedRecord(993_621, on: a, space: 7)
        floating.tilingMode = .userFloating
        for record in [tiled, floating] { engine.catalog.register(record) }
        let source = engine.store.activeWorkspace(for: a.id)!
        source.state = WorkspaceState(columns: [[tiled.windowID]], focused: tiled.windowID)
        source.floating[floating.windowID] = floating.frame
        engine.focusedWindowID = tiled.windowID
        Self.scriptedPlatform(of: engine).spaces = { _ in .init(displays: [a.id: .init(id: 9, isUserSpace: true),
            b.id: .init(id: 8, isUserSpace: true)], focusedSpace: 7, separateSpaces: true) }
        engine.sessionSpaceDidChange()
        let moved = MonitorInfo(id: 903, workArea: Box(x: 100_050, width: 950, height: 800),
                               frame: Box(x: 100_050, width: 950, height: 800), uuid: uuid)
        _ = engine.updateDisplayContexts(to: [moved, b])
        check(engine.store.activeWorkspace(for: moved.id) === source
              && source.state.columns == [[tiled.windowID]] && source.floating.count == 1
              && engine.focusedWindowID == tiled.windowID,
              "reconfiguration must not prune a retained projection merely because publication is suspended")
        check(source.floating[floating.windowID]?.x == floating.frame.x + 50,
              "UUID remapping translates saved floating coordinates with the physical display")
        check(engine.suspendedDisplays.contains(moved.id) && !engine.canPublish(tiled, to: moved.id),
              "retaining suspended models does not grant frame publication authority")
    }

    mutating func reconnectedDisplayDoesNotRetireUnchangedNeighbour() {
        let uuidA = "00000000-0000-0000-0000-000000000001"
        let uuidB = "00000000-0000-0000-0000-000000000002"
        let a = MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
                            frame: Box(x: 100_000, y: 0, width: 1000, height: 800), uuid: uuidA)
        let b = MonitorInfo(id: 902, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800),
                            frame: Box(x: 101_000, y: 0, width: 1000, height: 800), uuid: uuidB)
        var config = Config()
        config.animationDurationMs = 10_000
        let engine = Self.isolatedEngine(config: config, monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        let neighbour = engine.store.activeWorkspace(for: b.id)!
        let record = Self.isolatedRecord(993_510, on: b, space: 8)
        engine.catalog.register(record)
        neighbour.state = WorkspaceState(columns: [[record.windowID]], viewport: 123)
        engine.commitSpaceChange(to: 9, on: a.id)
        let sleeping = engine.store.activeWorkspace(for: a.id)!
        engine.commitSpaceChange(to: 7, on: a.id)
        let publication = Self.holdTransition([record.windowID], on: b.id, in: engine)
        let epoch = engine.contextEpoch(on: b.id)
        let movedA = MonitorInfo(id: 903, workArea: a.workArea, frame: a.frame, uuid: uuidA)
        let affected = engine.updateDisplayContexts(to: [movedA, b])
        check(affected == [movedA.id], "display reconfiguration affects only changed display identities/geometry")
        check(engine.isCurrent(epoch) && engine.slideInFlight(on: b.id),
              "A reconnect preserves B epoch and in-flight animation")
        check(engine.transitionSettled(publication, cancelled: false) == .commit,
              "A reconnect preserves B completion authority")
        check(engine.store.activeWorkspace(for: b.id) === neighbour && neighbour.state.viewport == 123,
              "A reconnect preserves B model and viewport")
        check(engine.spaceOfDisplay == [movedA.id: 7, b.id: 8], "UUID reconnect remaps native ownership without guessing")
        check(engine.spaceContexts.values.contains { $0.workspaces.workspaces.contains { $0 === sleeping } },
              "geometry/runtime-id change retains other native contexts on the same physical display")
        engine.stopTransitions()
    }

    mutating func persistedProjectionRequiresItsDisplayAndNativeSpace() {
        let uuid = "00000000-0000-0000-0000-000000000001"
        let a = MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
                            frame: Box(x: 100_000, y: 0, width: 1000, height: 800), uuid: uuid)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        Self.scriptedPlatform(of: engine).session = "fixture-window-server-lifetime"
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7]
        let saved = engine.snapshotForPersistence().monitors[0]
        check(saved.displayUUID == uuid && saved.nativeSpaceID == 7,
              "visible projection persists its physical display and native Space owner")
        var identified = saved
        identified.displayUUID = uuid
        identified.nativeSpaceID = 7
        identified.monitorID = 999
        check(engine.restorationMonitor(for: identified)?.id == a.id,
              "restore resolves display UUID rather than a stale runtime id")
        if let data = try? JSONEncoder().encode(identified),
            var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            json["windowServerSession"] = "different-window-server-lifetime"
            if let changed = try? JSONSerialization.data(withJSONObject: json),
                let foreign = try? JSONDecoder().decode(StatePersistence.MonitorSnapshot.self, from: changed) {
                check(engine.restorationMonitor(for: foreign) == nil,
                      "runtime native Space id cannot authorize restore across WindowServer lifetimes")
            } else { check(false, "WindowServer lifetime fixture decodes") }
        } else { check(false, "WindowServer lifetime fixture encodes") }
        identified.monitorID = a.id
        identified.nativeSpaceID = 8
        check(engine.restorationMonitor(for: identified) == nil,
              "restore rejects a projection saved on another native Space")
        identified.nativeSpaceID = 7
        identified.displayUUID = "00000000-0000-0000-0000-000000000002"
        check(engine.restorationMonitor(for: identified) == nil,
              "recycled runtime id cannot restore another physical display's model")
        var ownerless = saved
        ownerless.displayUUID = nil
        ownerless.nativeSpaceID = nil
        check(engine.restorationMonitor(for: ownerless) == nil,
              "legacy ownerless projection cannot attach to a known native Space")
        engine.activeSpaceID = nil
        engine.spaceOfDisplay = [:]
        check(engine.restorationMonitor(for: ownerless)?.id == a.id,
              "ownerless legacy projection keeps the no-Space single-context fallback")
    }

    mutating func neighbourAnimationDoesNotDeferWindowAdmission() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        for classification in [WindowClass.tiled, .floatingTracked] {
            var config = Config()
            config.animationDurationMs = 10_000
            let engine = Self.isolatedEngine(config: config, monitors: [a, b])
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [a.id: 7, b.id: 8]
            let moving = Self.isolatedRecord(993_410, on: a, space: 7)
            let created = Self.isolatedRecord(993_420, on: b, space: 8, classification: classification)
            for record in [moving, created] { engine.catalog.register(record) }
            engine.store.activeWorkspace(for: a.id)!.state.columns = [[moving.windowID]]
            Self.holdTransition([moving.windowID], on: a.id, in: engine)
            engine.adoptCreatedWindow(created)
            check(engine.assignment(of: created.windowID)?.monitor == b.id,
                  "B newcomer is admitted while only A animates (\(classification))")
            check(engine.slideInFlight(on: a.id), "B admission cannot supersede A motion")
            engine.stopTransitions()
        }
    }

    mutating func unchangedFocusedMarkerStillObservesOtherDisplaySwitch() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        let unchanged = engine.store.activeWorkspace(for: a.id)!
        let retired = engine.store.activeWorkspace(for: b.id)!
        engine.store.ensureWorkspace(id: 9, for: b.id)
        Self.scriptedPlatform(of: engine).spaces = { _ in SpaceSight.Snapshot(displays: [
            a.id: .init(id: 7, isUserSpace: true), b.id: .init(id: 10, isUserSpace: true)
        ], focusedSpace: 7, separateSpaces: true) }
        engine.sessionSpaceDidChange()
        engine.spaceChangeConfirmTimer?.fire()
        check(engine.spaceOfDisplay == [a.id: 7, b.id: 10],
              "notification observes B switch even when the focused marker stays at A/7")
        check(engine.store.activeWorkspace(for: a.id) === unchanged,
              "snapshot routing leaves unchanged A context installed")
        check(engine.store.activeWorkspace(for: b.id) !== retired && engine.store.workspaceIDs(for: b.id) == [1],
              "snapshot routing hibernates only changed B context")
        engine.spaceChangeConfirmTimer?.invalidate()
    }

    mutating func displaySwitchPreservesNeighbourWork() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        for native in [true, false] {
            var config = Config()
            config.animationDurationMs = 100
            let engine = Self.isolatedEngine(config: config, monitors: [a, b])
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [a.id: 7, b.id: 8]
            let record = Self.isolatedRecord(993_120, on: b, space: 8)
            engine.catalog.register(record)
            let neighbour = engine.store.activeWorkspace(for: b.id)!
            neighbour.state = WorkspaceState(columns: [[record.windowID]])
            engine.store.ensureWorkspace(id: 7, for: b.id)
            let publication = Self.holdTransition([record.windowID], on: b.id, in: engine)
            if native { engine.commitSpaceChange(to: 9, on: a.id) }
            else { engine.switchToWorkspace(target: .id(2), monitorID: a.id, forceInstant: true) }
            check(engine.slideInFlight, "switching A preserves B animation (native=\(native))")
            check(engine.transitionSettled(publication, cancelled: false) == .commit,
                  "switching A preserves B publication completion")
            check(engine.store.activeWorkspace(for: b.id) === neighbour && engine.store.workspaceIDs(for: b.id) == [1, 7],
                  "switching A does not prune or replace B workspace list")
            engine.stopTransitions()
        }
    }

    mutating func interleavedDisplayPansPublishIndependently() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        var now: CFAbsoluteTime = 100
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b], clock: { now })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        for (monitor, space, base) in [(a, 7, WindowId(993_200)), (b, 8, WindowId(993_300))] {
            var columns: [[WindowId]] = []
            for offset in WindowId(0)..<8 {
                let record = Self.isolatedRecord(base + offset, on: monitor, space: space)
                engine.catalog.register(record)
                columns.append([record.windowID])
            }
            engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: columns)
            engine.relayout(monitor: monitor, animated: false)
        }
        engine.pan(monitorID: b.id, direction: 1)
        now += 0.001
        engine.pan(monitorID: b.id, direction: 1)
        let held = engine.resolveTargetBoxes(monitor: b, workspaceIndex: 0)
        let timer = engine.work(on: b.id).pan.timer
        check(timer?.isValid == true, "fixture has a held trailing pan")
        now += 0.001
        engine.pan(monitorID: a.id, direction: 1)
        check(timer?.isValid == true, "pan on A preserves B's trailing publication")
        timer?.fire()
        check(engine.lastLayoutBoxes.filter { $0.key >= 993_300 } == held,
              "B's held model state is published even after an A pan")
        for work in engine.displayWork.values { work.pan.cancel() }
        engine.focusController.cancelPendingFocus()
    }

    mutating func overviewMoveValidatesNativeSpace() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        for floating in [false, true] {
            let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [a.id: 7, b.id: 8]
            engine.suspendedDisplays = [b.id]
            let record = Self.isolatedRecord(993_110, on: a, space: 7)
            if floating { record.tilingMode = .userFloating }
            engine.catalog.register(record)
            let source = engine.store.activeWorkspace(for: a.id)!
            let destination = engine.store.activeWorkspace(for: b.id)!
            if floating { source.floating[record.windowID] = record.frame }
            else { source.state = WorkspaceState(columns: [[record.windowID]], focused: record.windowID) }
            engine.relayout(monitor: a, animated: false)
            let before = source.state
            let beforeFloating = source.floating
            engine.focusedWindowID = record.windowID
            check(!engine.overviewDrop(id: record.windowID, into: Self.workspaceAddress(engine, b.id, 0),
                                       contentPoint: Point(x: 100, y: 100)),
                  "overview rejects an unavailable destination before moving a window (floating=\(floating))")
            check(source.state == before && source.floating == beforeFloating
                  && destination.state.columns.isEmpty && destination.floating.isEmpty
                  && engine.focusedWindowID == record.windowID && record.spaceID == 7,
                  "rejected overview move preserves both contexts, focus and native membership")
            engine.suspendedDisplays = []
            engine.spaceOfDisplay[b.id] = 7
            if !floating {
                engine.transitionExtension = ScriptedTransitions()
                Self.holdTransition([record.windowID], on: a.id, in: engine)
            }
            check(engine.overviewDrop(id: record.windowID, into: Self.workspaceAddress(engine, b.id, 0),
                                      contentPoint: Point(x: 100, y: 100)),
                  "overview permits a same-native-Space display move")
            check(engine.assignment(of: record.windowID)?.monitor == b.id
                  && source.state.columns.isEmpty && source.floating.isEmpty,
                  "accepted overview move has one destination owner")
            check(floating || Self.transitions(of: engine).cancellations(on: a.id).last == [record.windowID],
                  "overview ownership transfer excepts the moving window from the cancel that lands its source's motion")
            if !floating {
                engine.relayout(monitor: a, animated: false)
                check(engine.lastLayoutBoxes[record.windowID] != nil,
                      "publishing the old source cannot erase the moved window's B target")
            }
        }
    }

    mutating func floatingWorkspaceMovePreservesPlacement() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let modes: [(WindowClass, TilingMode)] = [
            (.tiled, .userFloating), (.tiled, .writeFailureFloating), (.floatingTracked, .tiled),
        ]
        for (classification, mode) in modes {
            for follow in [false, true] {
                let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
                engine.activeSpaceID = 7
                engine.spaceOfDisplay = [a.id: 7, b.id: 8]
                engine.store.selectWorkspace(id: 9, for: a.id)
                let source = engine.store.activeWorkspace(for: a.id)!
                let neighbour = engine.store.activeWorkspace(for: b.id)!
                let moved = Self.isolatedRecord(993_120, on: a, space: 7, classification: classification)
                let stayed = Self.isolatedRecord(993_121, on: a, space: 7)
                moved.tilingMode = mode
                engine.catalog.register(moved)
                engine.catalog.register(stayed)
                let saved = Box(x: a.frame.x + 150, y: 120, width: 350, height: 300)
                source.floating[moved.windowID] = saved
                engine.lastApplied[moved.windowID] = saved
                source.state = WorkspaceState(columns: [[stayed.windowID]], focused: moved.windowID)
                engine.focusedWindowID = moved.windowID

                engine.moveNodeToWorkspace(target: .id(3), follow: follow)

                let destination = engine.store.workspaces(for: a.id).first { $0.id == 3 }
                let scenario = "\(classification)/\(mode), follow=\(follow)"
                check(destination?.floating[moved.windowID] == saved && source.floating.isEmpty,
                      "floating workspace move transfers the saved frame (\(scenario))")
                check(destination?.state.columns.isEmpty == true && source.state.columns == [[stayed.windowID]]
                      && moved.tilingMode == mode && !moved.isTiled,
                      "floating workspace move never inserts a tile or changes its disposition (\(scenario))")
                check(engine.store.activeWorkspace(for: a.id)?.id == (follow ? 3 : 9),
                      "floating workspace move follows only when requested (\(scenario))")
                check(engine.focusedWindowID == (follow ? moved.windowID : stayed.windowID)
                      && source.state.focused == stayed.windowID,
                      "floating workspace move repairs source focus and never refocuses the parked window (\(scenario))")
                check(engine.store.activeWorkspace(for: b.id) === neighbour && neighbour.state.columns.isEmpty
                      && neighbour.floating.isEmpty && moved.spaceID == 7,
                      "floating workspace move leaves the neighbouring display and native membership intact")
                check(StatePersistence.isValid(engine.snapshotForPersistence()),
                      "floating workspace move leaves a restorable snapshot (\(scenario))")
                engine.focusController.cancelPendingFocus()
            }
        }
    }

    mutating func workspaceMoveRepairsFloatingFocusAnchors() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        for movedIsFloating in [false, true] {
            for follow in [false, true] {
                let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
                engine.activeSpaceID = 7
                engine.spaceOfDisplay = [monitor.id: 7]
                engine.store.selectWorkspace(id: 9, for: monitor.id)
                let source = engine.store.activeWorkspace(for: monitor.id)!
                let destination = engine.store.ensureWorkspace(id: 3, for: monitor.id)!
                let moved = Self.isolatedRecord(993_140, on: monitor, space: 7)
                let stayed = Self.isolatedRecord(993_141, on: monitor, space: 7, classification: .floatingTracked)
                let previous = Self.isolatedRecord(993_142, on: monitor, space: 7)
                for record in [moved, stayed, previous] { engine.catalog.register(record) }
                source.floating[stayed.windowID] = stayed.frame
                if movedIsFloating {
                    moved.tilingMode = .userFloating
                    source.floating[moved.windowID] = moved.frame
                } else {
                    source.state.columns = [[moved.windowID]]
                }
                source.state.focused = moved.windowID
                destination.state = WorkspaceState(columns: [[previous.windowID]], focused: previous.windowID)
                engine.focusedWindowID = moved.windowID

                engine.moveNodeToWorkspace(target: .id(3), follow: follow)

                check(source.state.focused == stayed.windowID && source.state.columns.isEmpty,
                      "moving the focus leaves a floating-only source with its own focus anchor")
                check(engine.focusedWindowID == (follow ? moved.windowID : stayed.windowID),
                      "workspace move follows the moved window, not an older destination anchor, or focuses the remaining float")
                check(destination.state.focused == (follow ? moved.windowID : previous.windowID),
                      "non-follow move preserves destination focus; follow selects the moved window")
                check(StatePersistence.isValid(engine.snapshotForPersistence()),
                      "floating-only source and existing destination retain valid persisted focus")
                engine.focusController.cancelPendingFocus()
            }
        }
    }

    mutating func emptyActiveWorkspaceReleasesParkedFocus() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let moved = Self.isolatedRecord(993_180, on: monitor, space: 7)
        moved.offScreen = false
        engine.catalog.register(moved)
        let source = engine.store.ensureWorkspace(id: 2, for: monitor.id)!
        engine.store.ensureWorkspace(id: 3, for: monitor.id)
        source.state = WorkspaceState(columns: [[moved.windowID]], focused: moved.windowID)
        engine.focusedWindowID = moved.windowID

        engine.moveNodeToWorkspace(target: .id(3), follow: false)

        let area = engine.tilingArea(for: monitor)
        let focused = engine.focusedWindowID
        let frame = focused.flatMap { engine.lastApplied[$0] }
        check(engine.store.activeWorkspace(for: monitor.id)?.state.columns.isEmpty == true,
              "fixture: the move left the active workspace empty")
        check(engine.lastApplied[moved.windowID]?.visibleWithinWidth(of: area) == false,
              "fixture: the moved window is parked off the display")
        check(
            focused == nil,
            "an empty active workspace leaves no window holding the keyboard: focused="
                + "\(focused.map(String.init) ?? "nil") frame=\(String(describing: frame)) area=\(area)"
        )
        engine.focusController.cancelPendingFocus()
    }

    mutating func workspaceMoveUsesStableIdentity() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        for follow in [false, true] {
            let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [a.id: 7, b.id: 8]
            engine.store.selectWorkspace(id: 9, for: a.id)
            let source = engine.store.activeWorkspace(for: a.id)!
            let neighbour = engine.store.activeWorkspace(for: b.id)!
            let moved = Self.isolatedRecord(993_101, on: a, space: 7)
            let stayed = Self.isolatedRecord(993_102, on: a, space: 7)
            engine.catalog.register(moved)
            engine.catalog.register(stayed)
            source.state = WorkspaceState(columns: [[moved.windowID], [stayed.windowID]], focused: moved.windowID)
            engine.focusedWindowID = moved.windowID
            engine.transitionExtension = ScriptedTransitions()
            Self.holdTransition([moved.windowID], on: a.id, in: engine)
            engine.moveNodeToWorkspace(target: .id(3), follow: follow)
            let destination = engine.store.workspaces(for: a.id).first { $0.id == 3 }
            check(destination?.state.columns == [[moved.windowID]] && source.state.columns == [[stayed.windowID]],
                  "workspace 9 to new workspace 3 moves by identity after sorting (follow=\(follow))")
            check(engine.store.activeWorkspace(for: a.id)?.id == (follow ? 3 : 9),
                  "workspace move preserves the source or follows the destination by ID")
            check(Self.transitions(of: engine).cancellations(on: a.id).last == [moved.windowID],
                  "workspace transfer excepts the outgoing window from the cancel that lands its source's motion")
            engine.stopTransitions(on: a.id)
            check(engine.focusedWindowID == (follow ? moved.windowID : stayed.windowID),
                  "workspace move focuses the correct source/destination anchor after sorting")
            check(engine.store.activeWorkspace(for: b.id) === neighbour,
                  "workspace move does not replace another display's workspace")
            engine.focusController.cancelPendingFocus()
        }
    }
}

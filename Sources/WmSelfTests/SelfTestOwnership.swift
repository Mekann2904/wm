import AppKit
import Foundation
import WmCore
import WmDarwin
import WmKernel

/// A region extension that overrides nothing: the answers of a region nobody owns.
final class BareRegion: RegionExtension {}

extension SelfTest {
    mutating func ownershipRules() {
        let monitor = Self.isolatedDisplay(907, x: 106_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]

        let claimed = Self.isolatedRecord(994_701, on: monitor, space: 7)
        engine.catalog.register(claimed)
        engine.claimFloatingWindow(claimed.windowID, owner: "caps-overlay")
        check(engine.isOwned(claimed.windowID), "a claim holds the window")
        check(engine.userPlacementTarget(for: claimed, to: monitor) == nil,
              "a claimed window is no target for a user's drag")
        _ = engine.recoverUnassignedWindows()
        check(engine.tiledAssignment(of: claimed.windowID) == nil
            && engine.floatingAssignment(of: claimed.windowID) == nil,
            "recovery leaves a claimed window where it is")
        engine.releaseFloatingWindow(claimed.windowID, owner: "caps-overlay")
        check(!engine.isOwned(claimed.windowID)
            && engine.userPlacementTarget(for: claimed, to: monitor) != nil,
            "released, the window is a target again")
        _ = engine.recoverUnassignedWindows()
        check(engine.tiledAssignment(of: claimed.windowID) != nil,
              "released, recovery places the window")

        let docked = Self.isolatedRecord(994_702, on: monitor, space: 7)
        engine.catalog.register(docked)
        let region = Self.claimScriptedRegion(engine, 
            monitor: monitor.id, width: 250, selected: docked.windowID, windows: [docked.windowID])
        check(region != nil, "the region's owner claims for its window")
        check(engine.isOwned(docked.windowID), "the region's owner holds its window")
        check(engine.userPlacementTarget(for: docked, to: monitor) == nil,
              "a region window is no target for a user's drag")
        engine.adoptCreatedWindow(docked)
        check(engine.tiledAssignment(of: docked.windowID) == nil
            && engine.floatingAssignment(of: docked.windowID) == nil,
            "a region window is not placed as a created window")
        docked.tilingMode = .userFloating
        engine.anchorFloatingWindow(docked)
        check(engine.floatingAssignment(of: docked.windowID) == nil,
              "a region window that turned floating is not anchored")
        _ = engine.recoverUnassignedWindows()
        check(engine.tiledAssignment(of: docked.windowID) == nil
            && engine.floatingAssignment(of: docked.windowID) == nil,
            "recovery leaves a region window where it is")
        region?.windows = []
        engine.anchorFloatingWindow(docked)
        check(engine.floatingAssignment(of: docked.windowID) != nil,
              "undocked, the float is anchored")

        let stray = Self.isolatedRecord(994_703, on: monitor, space: 7)
        engine.catalog.register(stray)
        engine.store.activeWorkspace(for: monitor.id)!.state.columns = [[stray.windowID]]
        check(engine.audit().isEmpty, "a tiled window nobody claimed breaks no invariant")
        engine.claimFloatingWindow(stray.windowID, owner: "caps-overlay")
        check(engine.audit().map(\.invariant) == [.claimedOverlapsTiled],
              "a claimed window inside a layout is the one finding claimedOverlapsTiled")
        engine.releaseFloatingWindow(stray.windowID, owner: "caps-overlay")
        engine.claimFloatingWindow(WindowId(994_704), owner: "caps-overlay")
        check(engine.audit().isEmpty, "a claim on a window outside every layout is no finding")
    }
    mutating func regionOwnerRules() {
        let monitor = Self.isolatedDisplay(907, x: 106_000)
        let fixture = RegionKernelFixture(monitors: [monitor])
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [monitor.id: 7]
        let tiled = Self.isolatedRecord(994_801, on: monitor, space: 7)
        fixture.register(tiled)
        _ = fixture.recoverUnassignedWindows()
        let full = fixture.tilingArea(for: monitor).width
        check(full > 0, "fixture: the display has a tiling area")
        check(
            fixture.regionReservation == nil && fixture.region.regionStatus == nil
                && !fixture.regionHolds(tiled.windowID),
            "a kernel without a plugin owns a vacant region: no reservation, no status, no window"
        )
        check(fixture.regionIsVacant, "the vacant region answers until a plugin claims")

        let owner = ScriptedRegion()
        owner.reservation = RegionReservation(
            monitor: monitor.id, width: 150, open: true, reserves: true, maximized: false, selected: nil
        )
        guard let source = fixture.claim(owner) else {
            check(false, "a plugin's claim answers the region source")
            return
        }
        owner.source = source
        check(fixture.regionReservation == owner.reservation, "a claim makes the owner of the vacant region")
        var built = 0
        check(fixture.construct({ fixture.claim { _ in
            built += 1
            return ScriptedRegion()
        } }) == nil && built == 0, "a second owner is refused and not built")
        source.relayoutAll(animated: false)
        let reserved = fixture.tilingArea(for: monitor).width
        check(reserved < full, "the layout composes the owner's reservation")

        var inside: (asking: Int, queued: Int)?
        var notices = 0
        fixture.regionChanged.add { notices += 1 }
        owner.onSettle = { source in
            for _ in 0..<3 { source.relayoutAll(animated: false) }
            source.regionChanged()
            inside = (fixture.askingRegion, fixture.queuedRegionEffects)
        }
        fixture.settle()
        check(inside?.asking == 1 && inside?.queued == 4,
              "an effect asked from inside an answer waits: three relayouts and one notice")
        check(fixture.askingRegion == 0 && fixture.queuedRegionEffects == 0,
              "the end of the outermost answer runs them")
        check(notices == 1, "the notice is sent once")

        let stranger = Self.isolatedRecord(994_802, on: monitor, space: 7)
        fixture.register(stranger)
        _ = fixture.recoverUnassignedWindows()
        let box = Box(x: 1, y: 1, width: 50, height: 50)
        var queued: [Int] = []
        owner.onSettle = { source in
            source.applyFrame(stranger.windowID, box)
            queued.append(fixture.queuedRegionEffects)
        }
        fixture.settle()
        check(queued == [0], "the owner cannot write the frame of a window it does not hold")
        owner.windows = [stranger.windowID]
        fixture.settle()
        check(queued == [0, 1] && fixture.queuedRegionEffects == 0,
              "a window it holds, it writes: queued in order, run at the answer's end")
        owner.windows = []
        owner.onSettle = nil

        fixture.beginResize(stranger.windowID)
        check(owner.restoresArmed == 1, "fixture: a resize of the owner's window arms its restore")
        fixture.resign(ScriptedRegion())
        check(fixture.regionReservation == owner.reservation, "a stranger's release changes nothing")
        fixture.resign(owner)
        check(fixture.regionReservation == nil && !fixture.regionWindow(tiled.windowID),
              "released, the region is vacant")
        check(fixture.tilingArea(for: monitor).width == full, "released, the layout composes no reservation")
        source.relayoutAll(animated: false)
        source.forget(stranger.windowID)
        check(fixture.record(stranger.windowID) != nil, "an ask through an ended claim is dropped")
        fixture.cancelContext(on: monitor.id, windowIDs: [stranger.windowID])
        check(owner.restoresRun == 0, "the restore the ended owner armed no longer runs")

        guard fixture.claim({ _ in BareRegion() }) != nil else {
            check(false, "the vacant region can be claimed again")
            return
        }
        let bare = fixture.claimedSource
        check(fixture.regionReservation == nil && !fixture.regionWindow(tiled.windowID),
              "an extension that overrides nothing reserves nothing and owns no window")
        bare.relayoutAll(animated: false)
        check(fixture.tilingArea(for: monitor).width == full, "its asks still reach the kernel")
    }
    mutating func regionFocusIsNotStolen() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let fixture = RegionKernelFixture(monitors: [monitor], config: Config())
        let engine = fixture.engine
        let controller = engine.focusController
        Self.scriptedPlatform(of: engine).runningApplication = { _ in true }
        defer {
            controller.hopQueue.sync {}
            ApplicationLane.of(pid: 111).sync {}
        }
        fixture.register(
            WindowRecord(
                windowID: WindowId(10),
                pid: 111,
                ownerName: "Vivaldi",
                title: "",
                classification: .tiled,
                frame: Box(x: 0, y: 0, width: 100, height: 100)
            )
        )
        fixture.register(
            WindowRecord(
                windowID: WindowId(99),
                pid: 111,
                ownerName: "Vivaldi",
                title: "",
                classification: .tiled,
                frame: Box(x: 660, y: 8, width: 332, height: 784)
            )
        )
        let workspace = fixture.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(10), nil, policy: fixture.modelPolicy())
        let owner = ScriptedRegion()
        owner.windows = [WindowId(99)]
        owner.reservation = RegionReservation(
            monitor: monitor.id, width: 332, open: true, reserves: true, maximized: false, selected: WindowId(99)
        )
        owner.frame = Box(x: 660, y: 8, width: 332, height: 784)
        _ = fixture.claim(owner)

        _ = fixture.requestFocus(WindowId(10))
        fixture.acknowledgeFocusReport(WindowId(99), acknowledgeWorkspace: true, reveal: false)
        check(
            fixture.focusedWindowID == WindowId(99),
            "a focus report naming the docked window is never an activation echo"
        )

        fixture.focusedWindowID = WindowId(10)
        let panelSurfaces = [
            ScreenSurface(
                id: WindowId(100), pid: 111, layer: 101,
                frame: Box(x: 850, y: 300, width: 140, height: 200)
            ),
            ScreenSurface(
                id: WindowId(99), pid: 111, layer: 0,
                frame: Box(x: 660, y: 8, width: 332, height: 784)
            ),
        ]
        Self.scriptedPlatform(of: fixture.engine).surfaces = { panelSurfaces }
        fixture.engine.focusWindow(at: Point(x: 900, y: 400))
        check(
            fixture.focusedWindowID == WindowId(10),
            "follow-mouse over a panel popup does not focus the dock underneath"
        )

        let record = fixture.record(WindowId(10))!
        let lane = ApplicationLane.of(pid: record.pid)
        // The follow-mouse ask above is let land before the writer's table counts asks.
        controller.hopQueue.sync {}
        lane.sync {}
        var coalescedWrites = 0
        Self.scriptedWriter(of: engine).focus = { _, _ in coalescedWrites += 1 }
        controller.hopQueue.sync {
            controller.focusAsync(record, raise: true)
            fixture.noteUserInteraction()
        }
        controller.hopQueue.sync {}
        lane.sync {}
        check(coalescedWrites == 0, "mouse-down cancels focus before the coalescing hop")

        for cancel in [false, true, false] {
            var writes = 0
            lane.sync {
                Self.scriptedWriter(of: engine).focus = { _, _ in writes += 1 }
                controller.hopQueue.sync {
                    controller.focusAsync(record, raise: true)
                }
                controller.hopQueue.sync {}
                if cancel { fixture.noteUserInteraction() }
            }
            lane.sync {}
            check(
                writes == (cancel ? 0 : 1),
                cancel
                    ? "mouse-down cancels focus already queued on the PID lane"
                    : "focus without an intervening click reaches the PID lane writer"
            )
        }

        fixture.focusedWindowID = WindowId(10)
        Self.scriptedPlatform(of: fixture.engine).surfaces = { Array(panelSurfaces.dropFirst()) }
        fixture.engine.focusWindow(at: Point(x: 900, y: 400))
        check(
            fixture.focusedWindowID == WindowId(99),
            "pointer over the dock focuses the docked window"
        )
        Self.scriptedPlatform(of: fixture.engine).surfaces = { Array(panelSurfaces.dropFirst()) }
        fixture.engine.focusWindow(at: Point(x: 900, y: 400))
        check(
            fixture.focusedWindowID == WindowId(99),
            "pointer over the dock is idempotent once the dock holds focus"
        )

        check(
            Engine.panFocusTarget(
                focused: fixture.focusedWindowID,
                visibleOrder: [WindowId(10)],
                pageAnchor: WindowId(10),
                focusedIsPanel: owner.regionWindow(fixture.focusedWindowID ?? WindowId(0))
            ) == nil,
            "the pan focus handoff keeps the docked panel focused"
        )

        check(
            fixture.region.regionContains(Point(x: 900, y: 400)),
            "panelContains matches the dock frame of the shown window"
        )
        check(
            !fixture.region.regionContains(Point(x: 100, y: 100)),
            "panelContains excludes the tiling area"
        )
        let frame = owner.frame
        owner.frame = nil
        check(
            !fixture.region.regionContains(Point(x: 900, y: 400)),
            "a closed region owns no pointer area"
        )
        owner.frame = frame
        check(
            Engine.shouldAdoptFrontmostFocus(
                id: WindowId(99), currentFocus: WindowId(10), known: true, assigned: false, isPanel: true
            ),
            "frontmost heal adopts the docked window (no assignment, no focus event when already key)"
        )
        check(
            !Engine.shouldAdoptFrontmostFocus(
                id: WindowId(99), currentFocus: WindowId(99), known: true, assigned: false, isPanel: true
            ),
            "frontmost heal is a no-op when the dock already holds focus"
        )
        check(
            !Engine.shouldAdoptFrontmostFocus(
                id: WindowId(77), currentFocus: WindowId(10), known: true, assigned: false, isPanel: false
            ),
            "frontmost heal still refuses unassigned non-panel windows"
        )

        check(
            Engine.shouldProbeFrontmostFocus(focused: nil, focusedPid: nil, frontmostPid: 501),
            "a nil focus model always probes"
        )
        check(
            !Engine.shouldProbeFrontmostFocus(focused: WindowId(10), focusedPid: 501, frontmostPid: 501),
            "agreement with the frontmost app skips the probe"
        )
        check(
            Engine.shouldProbeFrontmostFocus(focused: WindowId(10), focusedPid: 502, frontmostPid: 501),
            "a different app in front probes"
        )
        check(
            Engine.shouldProbeFrontmostFocus(focused: WindowId(10), focusedPid: nil, frontmostPid: 501),
            "a focused record that vanished probes"
        )

        check(
            DarwinWindowWriter.needsMainFallback(reported: WindowId(10), target: WindowId(11)),
            "a key window the app did not adopt falls back to AXMain"
        )
        check(
            !DarwinWindowWriter.needsMainFallback(reported: WindowId(11), target: WindowId(11)),
            "an adopted key window skips the AXMain fallback"
        )
        check(
            DarwinWindowWriter.needsMainFallback(reported: nil, target: WindowId(11)),
            "an app that reports no key window falls back to AXMain"
        )
        let matched = DarwinWindowWriter.shouldPromoteMainFallback(
            reported: WindowId(11), target: WindowId(11), priorTimeouts: 1, priorMismatches: 1
        )
        check(!matched.promote && matched.nextTimeouts == 0 && matched.nextMismatches == 0,
              "an adopted focus resets both timeout and mismatch streaks and never promotes to direct AXMain")
        let firstMismatch = DarwinWindowWriter.shouldPromoteMainFallback(
            reported: WindowId(10), target: WindowId(11), priorTimeouts: 0, priorMismatches: 0
        )
        check(!firstMismatch.promote && firstMismatch.nextMismatches == 1,
              "a single transient mismatch falls back once without permanently promoting a native app")
        let secondMismatch = DarwinWindowWriter.shouldPromoteMainFallback(
            reported: WindowId(10), target: WindowId(11),
            priorTimeouts: firstMismatch.nextTimeouts, priorMismatches: firstMismatch.nextMismatches
        )
        check(secondMismatch.promote,
              "two consecutive mismatched reports promote to direct AXMain")
        let firstTimeout = DarwinWindowWriter.shouldPromoteMainFallback(
            reported: nil, target: WindowId(11), priorTimeouts: 0
        )
        check(!firstTimeout.promote && firstTimeout.nextTimeouts == 1,
              "a single transient read timeout does not promote on its own")
        let secondTimeout = DarwinWindowWriter.shouldPromoteMainFallback(
            reported: nil, target: WindowId(11), priorTimeouts: firstTimeout.nextTimeouts
        )
        check(secondTimeout.promote,
              "two consecutive read timeouts promote to direct AXMain to avoid repeated 20 ms stalls")
        check(!DarwinWindowWriter.shouldSkipVerificationReadBack(setElapsed: 0.005),
              "fast AXFocusedWindow writes keep the verification read-back")
        check(DarwinWindowWriter.shouldSkipVerificationReadBack(setElapsed: 0.025),
              "slow AXFocusedWindow writes skip the optional read-back without aborting focus")

        // Bug 1: FocusController must keep focusTarget armed while writer.focus is still in flight
        // on the application lane, and clear it only after writer.focus completes.
        let focusMonitor = Self.isolatedDisplay(947, x: 947_000)
        let focusEngine = Self.isolatedEngine(config: Config(), monitors: [focusMonitor])
        let focusRecord = Self.isolatedRecord(991_401, on: focusMonitor, space: 1)
        Self.scriptedPlatform(of: focusEngine).runningApplication = { _ in true }
        let enteredFocus = DispatchSemaphore(value: 0)
        let releaseFocus = DispatchSemaphore(value: 0)
        Self.scriptedWriter(of: focusEngine).focus = { _, _ in
            enteredFocus.signal()
            _ = releaseFocus.wait(timeout: .now() + 5)
        }
        focusEngine.focusController.focusAsync(focusRecord, raise: false)
        let entered = enteredFocus.wait(timeout: .now() + 2) == .success
        check(entered, "focus writer entered on the application lane")
        check(
            focusEngine.focusController.isFocusPendingOrRecent(for: focusRecord.windowID, within: 0),
            "focusTarget remains active while writer.focus is still in flight"
        )
        releaseFocus.signal()
        ApplicationLane.of(pid: focusRecord.pid).sync {}
        check(
            !focusEngine.focusController.isFocusPendingOrRecent(for: focusRecord.windowID, within: 0),
            "focusTarget clears once writer.focus completes"
        )

        var completed: [WindowId] = []
        let completionController = FocusController(ports: focusEngine.ports) { completed.append($0.windowID) }
        let writer = Self.scriptedWriter(of: focusEngine)
        writer.focus = { _, _ in completionController.cancelPendingFocus() }
        completionController.focusAsync(focusRecord, raise: false)
        completionController.hopQueue.sync {}
        focusEngine.ports.writer.lane(for: focusRecord.pid).sync {}
        check(completed.isEmpty, "a focus cancelled during the write does not trigger stacking")

        writer.focus = nil
        completionController.focusAsync(focusRecord, raise: false)
        completionController.hopQueue.sync {}
        focusEngine.ports.writer.lane(for: focusRecord.pid).sync {}
        check(completed == [focusRecord.windowID], "a fresh focus after cancellation triggers stacking once")

        // S2: Shared on-screen WindowServer snapshot cache filtering and invalidation.
        let sampleSnapshots = [
            CGWindowSnapshot(id: 1, pid: 10, layer: 0, ownerName: "App", bounds: Box(x: 0, y: 0, width: 100, height: 100), onScreen: true),
            CGWindowSnapshot(id: 2, pid: 10, layer: 0, ownerName: "Offscreen", bounds: Box(x: 0, y: 0, width: 100, height: 100), onScreen: false),
            CGWindowSnapshot(id: 3, pid: 1, layer: -1, ownerName: "Desktop", bounds: Box(x: 0, y: 0, width: 100, height: 100), onScreen: true),
        ]
        let filtered = AXKernel.filterOnScreenNonDesktop(sampleSnapshots)
        check(filtered.map(\.id) == [1], "filterOnScreenNonDesktop keeps only on-screen non-desktop windows")
        let t0: CFAbsoluteTime = 1_000.0
        AXKernel.publishOnScreenWindowList(filtered, at: t0)
        check(AXKernel.freshCachedOnScreenWindowList(now: t0 + 0.01)?.map(\.id) == [1],
              "published snapshot is served while within TTL")
        check(AXKernel.freshCachedOnScreenWindowList(now: t0 + AXKernel.onScreenCacheTTL + 0.01) == nil,
              "published snapshot expires after TTL")
        AXKernel.invalidateOnScreenWindowListCache()
        check(AXKernel.freshCachedOnScreenWindowList(now: t0 + 0.001) == nil,
              "invalidateOnScreenWindowListCache clears the shared snapshot immediately")
        #if DEBUG
        defer {
            AXKernel.windowListReader = nil
            AXKernel.invalidateOnScreenWindowListCache()
        }
        let platform = DarwinPlatform()
        for fullScan in [false, true] {
            AXKernel.invalidateOnScreenWindowListCache()
            AXKernel.windowListReader = {
                AXKernel.invalidateOnScreenWindowListCache()
                return filtered
            }
            let result = fullScan ? AXKernel.windowList() : platform.onScreenWindowList()
            check(result?.map(\.id) == [1], "a query answers its original caller")
            check(AXKernel.freshCachedOnScreenWindowList() == nil,
                  "a pre-invalidation query cannot refill the cache (full scan: \(fullScan))")
        }
        #endif
    }

    /// The region's widths per display are the kernel's to keep, under the names the state file
    /// had before the region had an owner: a boot without an owner loads them and saves them
    /// again, the next owner reads what the file held, and what an owner sets is what is saved.
    mutating func regionWidthsAreTheKernelsToKeep() {
        let monitor = Self.isolatedDisplay(932, x: 932_000)
        func boot() -> Engine {
            let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            engine.stateWriter = StateWriter { _ in true }
            return engine
        }
        let first = boot()
        let owner = Self.claimScriptedRegion(first, monitor: monitor.id, width: 250, open: false)!
        owner.source?.setRegionWidth(380, on: monitor.display)
        let saved = first.snapshotForPersistence()
        check(
            saved.monitors.first?.panelWidth == 380 && saved.panelWidthsByDisplay?.values.sorted() == [380],
            "the width an owner sets is in the snapshot, per monitor and by display"
        )

        let vacant = boot()
        check(vacant.restore(from: saved), "a boot without an owner restores the snapshot")
        let resaved = vacant.snapshotForPersistence()
        check(
            resaved.panelWidthsByDisplay == saved.panelWidthsByDisplay && resaved.monitors.first?.panelWidth == 380,
            "a boot without an owner saves the widths the file held"
        )

        // A file from before the widths were kept by display holds one per monitor only.
        var legacy = saved
        legacy.panelWidthsByDisplay = nil
        let old = boot()
        check(
            old.restore(from: legacy) && old.regionWidthsByDisplay[monitor.display] == 380,
            "a file that holds the width per monitor only restores it too"
        )

        let second = boot()
        check(second.restore(from: saved), "a second boot restores the snapshot")
        let heir = Self.claimScriptedRegion(second, monitor: monitor.id, width: 250, open: false)!
        check(heir.source?.regionWidth(on: monitor.display) == 380, "the next owner reads the width the file held")
        heir.source?.setRegionWidth(410, on: monitor.display)
        check(second.snapshotForPersistence().monitors.first?.panelWidth == 410, "what the owner sets is what the file holds")
        heir.source?.setRegionWidth(nil, on: monitor.display)
        check(
            second.snapshotForPersistence().monitors.first?.panelWidth == nil
                && second.snapshotForPersistence().panelWidthsByDisplay == nil,
            "an owner that forgets the width leaves none in the file"
        )
    }

    /// The shutdown restores are asked once, while the owner still runs: after it resigns the
    /// kernel restores from the plan, and a kernel that never asked restores nothing.
    mutating func regionRestorePlanOutlivesItsOwner() {
        let monitor = Self.isolatedDisplay(931, x: 931_000)
        for captured in [true, false] {
            let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            engine.stateWriter = StateWriter { _ in true }
            let shown = Self.isolatedRecord(931_001, on: monitor, space: 7)
            let other = Self.isolatedRecord(931_002, on: monitor, space: 7)
            for record in [shown, other] {
                engine.catalog.register(record)
                record.offScreen = false
            }
            engine.store.activeWorkspace(for: monitor.id)!.state =
                WorkspaceState(columns: [[other.windowID]], focused: other.windowID)
            let place = Box(x: monitor.frame.x + 742, y: 8, width: 250, height: 784)
            let owner = Self.claimScriptedRegion(
                engine, monitor: monitor.id, width: 250, selected: shown.windowID,
                windows: [shown.windowID], frame: place)!
            let underOwner = engine.tilingArea(for: monitor)
            let whole = monitor.workArea.insetBy(max(Config().outerGap, 0))
            check(underOwner.width < whole.width, "fixture: the owner's reservation narrows the tiling area")
            // The owner's closed window sits in the park corner, as a closed dock leaves it.
            engine.lastApplied[shown.windowID] = engine.parkFrame(for: shown, monitor: monitor)
            check(
                engine.parker.isParked(engine.lastApplied[shown.windowID] ?? Box(), monitors: engine.store.monitors),
                "fixture: the owner's window is parked"
            )

            if captured { engine.captureRegionRestoration() }
            engine.release(region: owner)
            check(engine.regionAsks.owner is VacantRegion, "fixture: the owner resigned")
            engine.shutdownRestore()

            let restored = engine.lastApplied[shown.windowID] ?? Box()
            check(
                engine.parker.isParked(restored, monitors: engine.store.monitors) == !captured
                    && (restored == place || !captured),
                captured
                    ? "the plan restores the resigned owner's window to its place"
                    : "a kernel that never asked the owner restores nothing"
            )
            let tile = engine.lastApplied[other.windowID] ?? Box()
            check(
                near(tile.width, underOwner.width) == captured && near(tile.width, whole.width) != captured,
                captured
                    ? "the restore lays the tiles out under the reservation the plan captured"
                    : "without a plan the tiles take the whole work area, reservation or none"
            )
        }
    }
    mutating func windowElementsRegistryRules() {
        for failure in windowElementsRegistryCheck() {
            check(false, failure)
        }
    }
}

/// The window element store's key, miss, overwrite and forget decisions, over opaque elements
/// and an injected loader: no application is asked and no element is queried.
func windowElementsRegistryCheck() -> [String] {
    var failures: [String] = []
    let pinned = AXUIElementCreateApplication(993_001)
    let otherApp = AXUIElementCreateApplication(993_002)
    let loaded = AXUIElementCreateApplication(993_003)
    let replacement = AXUIElementCreateApplication(993_004)
    let id = WindowId(70_001)
    let otherID = WindowId(70_002)
    let pid: pid_t = 991_001
    let otherPID: pid_t = 991_002
    var loads: [(WindowId, pid_t)] = []
    let registry = WindowElements { windowID, asked in
        loads.append((windowID, asked))
        return windowID == id && asked == otherPID ? loaded : nil
    }

    registry.remember(pinned, windowID: id, pid: pid)
    if !(registry.cached(windowID: id, pid: pid).map { CFEqual($0, pinned) } ?? false) {
        failures.append("registry: a remembered window element is returned for its window id and pid")
    }
    if registry.cached(windowID: id, pid: otherPID) != nil {
        failures.append("registry: the same window id of another pid is not that window's element")
    }
    if !loads.isEmpty {
        failures.append("registry: a strict frame-path lookup never calls the loader")
    }
    guard let walked = registry.element(windowID: id, pid: otherPID) else {
        failures.append("registry: a miss walks once for a window the store does not hold")
        return failures
    }
    if !CFEqual(walked, loaded) || loads.count != 1 {
        failures.append("registry: the walk answers and runs once: loads=\(loads.count)")
    }
    _ = registry.element(windowID: id, pid: otherPID)
    if loads.count != 1 {
        failures.append("registry: the element a walk found is held for the next lookup")
    }
    if registry.cached(windowID: id, pid: otherPID).map({ CFEqual($0, loaded) }) != true {
        failures.append("registry: the element a walk found is cached under its key")
    }
    registry.remember(replacement, windowID: id, pid: pid)
    if !(registry.cached(windowID: id, pid: pid).map { CFEqual($0, replacement) } ?? false) {
        failures.append("registry: a later birth for the same key replaces the element")
    }
    registry.remember(otherApp, windowID: otherID, pid: pid)
    registry.forget(window: id)
    if registry.cached(windowID: id, pid: pid) != nil
        || registry.cached(windowID: id, pid: otherPID) != nil
    {
        failures.append("registry: forgetting a window drops its element for every pid")
    }
    if registry.cached(windowID: otherID, pid: pid) == nil {
        failures.append("registry: forgetting one window leaves another window's element")
    }
    _ = registry.element(windowID: id, pid: pid)
    if registry.cached(windowID: id, pid: pid) != nil || loads.count != 2 {
        failures.append("registry: a lookup after forget is a miss, not a stale element")
    }
    registry.remember(pinned, windowID: otherID, pid: otherPID)
    registry.forget(pid: pid)
    if registry.cached(windowID: otherID, pid: pid) != nil {
        failures.append("registry: forgetting an application drops every window element of its pid")
    }
    if registry.cached(windowID: otherID, pid: otherPID) == nil {
        failures.append("registry: forgetting an application leaves another pid's element")
    }
    for action in ["window", "pid", "replacement", "unrelated"] {
        var registry: WindowElements!
        registry = WindowElements { _, _ in
            switch action {
            case "window": registry.forget(window: id)
            case "pid": registry.forget(pid: pid)
            case "replacement": registry.remember(replacement, windowID: id, pid: pid)
            default: registry.forget(window: otherID)
            }
            return loaded
        }
        let answer = registry.element(windowID: id, pid: pid)
        let cached = registry.cached(windowID: id, pid: pid)
        let expected: AXUIElement? = action == "replacement" ? replacement : action == "unrelated" ? loaded : nil
        if answer !== expected || cached !== expected {
            failures.append("registry: a late lookup must respect an intervening \(action)")
        }
        registry = nil
    }

    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let answered = DispatchSemaphore(value: 0)
    let walkEnded = DispatchSemaphore(value: 0)
    let blocking = WindowElements { _, asked in
        if asked == otherPID {
            entered.signal()
            _ = release.wait(timeout: .now() + 10)
        }
        return asked == otherPID ? loaded : nil
    }
    blocking.remember(pinned, windowID: id, pid: pid)
    DispatchQueue.global().async {
        _ = blocking.element(windowID: id, pid: otherPID)
        walkEnded.signal()
    }
    if entered.wait(timeout: .now() + 2) != .success {
        failures.append("registry: a miss enters the loader")
        release.signal()
        return failures
    }
    DispatchQueue.global().async {
        let hit = blocking.cached(windowID: id, pid: pid).map { CFEqual($0, pinned) } ?? false
        let miss = blocking.cached(windowID: otherID, pid: pid) == nil
        if hit && miss { answered.signal() }
    }
    let answeredWhileLoading = answered.wait(timeout: .now() + 2) == .success
    release.signal()
    if !answeredWhileLoading {
        failures.append("registry: a lookup answers while the loader walks, so the lock covers the dictionary alone")
    }
    let walkReturned = walkEnded.wait(timeout: .now() + 2) == DispatchTimeoutResult.success
    if !walkReturned
        || blocking.cached(windowID: id, pid: otherPID).map({ CFEqual($0, loaded) }) != true {
        failures.append("registry: the element a walk found is held once the walk returns")
    }
    return failures
}

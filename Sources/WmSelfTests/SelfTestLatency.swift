import AppKit
import ApplicationServices
import Foundation
import WmCore
import WmDarwin
import WmKernel

extension SelfTest {

    mutating func warmupLadderRules() {
        check(
            InteractionLatencyPolicy.warmupRetryDelay(afterAttempt: 0) == 0.02,
            "warmup: first retry follows the notification within 20 ms"
        )
        check(
            InteractionLatencyPolicy.warmupRetryDelay(afterAttempt: 1) == 0.04,
            "warmup: second retry follows 40 ms later"
        )
        check(
            InteractionLatencyPolicy.warmupRetryDelay(afterAttempt: 2) == 0.05,
            "warmup: third retry preserves the 50 ms observation ceiling"
        )
        check(
            InteractionLatencyPolicy.warmupRetryDelay(afterAttempt: 3) == nil,
            "warmup: ladder ends — the engine's full-scan fallback owns the window"
        )
        check(
            InteractionLatencyPolicy.warmupRetryDelay(afterAttempt: 99) == nil,
            "warmup: out-of-range attempts never schedule"
        )
        let delays = (0...2).compactMap(InteractionLatencyPolicy.warmupRetryDelay(afterAttempt:))
        check(
            delays == delays.sorted() && delays.allSatisfy { $0 > 0 },
            "warmup: retry delays are strictly positive and non-decreasing"
        )
        check(
            delays.allSatisfy { $0 <= 0.05 },
            "warmup: readiness is re-probed at least every 50 ms"
        )
    }

    mutating func launchSweepRules() {
        let delays = (0...InteractionLatencyPolicy.launchProbeLimit).map {
            InteractionLatencyPolicy.launchProbeDelay(afterAttempt: $0)
        }
        check(delays.dropLast().allSatisfy { $0 == 0.02 }, "launch probes keep a 20 ms observation gap")
        check(
            InteractionLatencyPolicy.launchProbeDelay(
                afterAttempt: InteractionLatencyPolicy.launchProbeLimit
            ) == nil,
            "launch probes stop at the bounded attempt limit"
        )
        let rearmCount = (0..<InteractionLatencyPolicy.launchProbeLimit).filter {
            InteractionLatencyPolicy.shouldRearmLaunchObserver(attempt: $0)
        }.count
        check(rearmCount == 4, "observer maintenance is sparse, not one rearm per probe")
        check(
            Engine.LaunchProbe(generation: 1, attempt: 0)
                != Engine.LaunchProbe(generation: 2, attempt: 0),
            "recycled pids reject stale callbacks by generation, not attempt alone"
        )
    }

    mutating func destroyRecheckRules() {
        check(
            InteractionLatencyPolicy.destroyRecheckDelay(afterAttempt: 0) == 0.008,
            "destroy: first recheck follows the immediate probe within 8 ms"
        )
        check(
            InteractionLatencyPolicy.destroyRecheckDelay(afterAttempt: 1) == 0.016,
            "destroy: second recheck lands 24 ms after the notification"
        )
        check(
            InteractionLatencyPolicy.destroyRecheckDelay(afterAttempt: 2) == 0.032,
            "destroy: third recheck lands 56 ms after the notification"
        )
        check(
            InteractionLatencyPolicy.destroyRecheckDelay(afterAttempt: 3) == 0.064,
            "destroy: fourth recheck lands 120 ms after the notification"
        )
        check(
            InteractionLatencyPolicy.destroyRecheckDelay(afterAttempt: 4) == 0.128,
            "destroy: final recheck completes at 248 ms"
        )
        check(
            InteractionLatencyPolicy.destroyRecheckDelay(afterAttempt: 5) == nil,
            "destroy: ladder ends — a still-alive window is a morph, not a close"
        )
        let delays = (0...4).compactMap(InteractionLatencyPolicy.destroyRecheckDelay(afterAttempt:))
        let total = delays.reduce(0, +)
        check(
            total <= 0.5 + 0.0001,
            "destroy: ladder total never exceeds the old 0.5 s grace"
        )
        check(
            delays.prefix(3).reduce(0, +)
                + InteractionLatencyPolicy.framePublicationBudgetSeconds
                + InteractionLatencyPolicy.schedulerSlackSeconds
                <= InteractionLatencyPolicy.endToEndSeconds + 0.000001,
            "destroy: early confirmation plus publication/slack fits the complete budget"
        )
        check(
            delays.allSatisfy { $0 > 0 },
            "destroy: recheck delays are strictly positive"
        )
    }

    mutating func destroyProbeVerdictRules() {
        check(
            WindowObserver.destroyProbeOutcome(listedOwnerPID: nil, destroyedOwnerPID: 4242) == .confirmedClose,
            "destroy: an unlisted id is a real close"
        )
        check(
            WindowObserver.destroyProbeOutcome(listedOwnerPID: 4242, destroyedOwnerPID: 4242) == .stillListed,
            "destroy: same owner still listing the id is a morph candidate"
        )
        check(
            WindowObserver.destroyProbeOutcome(listedOwnerPID: 4243, destroyedOwnerPID: 4242) == .confirmedClose,
            "destroy: a different process owning the id means the original closed (id reuse)"
        )
        check(
            WindowObserver.destroyProbeOutcome(listedOwnerPID: nil, destroyedOwnerPID: -1) == .confirmedClose,
            "destroy: without an owner pid the old id-only verdict still applies (gone)"
        )
        check(
            WindowObserver.destroyProbeOutcome(listedOwnerPID: 4242, destroyedOwnerPID: -1) == .stillListed,
            "destroy: without an owner pid the old id-only verdict still applies (listed)"
        )
    }

    mutating func focusRetiredLaneRules() {
        func record(_ id: WindowId, pid: pid_t) -> WindowRecord {
            WindowRecord(windowID: id, pid: pid,
                         ownerName: "retired-lane", title: "", classification: .tiled,
                         frame: Box(x: 0, y: 0, width: 100, height: 100))
        }
        let engine = Self.isolatedEngine(config: Config())
        let controller = engine.focusController
        let deadPID: pid_t = 900_099
        let livePID: pid_t = 900_100
        Self.scriptedPlatform(of: engine).runningApplication = { $0 == livePID }
        var focused: [WindowId] = []
        Self.scriptedWriter(of: engine).focus = { record, _ in focused.append(record.windowID) }

        controller.hopQueue.sync {
            controller.focusAsync(record(900_101, pid: deadPID), raise: false)
        }
        controller.hopQueue.sync {}
        ApplicationLane.of(pid: deadPID).sync {}
        check(
            focused.isEmpty,
            "focus: a request for an application that is not running never reaches the writer"
        )
        check(!controller.isFocusPendingOrRecent(for: 900_101, within: 60),
              "a failed application lookup releases the focus guard for a reused window ID")
        ApplicationLane.retire(pid: deadPID)

        controller.hopQueue.sync {
            controller.focusAsync(record(900_103, pid: livePID), raise: false)
            controller.forget(pid: livePID)
        }
        controller.hopQueue.sync {}
        ApplicationLane.of(pid: livePID).sync {}
        check(focused.isEmpty, "retiring a process cancels its queued focus before the PID is reused")

        controller.hopQueue.sync {
            controller.focusAsync(record(900_102, pid: livePID), raise: false)
            controller.forget(pid: deadPID)
        }
        controller.hopQueue.sync {}
        ApplicationLane.of(pid: livePID).sync {}
        check(
            focused == [WindowId(900_102)],
            "focus: a live process request still reaches the writer after a dead one was dropped"
        )
        ApplicationLane.retire(pid: livePID)
    }

    /// A raise reaches the writer on the application's lane, back to front: by the record the kernel
    /// holds, or by the window's id when it holds none.
    mutating func raisesAskTheWriter() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let platform = Self.scriptedPlatform(of: engine)
        let writer = Self.scriptedWriter(of: engine)
        let pid: pid_t = 998_101
        let held = Self.isolatedRecord(998_001, on: monitor, space: 7, pid: pid)
        engine.catalog.register(held)
        let other = WindowId(998_002)
        func listed(_ id: WindowId) -> CGWindowSnapshot {
            CGWindowSnapshot(id: id, pid: pid, layer: 0, ownerName: "x", bounds: held.frame, onScreen: true)
        }
        platform.onScreen = { [listed(other), listed(held.windowID)] }
        let lane = ApplicationLane.of(pid: pid)
        let laneHeld = DispatchSemaphore(value: 0)
        let laneGo = DispatchSemaphore(value: 0)
        lane.async {
            laneHeld.signal()
            _ = laneGo.wait(timeout: .now() + 5)
        }
        check(laneHeld.wait(timeout: .now() + 2) == .success, "raise fixture owns the application's lane")
        engine.raiseInOrder([other, held.windowID])
        Self.drainMainQueue()
        check(writer.raises.isEmpty, "raise: a raise waits for the application's lane")
        laneGo.signal()
        lane.sync {}
        check(writer.raises.map(\.window) == [other, held.windowID],
              "raise: the cascade raises in the order asked, back to front (\(writer.raises.map(\.window)))")
        check(writer.raises.map(\.byRecord) == [false, true],
              "raise: a window the catalog holds is raised by its record, another by its id")

        let before = writer.raises.count
        engine.raise([held.windowID, other])
        lane.sync {}
        check(writer.raises.dropFirst(before).map(\.window) == [held.windowID, other],
              "raise: an edge raise lifts what the window server lists, from the back (\(writer.raises.dropFirst(before).map(\.window)))")
        check(writer.raises.count == before + 2, "raise: an edge raise asks once per window")
    }

    /// A focus that lands raises the floaters sharing the window's display: what follows a focus is
    /// the engine's, and it asks the writer as every raise does.
    mutating func aFocusRaisesTheFloatersAboveIt() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        // Every read of the engine's clock once the focus is asked is noted with the thread it came
        // from: the pass that follows a focus decides on the main queue.
        let clockLock = NSLock()
        var clockReads: [Bool] = []
        var observeClock = false
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor], clock: {
            clockLock.lock()
            defer { clockLock.unlock() }
            if observeClock { clockReads.append(Thread.isMainThread) }
            return CFAbsoluteTimeGetCurrent()
        })
        let platform = Self.scriptedPlatform(of: engine)
        let writer = Self.scriptedWriter(of: engine)
        platform.runningApplication = { _ in true }
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let tiled = Self.isolatedRecord(998_021, on: monitor, space: 7)
        let floating = Self.isolatedRecord(998_022, on: monitor, space: 7)
        floating.tilingMode = .userFloating
        for record in [tiled, floating] { engine.catalog.register(record) }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[tiled.windowID]], focused: tiled.windowID)
        workspace.floating[floating.windowID] = floating.frame
        engine.focusedWindowID = tiled.windowID
        func listed(_ record: WindowRecord) -> CGWindowSnapshot {
            CGWindowSnapshot(id: record.windowID, pid: record.pid, layer: 0, ownerName: "x", bounds: record.frame, onScreen: true)
        }
        platform.onScreen = { [listed(floating), listed(tiled)] }

        clockLock.lock()
        observeClock = true
        clockLock.unlock()
        engine.focusController.focusAsync(tiled, raise: false)
        engine.focusController.hopQueue.sync {}
        let lane = ApplicationLane.of(pid: tiled.pid)
        lane.sync {}
        check(writer.focuses.map(\.window) == [tiled.windowID], "focus: the hop asks the writer for the window")
        check(writer.raises.isEmpty, "focus: what follows a focus waits for the main queue")
        Self.drainMainQueue()
        StackingPass.queryQueue.sync {}
        Self.drainMainQueue()
        lane.sync {}
        check(writer.raises.map(\.window) == [floating.windowID],
              "focus: the floaters sharing the focused window's display are raised after it (\(writer.raises.map(\.window)))")
        clockLock.lock()
        let reads = clockReads
        clockLock.unlock()
        check(!reads.isEmpty && reads.allSatisfy { $0 },
              "focus: the pass that follows a focus decides on the main queue (main-thread reads \(reads))")
        lane.sync {}
        ApplicationLane.retire(pid: tiled.pid)
    }

    mutating func aFocusOfAFloaterRaisesNothing() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        func world(tilingMode: TilingMode) -> (Engine, ScriptedWriter, WindowRecord, WindowRecord) {
            let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
            let platform = Self.scriptedPlatform(of: engine)
            let writer = Self.scriptedWriter(of: engine)
            platform.runningApplication = { _ in true }
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            let first = Self.isolatedRecord(998_051, on: monitor, space: 7)
            let second = Self.isolatedRecord(998_052, on: monitor, space: 7)
            first.tilingMode = tilingMode
            second.tilingMode = tilingMode
            for record in [first, second] { engine.catalog.register(record) }
            let workspace = engine.store.activeWorkspace(for: monitor.id)!
            workspace.state = WorkspaceState()
            workspace.floating[first.windowID] = first.frame
            workspace.floating[second.windowID] = second.frame
            func listed(_ record: WindowRecord) -> CGWindowSnapshot {
                CGWindowSnapshot(id: record.windowID, pid: record.pid, layer: 0, ownerName: "x", bounds: record.frame, onScreen: true)
            }
            platform.onScreen = { [listed(first), listed(second)] }
            return (engine, writer, first, second)
        }
        for mode in [TilingMode.userFloating, .gridOffFloating] {
            let (engine, writer, first, _) = world(tilingMode: mode)
            check(engine.requestFocus(first.windowID).didApply, "focus: a floating window is asked for (\(mode.rawValue))")
            engine.focusController.hopQueue.sync {}
            let lane = ApplicationLane.of(pid: first.pid)
            lane.sync {}
            check(writer.focuses.map(\.window) == [first.windowID],
                  "focus: the hop asks the writer for the floating window (\(mode.rawValue), \(writer.focuses.map(\.window)))")
            Self.drainMainQueue()
            StackingPass.queryQueue.sync {}
            Self.drainMainQueue()
            lane.sync {}
            check(writer.raises.isEmpty,
                  "focus: nothing is raised over a floating window the window server just raised (\(mode.rawValue), raised \(writer.raises.map(\.window)) over \(first.windowID))")
            engine.focusController.cancelPendingFocus()
            ApplicationLane.retire(pid: first.pid)
        }
    }

    /// Closing the focused window asks the writer for the window the frontmost application names, and
    /// only while that application is still the frontmost one; a refused press cancels the close, and
    /// beginning one cancels the focus asked for the window.
    mutating func closeAsksTheWriter() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let pid: pid_t = 998_301
        func world() -> (Engine, ScriptedPlatform, ScriptedWriter, WindowRecord) {
            let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
            let platform = Self.scriptedPlatform(of: engine)
            let writer = Self.scriptedWriter(of: engine)
            let first = Self.isolatedRecord(998_311, on: monitor, space: 7, pid: pid)
            let second = Self.isolatedRecord(998_312, on: monitor, space: 7, pid: pid)
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            for record in [first, second] { engine.catalog.register(record) }
            let workspace = engine.store.activeWorkspace(for: monitor.id)!
            workspace.state = WorkspaceState(columns: [[first.windowID], [second.windowID]], focused: first.windowID)
            engine.focusedWindowID = first.windowID
            platform.frontmost = { pid }
            platform.focusedWindowID = { _ in first.windowID }
            platform.runningApplication = { _ in true }
            return (engine, platform, writer, first)
        }
        func settle(_ writer: ScriptedWriter) {
            writer.lane(for: pid).sync {}
            Self.drainMainQueue()
            writer.lane(for: pid).sync {}
            Self.drainMainQueue()
        }

        // A close the application takes; a focus asked before it is cancelled by its beginning.
        var (engine, platform, writer, first) = world()
        var frontmostReads = 0
        platform.frontmost = {
            frontmostReads += 1
            return pid
        }
        writer.pressClose = { _, _ in true }
        let hopHeld = DispatchSemaphore(value: 0)
        let hopGo = DispatchSemaphore(value: 0)
        engine.focusController.hopQueue.async {
            hopHeld.signal()
            _ = hopGo.wait(timeout: .now() + 5)
        }
        check(hopHeld.wait(timeout: .now() + 2) == .success, "close fixture holds the focus hop")
        engine.focusController.focusAsync(first, raise: false)
        engine.closeFocusedWindow()
        writer.lane(for: pid).sync {}
        Self.drainMainQueue()
        check(engine.focusArbiter.closingWindow == first.windowID, "close: the close of the focused window begins")
        hopGo.signal()
        engine.focusController.hopQueue.sync {}
        writer.lane(for: pid).sync {}
        check(writer.closes.count == 1 && writer.closes.first?.window == first.windowID && writer.closes.first?.pid == pid,
              "close: the writer is asked to press the window of the frontmost application (\(writer.closes))")
        check(frontmostReads >= 3, "close: the frontmost application is asked again before the press (\(frontmostReads) reads)")
        check(writer.focuses.isEmpty, "close: beginning a close cancels the focus asked for the window")
        check(engine.focusArbiter.closingWindow == first.windowID, "close: a taken press leaves the close open until the window is gone")
        writer.lane(for: pid).sync {}
        ApplicationLane.retire(pid: pid)

        // A press the application refuses.
        (engine, platform, writer, first) = world()
        writer.pressClose = { _, _ in false }
        engine.closeFocusedWindow()
        settle(writer)
        check(writer.closes.count == 1 && engine.focusArbiter.closingWindow == nil,
              "close: a refused press cancels the close (closing \(String(describing: engine.focusArbiter.closingWindow)))")

        // The frontmost application changed before the press.
        (engine, platform, writer, first) = world()
        frontmostReads = 0
        platform.frontmost = {
            frontmostReads += 1
            return frontmostReads == 1 ? pid : 998_399
        }
        writer.pressClose = { _, _ in true }
        engine.closeFocusedWindow()
        settle(writer)
        check(writer.closes.isEmpty && engine.focusArbiter.closingWindow == nil,
              "close: an application that stopped being frontmost is not pressed and its close is cancelled")

        // No window is named focused.
        (engine, platform, writer, first) = world()
        platform.focusedWindowID = { _ in nil }
        engine.closeFocusedWindow()
        settle(writer)
        check(writer.closes.isEmpty && engine.focusArbiter.closingWindow == nil,
              "close: nothing is asked when the application names no focused window")

        // The engine's own process.
        (engine, platform, writer, first) = world()
        platform.frontmost = { getpid() }
        engine.closeFocusedWindow()
        writer.lane(for: pid).sync {}
        Self.drainMainQueue()
        check(writer.closes.isEmpty, "close: the engine's own process is never pressed")
        writer.lane(for: pid).sync {}
        ApplicationLane.retire(pid: pid)
    }

    /// Closing the last window of a regular application terminates it gracefully instead of
    /// leaving a windowless process behind; other windows in either the catalog or AX, unreadable
    /// AX lists, and keep-alive apps (such as Finder) fall back to pressing the close button.
    mutating func closeTerminatesOnLastWindow() {
        let monitor = Self.isolatedDisplay(902, x: 110_000)
        let pid: pid_t = 998_401
        func world(withExtraCatalogWindow: Bool = false, emptyCatalog: Bool = false) -> (
            Engine, ScriptedPlatform, ScriptedWriter, WindowRecord
        ) {
            let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
            let platform = Self.scriptedPlatform(of: engine)
            let writer = Self.scriptedWriter(of: engine)
            let first = Self.isolatedRecord(998_411, on: monitor, space: 7, pid: pid)
            let second = Self.isolatedRecord(998_412, on: monitor, space: 7, pid: pid)
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            let workspace = engine.store.activeWorkspace(for: monitor.id)!
            if !emptyCatalog {
                engine.catalog.register(first)
                if withExtraCatalogWindow {
                    engine.catalog.register(second)
                    workspace.state = WorkspaceState(
                        columns: [[first.windowID], [second.windowID]], focused: first.windowID)
                } else {
                    workspace.state = WorkspaceState(columns: [[first.windowID]], focused: first.windowID)
                }
                engine.focusedWindowID = first.windowID
            }
            platform.frontmost = { pid }
            platform.focusedWindowID = { _ in emptyCatalog ? nil : first.windowID }
            platform.applicationWindowIDs = { _ in emptyCatalog ? [] : [first.windowID] }
            platform.terminableApplication = { _ in true }
            platform.runningApplication = { _ in true }
            writer.pressClose = { _, _ in true }
            writer.terminate = { _ in true }
            return (engine, platform, writer, first)
        }
        func settle(_ writer: ScriptedWriter) {
            writer.lane(for: pid).sync {}
            Self.drainMainQueue()
            writer.lane(for: pid).sync {}
            Self.drainMainQueue()
        }

        // 1. Last window of a regular app -> terminates instead of pressing close.
        var (engine, platform, writer, first) = world()
        engine.closeFocusedWindow()
        settle(writer)
        check(
            writer.terminates == [pid] && writer.closes.isEmpty
                && engine.focusArbiter.closingWindow == first.windowID,
            "close-last: last window terminates the app (terminates=\(writer.terminates), closes=\(writer.closes))"
        )

        // 2. Another window exists in the catalog (e.g. parked on another workspace), even if AX lists only one.
        (engine, platform, writer, first) = world(withExtraCatalogWindow: true)
        engine.closeFocusedWindow()
        settle(writer)
        check(
            writer.terminates.isEmpty && writer.closes.count == 1 && writer.closes.first?.window == first.windowID,
            "close-last: extra catalog window presses close without terminating"
        )

        // 3. Another window exists on AX (untracked/dialog window).
        (engine, platform, writer, first) = world()
        platform.applicationWindowIDs = { _ in [first.windowID, 998_499] }
        engine.closeFocusedWindow()
        settle(writer)
        check(
            writer.terminates.isEmpty && writer.closes.count == 1,
            "close-last: extra AX window presses close without terminating"
        )

        // 4. AX window list could not be read -> safe fallback to pressClose.
        (engine, platform, writer, first) = world()
        platform.applicationWindowIDs = { _ in nil }
        engine.closeFocusedWindow()
        settle(writer)
        check(
            writer.terminates.isEmpty && writer.closes.count == 1,
            "close-last: unreadable AX window list falls back to pressClose"
        )

        // 5. Keep-alive app (e.g. Finder) -> never terminated, presses close instead.
        (engine, platform, writer, first) = world()
        platform.terminableApplication = { _ in false }
        engine.closeFocusedWindow()
        settle(writer)
        check(
            writer.terminates.isEmpty && writer.closes.count == 1,
            "close-last: non-terminable app presses close without terminating"
        )

        // 6. Terminate refused -> falls back to pressClose.
        (engine, platform, writer, first) = world()
        writer.terminate = { _ in false }
        engine.closeFocusedWindow()
        settle(writer)
        check(
            writer.terminates == [pid] && writer.closes.count == 1,
            "close-last: refused terminate falls back to pressClose"
        )

        // 7. Windowless frontmost regular app -> terminates directly.
        (engine, platform, writer, first) = world(emptyCatalog: true)
        engine.closeFocusedWindow()
        settle(writer)
        check(
            writer.terminates == [pid] && writer.closes.isEmpty,
            "close-last: windowless regular app terminates on close"
        )

        // 8. Windowless non-terminable app (e.g. Finder desktop) -> ignored.
        (engine, platform, writer, first) = world(emptyCatalog: true)
        platform.terminableApplication = { _ in false }
        engine.closeFocusedWindow()
        settle(writer)
        check(
            writer.terminates.isEmpty && writer.closes.isEmpty,
            "close-last: windowless non-terminable app is not terminated"
        )

        writer.lane(for: pid).sync {}
        ApplicationLane.retire(pid: pid)
    }

    mutating func createdAdoptionIdempotence() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        Self.scriptedPlatform(of: engine).spaces = { _ in
            .init(displays: [monitor.id: .init(id: 5, isUserSpace: true)],
                  focusedSpace: 5, separateSpaces: false)
        }
        engine.activeSpaceID = 5
        engine.spaceOfDisplay = [monitor.id: 5]
        func draft(_ id: WindowId) -> NewWindowDraft {
            NewWindowDraft(windowID: id, pid: 993_001,
                           ownerName: "adoption-fixture", title: nil, classification: .tiled,
                           frame: Box(x: 100_100, y: 100, width: 400, height: 400))
        }
        let lock = NSLock()
        var writes = 0
        let engineResults = engine.applier.onWriteResults
        engine.applier.onWriteResults = { succeeded, failed in
            lock.lock(); writes += succeeded.count + failed.count; lock.unlock()
            engineResults?(succeeded, failed)
        }
        engine.windowCreated(950_001, draft: draft(950_001))
        engine.applier.flushAndWait()
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        check(
            workspace.state.columns.contains { $0.contains(950_001) },
            "adoption fixture: the first created event adopts into the active workspace"
        )
        lock.lock(); let firstPassWrites = writes; lock.unlock()
        engine.windowCreated(950_001, draft: draft(950_001))
        engine.applier.flushAndWait()
        lock.lock(); let duplicateWrites = writes - firstPassWrites; lock.unlock()
        check(
            duplicateWrites == 0,
            "created: a duplicate created event for a live record never re-runs placement"
        )
        engine.focusController.cancelPendingFocus()
        engine.applier.onWriteResults = engineResults
        engine.applier.forget(pid: 993_001)
        ApplicationLane.retire(pid: 993_001)
    }

    mutating func fixedSizeWindowsKeepTheirTile() {
        let area = Box(x: 0, y: 57, width: 2560, height: 1607)
        let monitor = MonitorInfo(id: 911, workArea: area, frame: Box(width: 2560, height: 1664))
        var config = Config()
        config.visibleColumns = 3
        let engine = Self.engineFixture(monitors: [monitor], config: config)
        let native = Box(x: 830, y: 531, width: 899, height: 659)
        let constrained = WindowRecord(windowID: 15, pid: -1, ownerName: "bounded", title: "",
                                       classification: .tiled, frame: native,
                                       sizing: .minimum(CGSize(width: 1010, height: 600)))
        engine.catalog.register(constrained)
        let bounded = engine.layoutGeometry(WorkspaceState(columns: [[11], [12], [15]], focused: 15), monitor: monitor)
        check(bounded.boxes[15]?.width == 1010 && (bounded.boxes[15]?.height ?? 0) > 600,
              "a resizable client reserves its minimum width but grows to the available height")
        engine.catalog.forget(15)
        let fixed = WindowRecord(windowID: 13, pid: -1, ownerName: "fixed", title: "",
                                 classification: .tiled, frame: native, sizing: .fixed)
        engine.catalog.register(fixed)
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[11], [12], [13]], focused: 13)
        let boxes = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        guard let tile = boxes[13], let neighbor = boxes[12] else {
            return check(false, "a position-only window has a tile")
        }
        check(tile.width == native.width && tile.height == native.height && tile != native,
              "a position-only window moves at its native dimensions (got \(tile))")
        check(tile.x >= neighbor.x + neighbor.width && tile.x + tile.width <= area.width,
              "a wider fixed window fits on the page without overlapping its neighbor")
        workspace.state.columns.insert([10], at: 0)
        workspace.state.displayedPage = DisplayedPage(anchorWindow: 11, columnCount: 3)
        let nextPage = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(nextPage[13] == tile, "a column outside the displayed page contributes no width to it")
        var writes: [WriteAttribute] = []
        let applied = FrameApplier.applyNow(fixed, tile, previous: native, forceSize: true) { attribute, _ in
            writes.append(attribute)
            return attribute == .position
        }
        check(applied && writes == [.position], "even a forced landing only moves a fixed window (writes \(writes))")
        check(!FrameApplier.applyNow(fixed, tile, previous: native) { _, _ in false },
              "a real position failure still counts as a failed write")
        let parked = engine.parkFrame(for: fixed, monitor: monitor, size: (1200, 900))
        check(parked.width == native.width && parked.height == native.height,
              "a fixed window parks at its own size")

        workspace.state = WorkspaceState()
        let chosen = WindowRecord(windowID: 14, pid: -1, ownerName: "chosen", title: "",
                                  classification: .tiled, frame: native, sizing: .fixed)
        engine.catalog.register(chosen)
        workspace.floating = [13: native, 14: native]
        engine.deferred.tilingModeRestores = [13: .writeFailureFloating, 14: .userFloating]
        engine.fullReconcile()
        check(fixed.isTiled && workspace.state.columns == [[13]] && workspace.floating[13] == nil,
              "a fixed window previously floated by a failed size write returns to its column")
        check(chosen.tilingMode == .userFloating && workspace.floating[14] == native,
              "a deliberate float survives restoration even for a fixed window")
        engine.waitForWrites()
    }

    /// A fixed-size window cannot resize, so its move arms the drag from the notification
    /// itself while the slower frame observation is still in flight.
    mutating func aFixedSizeMovePreviewsBeforeTheFrameReadLands() {
        let monitor = Self.isolatedDisplay(919, x: 118_000)
        let engine = Self.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let dragged = WindowId(996_201), other = WindowId(996_202)
        let createdAt = CFAbsoluteTimeGetCurrent() - 2
        for (id, fixed) in [(dragged, true), (other, false)] {
            let record = WindowRecord(
                windowID: id, pid: 996_001, ownerName: "fixed", title: "",
                classification: .tiled, frame: Box(x: monitor.frame.x + 100, y: 100, width: 300, height: 300),
                createdAt: createdAt, sizing: fixed ? .fixed : .standard)
            record.offScreen = false
            record.spaceID = 7
            engine.catalog.register(record)
        }
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
            columns: [[dragged], [other]])
        engine.relayout(monitor: monitor, animated: false)
        var reports: [DropTarget?] = []
        engine.dropTargets.add { reports.append($0) }
        let held = engine.lastApplied[other]!
        let platform = Self.scriptedPlatform(of: engine)
        platform.mouseDown = { true }
        platform.pointer = { Point(x: held.x + held.width / 2, y: held.y + held.height / 2) }
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        defer { release.signal() }
        platform.info = { window in
            defer { if window == dragged { finished.signal() } }
            if window == dragged {
                started.signal()
                release.wait()
            }
            return CGWindowSnapshot(
                id: window, pid: 996_001, layer: 0, ownerName: nil,
                bounds: engine.catalog.records[window]?.frame, onScreen: true)
        }
        engine.tell(.moved(dragged))
        check(
            engine.changes.isDragging(dragged),
            "fixed-size drag: the move arms the drag before the frame observation lands"
        )
        check(
            reports.count == 1 && (reports.last ?? nil)?.window == dragged,
            "fixed-size drag: the same move previews the drop target"
        )
        check(
            started.wait(timeout: .now() + 2) == .success,
            "fixed-size drag: the frame observation is still started off the input path"
        )
        release.signal()
        check(
            finished.wait(timeout: .now() + 2) == .success,
            "fixed-size drag: the held frame observation returns once released"
        )
        // When AX reports the frame directly, frame observation skips `windowServerInfo` altogether.
        let axDone = DispatchSemaphore(value: 0)
        var serverQueries = 0
        platform.info = { _ in
            serverQueries += 1
            return nil
        }
        platform.reportedFrame = { rec in
            if rec.windowID == other { axDone.signal() }
            return Box(x: monitor.frame.x + 250, y: 120, width: 300, height: 300)
        }
        engine.tell(.moved(other))
        check(
            axDone.wait(timeout: .now() + 2) == .success && serverQueries == 0,
            "frame observation prefers AX reportedFrame over WindowServer info (server queries \(serverQueries))"
        )
        engine.changes.cancelContext(on: monitor.id)
        Self.drainMainQueue()
        engine.waitForWrites()
    }

    /// A young window whose application clamps its size cannot hold the verification ladder
    /// open for its whole entrance: the rewrite budget applies to it as to any other window.
    mutating func aYoungSizeClampedWindowStopsAfterTheVerificationBudget() {
        let monitor = Self.isolatedDisplay(920, x: 119_000)
        var config = Config()
        config.animationDurationMs = 0
        let laneClock = ManualLaneClock()
        let createdAt: CFAbsoluteTime = 1_000
        let engine = Self.engineFixture(
            monitors: [monitor], config: config, clock: { createdAt }, laneClock: laneClock.clock)
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let pid: pid_t = 997_450
        let id: WindowId = 997_451
        let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid, createdAt: createdAt)
        record.offScreen = false
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
            columns: [[id]], focused: id)
        engine.focusedWindowID = id
        guard let target = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[id] else {
            return check(false, "young clamped fixture: the window has a tile")
        }
        let enforced = Box(
            x: target.x, y: target.y, width: target.width - 16, height: target.height - 24)
        let lock = NSLock()
        var writes = 0
        SelfTest.scriptedWriter(of: engine).write = { attribute, written, _ in
            guard written.windowID == id else { return true }
            if attribute == .size {
                lock.lock()
                writes += 1
                lock.unlock()
            }
            return true
        }
        SelfTest.scriptedWriter(of: engine).frames = { requested in
            requested.contains(id) ? [id: enforced] : [:]
        }
        defer {
            SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false }
            SelfTest.scriptedWriter(of: engine).frames = { _ in [:] }
            engine.applier.forget(pid: pid)
            ApplicationLane.retire(pid: pid)
        }
        engine.relayout(monitor: monitor, animated: false)
        SelfTest.drain(pids: [pid])
        var steps = 0
        while steps < 12, SelfTest.step(laneClock, pids: [pid]) { steps += 1 }
        SelfTest.drain(pids: [pid])
        lock.lock()
        let writeCount = writes
        lock.unlock()
        check(
            writeCount == InteractionLatencyPolicy.frameVerificationRewrites + 1,
            "verification: a young window clamped to another size stops after the rewrite budget (writes \(writeCount), steps \(steps))"
        )
        check(
            engine.applier.isConstrained(id, frame: target)
                && !engine.applier.unsettledWrites().verifying.contains(id),
            "verification: the clamped young frame is accepted and no probe remains armed"
        )
    }

    mutating func framePublicationDoesNotExposeStaleSize() {
        let record = WindowRecord(
            windowID: 9_000,
            pid: 302,
            ownerName: "publication-order-test",
            title: "",
            classification: .tiled,
            frame: Box(x: -842, y: 1060, width: 843, height: 768)
        )
        var attributes: [WriteAttribute] = []
        let applied = FrameApplier.applyNow(
            record,
            Box(x: 10, y: 48, width: 843, height: 1054),
            previous: record.frame
        ) { attribute, _ in
            attributes.append(attribute)
            return true
        }
        check(applied, "frame publication succeeds through the AX boundary")
        check(
            attributes == [.size, .position],
            "resize lands while parked before the window moves on-screen"
        )

        let maximized = Box(x: 8, y: 64, width: 2544, height: 1592)
        let dock = Box(x: 1725, y: 72, width: 827, height: 1576)
        check(
            FrameApplier.anchoredRightMovesFirst(reference: maximized, target: dock),
            "anchored order: a rightward (shrinking) move writes the position first"
        )
        check(
            !FrameApplier.anchoredRightMovesFirst(reference: dock, target: maximized),
            "anchored order: a leftward (growing) move keeps resize-first"
        )
        var unmaximizeOrder: [WriteAttribute] = []
        let unmaximized = FrameApplier.applyNow(
            record,
            dock,
            previous: maximized,
            positionFirst: true
        ) { attribute, _ in
            unmaximizeOrder.append(attribute)
            return true
        }
        check(
            unmaximized
                && unmaximizeOrder == [.position, .size],
            "un-maximize moves the docked window before resizing it"
        )
 var maximizeOrder: [WriteAttribute] = []
        let maximizedApply = FrameApplier.applyNow(
            record,
            maximized,
            previous: dock
        ) { attribute, _ in
            maximizeOrder.append(attribute)
            return true
        }
        check(
            maximizedApply
                && maximizeOrder == [.size, .position],
            "maximize keeps the resize-first default (grows rightward from the dock)"
        )

        var sizeOnlyOrder: [WriteAttribute] = []
        let sizeOnlyApplied = FrameApplier.applyNow(
            record,
            Box(x: 10, y: 48, width: 1200, height: 1054),
            previous: Box(x: 10, y: 48, width: 843, height: 1054)
        ) { attribute, _ in
            sizeOnlyOrder.append(attribute)
            return true
        }
        check(
            sizeOnlyApplied && sizeOnlyOrder == [.size],
            "same-origin resize skips redundant AXPosition write (got \(sizeOnlyOrder))"
        )

        let fullWidth = Box(x: 10, y: 48, width: 1690, height: 1054)
        let restoredHalfWidth = Box(x: 10, y: 48, width: 843, height: 1054)
        check(
            FrameApplier.ownWriteInFlight(
                pending: false, lastWritten: fullWidth, writtenAt: 10,
                observed: restoredHalfWidth, now: 10.1
            ),
            "a differing frame inside the AX landing grace is still our in-flight write"
        )
        check(
            !FrameApplier.ownWriteInFlight(
                pending: false, lastWritten: fullWidth, writtenAt: 10,
                observed: restoredHalfWidth, now: 10.2
            ),
            "an app-restored half-width frame becomes healable after the landing grace"
        )
        check(
            !FrameApplier.ownWriteInFlight(
                pending: false, lastWritten: fullWidth, writtenAt: 10,
                observed: nil, now: 10.2
            ),
            "a completed maximize write cannot suppress a later layout repair"
        )
    }

    mutating func frameApplierFlushContract() {
        let record = WindowRecord(
            windowID: 9_001,
            pid: 303,
            ownerName: "self-test",
            title: "",
            classification: .tiled,
            frame: Box(x: 0, y: 0, width: 100, height: 100)
        )
        let lock = NSLock()
        var calls = 0
        let writer = ScriptedWriter()
        let applier = FrameApplier(writer: writer) { _, _, _, _, _ in
            lock.lock()
            calls += 1
            let succeeds = calls > 1
            lock.unlock()
            return succeeds
        }
        applier.enqueue(record, frame: Box(x: 10, y: 10, width: 100, height: 100))
        applier.flushAndWait()
        lock.lock()
        let appliedCalls = calls
        lock.unlock()
        check(appliedCalls == 2, "flush retries a pending failed target synchronously before return")
        check(!applier.hasPendingWork, "flush returns with no queued, active or delayed retry")
        // The fixture moves the window without resizing it: one call a write.
        let defaultTimeout = Double(InteractionLatencyPolicy.axMessagingTimeoutSeconds)
        check(
            writer.callTimeouts.map(\.1)
                == [Double(InteractionLatencyPolicy.frameCallTimeout(callCount: 1)), defaultTimeout],
            "flush: the write a flush makes runs under the default timeout, the write before it having given it back; set=\(Self.shown(writer.callTimeouts))"
        )
        applier.forget(pid: record.pid)
        ApplicationLane.retire(pid: record.pid)
    }

    mutating func frameApplierSchedulingContracts() {
        func record(_ id: WindowId, pid: pid_t, x: Double) -> WindowRecord {
            return WindowRecord(
                windowID: id,
                pid: pid,
                ownerName: "scheduler-test",
                title: "",
                classification: .tiled,
                frame: Box(x: x, y: 0, width: 100, height: 100)
            )
        }

        let pid: pid_t = 401
        let laneGate = DispatchSemaphore(value: 0)
        ApplicationLane.of(pid: pid).async { laneGate.wait() }
        let callsLock = NSLock()
        var calls: [(WindowId, Box)] = []
        let latestApplier = FrameApplier(writer: ScriptedWriter()) { item, frame, _, _, _ in
            callsLock.lock(); calls.append((item.windowID, frame)); callsLock.unlock()
            return true
        }
        let right = record(4_002, pid: pid, x: 500)
        let left = record(4_001, pid: pid, x: 0)
        latestApplier.enqueue(right, frame: Box(x: 900, y: 0, width: 100, height: 100))
        latestApplier.enqueue(left, frame: Box(x: 0, y: 0, width: 100, height: 100))
        latestApplier.enqueue(right, frame: Box(x: 500, y: 0, width: 100, height: 100))
        laneGate.signal()
        latestApplier.flushAndWait()
        callsLock.lock(); let latestCalls = calls; callsLock.unlock()
        check(latestCalls.map(\.0) == [left.windowID, right.windowID], "same-PID drain is ordered and coalesces superseded targets")
        check(latestCalls.last?.1.x == 500, "latest target, never the superseded frame, is published")
        latestApplier.forget(pid: pid)
        ApplicationLane.retire(pid: pid)

        let burstPID: pid_t = 403
        let burstGate = DispatchSemaphore(value: 0)
        let burstDone = DispatchSemaphore(value: 0)
        ApplicationLane.of(pid: burstPID).async { burstGate.wait() }
        let burstRecords = (0..<3).map { record(WindowId(4_010 + $0), pid: burstPID, x: Double($0 * 200)) }
        let burstLock = NSLock()
        var burstCalls: [WindowId] = []
        var burstFrames: [WindowId: Box] = [:]
        var generation = 0
        var burstApplier: FrameApplier!
        burstApplier = FrameApplier(writer: ScriptedWriter()) { item, frame, _, _, _ in
            burstLock.lock()
            burstCalls.append(item.windowID)
            burstFrames[item.windowID] = frame
            burstLock.unlock()
            if item.windowID == burstRecords[0].windowID, generation < 5 {
                generation += 1
                for (index, candidate) in burstRecords.enumerated() {
                    burstApplier.enqueue(candidate,
                        frame: Box(x: Double(index * 200 + generation * 10), y: 0, width: 100, height: 100),
                        verifiable: false)
                }
            }
            if item.windowID == burstRecords[2].windowID, frame.x == 450 { burstDone.signal() }
            return true
        }
        for (index, candidate) in burstRecords.enumerated() {
            burstApplier.enqueue(candidate, frame: Box(x: Double(index * 200), y: 0, width: 100, height: 100),
                                 verifiable: false)
        }
        burstGate.signal()
        let burstFinished = burstDone.wait(timeout: .now() + 2) == .success
        burstApplier.flushAndWait()
        burstLock.lock()
        let observedBurst = burstCalls
        let finalBurstFrames = burstFrames
        burstLock.unlock()
        check(burstFinished, "continuous pan: latest targets eventually land")
        check(burstRecords.enumerated().allSatisfy { index, candidate in
            finalBurstFrames[candidate.windowID]?.x == Double(index * 200 + 50)
        }, "continuous pan: every window lands at the newest target without stale replay")
        check(Set(observedBurst.prefix(3)).count == 3,
              "continuous pan: all same-app windows advance in the first drain, not only after the burst (calls=\(observedBurst))")
        burstApplier.forget(pid: burstPID)
        ApplicationLane.retire(pid: burstPID)
        burstApplier = nil

        for direction in [-1, 1] {
            for retarget in [false, true] {
                let overlapPID: pid_t = 404
                let gate = DispatchSemaphore(value: 0)
                let done = DispatchSemaphore(value: 0)
                ApplicationLane.of(pid: overlapPID).async { gate.wait() }
                let pair = [record(4_020, pid: overlapPID, x: 0), record(4_021, pid: overlapPID, x: 108)]
                var physical = Dictionary(uniqueKeysWithValues: pair.map { ($0.windowID, $0.frame) })
                var overlaps = 0
                var writes = 0
                var mover: FrameApplier!
                let distance = Double(direction * 40)
                mover = FrameApplier(writer: ScriptedWriter()) { item, frame, _, _, _ in
                    physical[item.windowID] = frame
                    writes += 1
                    if physical[pair[0].windowID]!.overlaps(physical[pair[1].windowID]!) { overlaps += 1 }
                    if retarget, writes == 1 {
                        for candidate in pair {
                            mover.enqueue(candidate,
                                frame: Box(x: candidate.frame.x + distance * 2, y: 0, width: 100, height: 100),
                                verifiable: false)
                        }
                    }
                    let finalDistance = distance * (retarget ? 2 : 1)
                    if pair.allSatisfy({ physical[$0.windowID]!.x == $0.frame.x + finalDistance }) { done.signal() }
                    return true
                }
                for candidate in pair {
                    mover.enqueue(candidate,
                        frame: Box(x: candidate.frame.x + distance, y: 0, width: 100, height: 100),
                        verifiable: false)
                }
                gate.signal()
                let finished = done.wait(timeout: .now() + 2) == .success
                mover.flushAndWait()
                check(finished, "pan overlap fixture reaches latest positions")
                check(overlaps == 0,
                      "pan writes never overlap adjacent windows (direction=\(direction), retarget=\(retarget), overlaps=\(overlaps))")
                mover.forget(pid: overlapPID)
                ApplicationLane.retire(pid: overlapPID)
                mover = nil
            }
        }

        let retiredPID: pid_t = 405
        let retiredGate = DispatchSemaphore(value: 0)
        let retiredDone = DispatchSemaphore(value: 0)
        ApplicationLane.of(pid: retiredPID).async { retiredGate.wait() }
        let retiring = [record(4_030, pid: retiredPID, x: 0), record(4_031, pid: retiredPID, x: 108)]
        var retiredWrites: [Double] = []
        var retiringApplier: FrameApplier!
        retiringApplier = FrameApplier(writer: ScriptedWriter()) { item, frame, _, _, _ in
            if item.windowID == retiring[0].windowID {
                retiringApplier.enqueue(retiring[1], frame: Box(x: 200, y: 0, width: 100, height: 100), verifiable: false)
                retiringApplier.cancelPending(windowIDs: [retiring[1].windowID])
                retiringApplier.enqueue(retiring[1], frame: Box(x: 300, y: 0, width: 100, height: 100), verifiable: false)
            } else {
                retiredWrites.append(frame.x)
                if frame.x == 300 { retiredDone.signal() }
            }
            return true
        }
        for candidate in retiring {
            retiringApplier.enqueue(candidate, frame: Box(x: candidate.frame.x - 10, y: 0, width: 100, height: 100), verifiable: false)
        }
        retiredGate.signal()
        let retirementFinished = retiredDone.wait(timeout: .now() + 2) == .success
        retiringApplier.flushAndWait()
        check(retirementFinished && retiredWrites == [300], "coherent pan batch never writes a retired context's snapshot")
        retiringApplier.forget(pid: retiredPID)
        ApplicationLane.retire(pid: retiredPID)
        retiringApplier = nil

        let forgottenPID: pid_t = 402
        let forgottenGate = DispatchSemaphore(value: 0)
        ApplicationLane.of(pid: forgottenPID).async { forgottenGate.wait() }
        let forgottenLock = NSLock()
        var forgottenCalls = 0
        let forgottenApplier = FrameApplier(writer: ScriptedWriter()) { _, _, _, _, _ in
            forgottenLock.lock(); forgottenCalls += 1; forgottenLock.unlock()
            return true
        }
        let forgotten = record(4_003, pid: forgottenPID, x: 0)
        forgottenApplier.enqueue(forgotten, frame: Box(x: 10, y: 0, width: 100, height: 100))
        forgottenApplier.forget(window: forgotten.windowID)
        forgottenGate.signal()
        forgottenApplier.flushAndWait()
        forgottenLock.lock(); let callsAfterForget = forgottenCalls; forgottenLock.unlock()
        check(callsAfterForget == 0, "window teardown removes queued targets before the PID exits")
        check(!forgottenApplier.hasPendingWork, "window teardown clears publication caches")
        forgottenApplier.forget(pid: forgottenPID)
        ApplicationLane.retire(pid: forgottenPID)

        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let parallelApplier = FrameApplier(writer: ScriptedWriter()) { _, _, _, _, _ in
            entered.signal()
            release.wait()
            return true
        }
        parallelApplier.enqueue(record(4_101, pid: 411, x: 0), frame: Box(x: 10, y: 0, width: 100, height: 100))
        parallelApplier.enqueue(record(4_201, pid: 412, x: 0), frame: Box(x: 20, y: 0, width: 100, height: 100))
        let firstEntered = entered.wait(timeout: .now() + 1) == .success
        let secondEntered = entered.wait(timeout: .now() + 1) == .success
        check(firstEntered && secondEntered, "different PIDs publish without serial head-of-line blocking")
        release.signal(); release.signal()
        parallelApplier.flushAndWait()
        let refused = Box(x: 30, y: 0, width: 100, height: 100)
        parallelApplier.accept(4_101, infeasible: refused)
        parallelApplier.accept(4_201, infeasible: refused)
        parallelApplier.forget(pid: 411)
        check(!parallelApplier.isConstrained(4_101, frame: refused)
              && parallelApplier.isConstrained(4_201, frame: refused),
              "process teardown clears only its own frame constraints")
        parallelApplier.forget(pid: 412)
        check(parallelApplier.acceptedConstraints().isEmpty,
              "recycled window IDs inherit no constraints after both processes exit")
        ApplicationLane.retire(pid: 411); ApplicationLane.retire(pid: 412)

        let retryPID: pid_t = 421
        let retryClock = ManualLaneClock()
        let retryGate = DispatchSemaphore(value: 0)
        ApplicationLane.of(pid: retryPID).async { retryGate.wait() }
        let retryLock = NSLock()
        var attempts: [WindowId: Int] = [:]
        var quickRetryObserved = false
        var slowAttemptsAtQuickRetry: Int?
        let slowID: WindowId = 4_301
        let quickID: WindowId = 4_302
        let retryApplier = FrameApplier(writer: ScriptedWriter(), applyFrame: { item, _, _, _, _ in
            retryLock.lock()
            attempts[item.windowID, default: 0] += 1
            let count = attempts[item.windowID, default: 0]
            if item.windowID == quickID, count == 2 {
                quickRetryObserved = true
                slowAttemptsAtQuickRetry = attempts[slowID, default: 0]
            }
            retryLock.unlock()
            return item.windowID == quickID && count >= 2
        }, clock: retryClock.clock)
        retryApplier.enqueue(record(slowID, pid: retryPID, x: 0), frame: Box(x: 10, y: 0, width: 100, height: 100))
        retryApplier.enqueue(record(quickID, pid: retryPID, x: 100), frame: Box(x: 110, y: 0, width: 100, height: 100))
        retryGate.signal()
        Self.drain(pids: [retryPID])
        while true {
            retryLock.lock(); let done = quickRetryObserved; retryLock.unlock()
            if done { break }
            if !Self.step(retryClock, pids: [retryPID]) { break }
        }
        retryLock.lock()
        let quickObserved = quickRetryObserved
        let slowCount = slowAttemptsAtQuickRetry
        retryLock.unlock()
        check(
            quickObserved && (slowCount ?? Int.max) <= 2,
            "a first retry is not promoted behind another window's recovery cadence"
        )
        retryApplier.forget(pid: retryPID)
        ApplicationLane.retire(pid: retryPID)
    }

    mutating func frameVerificationContracts() {
        let target = Box(x: 8, y: 64, width: 1268, height: 1592)
        check(
            FrameApplier.verificationMatch(target, Box(x: 8.5, y: 63.2, width: 1267.4, height: 1591.3)),
            "verification: sub-pixel and 1 px deviations count as landed"
        )
        check(
            !FrameApplier.verificationMatch(target, Box(x: 8, y: 64, width: 1200, height: 1592)),
            "verification: a min-size clamp (width 1200 vs 1268) is a mismatch"
        )

        func record(_ id: WindowId, pid: pid_t) -> WindowRecord {
            return WindowRecord(
                windowID: id,
                pid: pid,
                ownerName: "verify-test",
                title: "",
                classification: .tiled,
                frame: Box(x: 0, y: 0, width: 100, height: 100)
            )
        }

        let pid: pid_t = 441
        let id: WindowId = 4_401
        let wanted = Box(x: 10, y: 10, width: 100, height: 100)
        let enforced = Box(x: 10, y: 10, width: 400, height: 100)
        let callsLock = NSLock()
        var calls = 0
        let writer = ScriptedWriter()
        let verificationClock = ManualLaneClock()
        let applier = FrameApplier(writer: writer, applyFrame: { _, _, _, _, _ in
            callsLock.lock(); calls += 1; callsLock.unlock()
            return true
        }, clock: verificationClock.clock)
        writer.frames = { [enforced] ids in
            ids.reduce(into: [WindowId: Box]()) { result, id in result[id] = enforced }
        }
        let mismatchesLock = NSLock()
        var mismatches: [(WindowId, Box, Box)] = []
        applier.onFrameMismatch = { id, target, observed in
            mismatchesLock.lock()
            mismatches.append((id, target, observed))
            mismatchesLock.unlock()
        }

        applier.enqueue(record(id, pid: pid), frame: wanted)
        Self.settle(verificationClock, pids: [pid])
        mismatchesLock.lock()
        let reportCount = mismatches.count
        let firstReport = mismatches.first
        mismatchesLock.unlock()
        check(
            reportCount == InteractionLatencyPolicy.frameVerificationRewrites + 1,
            "verification: the ladder reports exactly the budgeted mismatch probes"
        )
        check(
            firstReport.map { $0.1 == wanted && $0.2 == enforced } == true,
            "verification: reports carry the written target and the app's enforced frame"
        )

        applier.accept(id, infeasible: wanted)
        check(
            applier.isConstrained(id, frame: wanted) && !applier.isConstrained(id, frame: Box(x: 0, y: 0, width: 100, height: 100)),
            "verification: the constraint applies only to the infeasible target"
        )
        callsLock.lock(); let callsBeforeSkip = calls; callsLock.unlock()
        applier.enqueue(record(id, pid: pid), frame: wanted)
        applier.enqueue(record(id, pid: pid), frame: Box(x: 10, y: 10, width: 500, height: 100))
        applier.flushAndWait()
        callsLock.lock(); let callsAfter = calls; callsLock.unlock()
        check(
            callsAfter == callsBeforeSkip + 1,
            "verification: an accepted constraint skips the identical frame and retries a different one"
        )
        applier.forget(pid: pid)
        ApplicationLane.retire(pid: pid)

        check(
            Engine.mismatchRewriteForcesSize(
                target: Box(x: 2568, y: -1040, width: 1908, height: 2144),
                observed: Box(x: 2568, y: -1040, width: 1908, height: 1600)
            ),
            "verification: a size mismatch forces the size rewrite"
        )
        check(
            !Engine.mismatchRewriteForcesSize(
                target: Box(x: 8, y: 64, width: 1268, height: 1592),
                observed: Box(x: 12, y: 64, width: 1268, height: 1592)
            ),
            "verification: a position-only mismatch keeps the cheap rewrite"
        )
        var wroteSizeAttribute = false
        var wrotePositionAttribute = false
        var forcedOrder: [WriteAttribute] = []
        _ = FrameApplier.applyNow(
            record(id, pid: pid),
            wanted,
            previous: wanted,
            positionFirst: true,
            forceSize: true,
            setAttribute: { attribute, _ in
                if attribute == .size { wroteSizeAttribute = true }
                if attribute == .position { wrotePositionAttribute = true }
                forcedOrder.append(attribute)
                return true
            }
        )
        check(
            wroteSizeAttribute && wrotePositionAttribute,
            "verification: a forced rewrite writes kAXSize even when the reference matches the target"
        )
        check(
            forcedOrder == [.position, .size],
            "verification: a rewrite flagged position first moves the window before it writes the size, so AppKit fits it to the display it landed on"
        )
        wroteSizeAttribute = false
        _ = FrameApplier.applyNow(
            record(id, pid: pid),
            wanted,
            previous: wanted,
            setAttribute: { attribute, _ in
                if attribute == .size { wroteSizeAttribute = true }
                return true
            }
        )
        check(
            !wroteSizeAttribute,
            "verification: without the force the reference-matching size write stays skipped"
        )
        let forcedFlagsLock = NSLock()
        var forcedFlags: [Bool] = []
        let forcedPid: pid_t = 442
        let forcedApplier = FrameApplier(writer: ScriptedWriter()) { _, _, _, _, forced in
            forcedFlagsLock.lock(); forcedFlags.append(forced); forcedFlagsLock.unlock()
            return true
        }
        forcedApplier.enqueue(record(WindowId(4_402), pid: forcedPid), frame: wanted, forceSize: true)
        forcedApplier.flushAndWait()
        forcedFlagsLock.lock(); let sawForcedWrite = forcedFlags.contains(true); forcedFlagsLock.unlock()
        check(
            sawForcedWrite,
            "verification: enqueued force-size rewrites reach the AX write boundary flagged"
        )
        forcedApplier.forget(pid: forcedPid)
        ApplicationLane.retire(pid: forcedPid)

        let repeatedPid: pid_t = 444
        let repeatedID: WindowId = 4_404
        let repeatedFlagsLock = NSLock()
        var repeatedFlags: [(forced: Bool, positionFirst: Bool)] = []
        let repeatedApplier = FrameApplier(writer: ScriptedWriter()) { _, _, _, positionFirst, forced in
            repeatedFlagsLock.lock(); repeatedFlags.append((forced, positionFirst)); repeatedFlagsLock.unlock()
            return true
        }
        let repeatedRecord = record(repeatedID, pid: repeatedPid)
        // The lane is held, so the first write waits in `desired` until the second has superseded it.
        let repeatedHeld = DispatchSemaphore(value: 0)
        let repeatedGo = DispatchSemaphore(value: 0)
        ApplicationLane.of(pid: repeatedPid).async {
            repeatedHeld.signal()
            _ = repeatedGo.wait(timeout: .now() + 5)
        }
        check(repeatedHeld.wait(timeout: .now() + 2) == .success, "verification: the lane is held for the pair")
        repeatedApplier.enqueue(repeatedRecord, frame: wanted, forceSize: true, positionFirst: true)
        repeatedApplier.enqueue(repeatedRecord, frame: wanted)
        repeatedGo.signal()
        repeatedApplier.flushAndWait()
        repeatedFlagsLock.lock(); let repeated = repeatedFlags; repeatedFlagsLock.unlock()
        check(
            repeated.count == 1 && repeated.first?.forced == true && repeated.first?.positionFirst == true,
            "verification: a later write of the same frame waiting in the lane keeps the forced size and its order (\(repeated.count) writes)"
        )
        repeatedApplier.forget(pid: repeatedPid)
        ApplicationLane.retire(pid: repeatedPid)

        // The lane takes both writes, then holds on the first: the second write of `handed` that
        // follows cancels the first before the lane checks it. The one that supersedes it writes
        // the same frame and carries the forced size and the order.
        let handedPid: pid_t = 446
        let holderFrame = Box(x: 40, y: 40, width: 400, height: 300)
        let handedFrame = Box(x: 60, y: 60, width: 500, height: 400)
        let laneHeld = DispatchSemaphore(value: 0)
        let laneGo = DispatchSemaphore(value: 0)
        let handedLock = NSLock()
        var handedFlags: [(forced: Bool, positionFirst: Bool)] = []
        let handedApplier = FrameApplier(writer: ScriptedWriter()) { _, frame, _, positionFirst, forced in
            if frame == holderFrame {
                laneHeld.signal()
                _ = laneGo.wait(timeout: .now() + 5)
            } else {
                handedLock.lock(); handedFlags.append((forced, positionFirst)); handedLock.unlock()
            }
            return true
        }
        handedApplier.enqueue(record(WindowId(4_410), pid: handedPid), frame: holderFrame)
        handedApplier.enqueue(
            record(WindowId(4_411), pid: handedPid), frame: handedFrame, forceSize: true, positionFirst: true
        )
        let held = laneHeld.wait(timeout: .now() + 5) == .success
        handedApplier.enqueue(record(WindowId(4_411), pid: handedPid), frame: handedFrame)
        laneGo.signal()
        handedApplier.flushAndWait()
        handedLock.lock(); let handedWrites = handedFlags; handedLock.unlock()
        check(
            held && handedWrites.count == 1 && handedWrites.first?.forced == true
                && handedWrites.first?.positionFirst == true,
            "verification: a write superseded after the lane took it hands its forced size and order to the write that supersedes it (lane held: \(held), \(handedWrites.count) writes)"
        )
        handedApplier.forget(pid: handedPid)
        ApplicationLane.retire(pid: handedPid)

        let glidingPid: pid_t = 445
        let glidingID: WindowId = 4_405
        let glideLock = NSLock()
        var glideFrames: [(x: Double, forced: Bool, positionFirst: Bool)] = []
        let laneBusy = DispatchSemaphore(value: 0)
        let laneRelease = DispatchSemaphore(value: 0)
        let glidingApplier = FrameApplier(writer: ScriptedWriter()) { _, frame, _, positionFirst, forced in
            if frame.x == 10 {
                laneBusy.signal()
                laneRelease.wait()
            }
            glideLock.lock(); glideFrames.append((frame.x, forced, positionFirst)); glideLock.unlock()
            return true
        }
        let glidingRecord = record(glidingID, pid: glidingPid)
        glidingApplier.stream(glidingRecord, frame: Box(x: 10, y: 0, width: 500, height: 800))
        _ = laneBusy.wait(timeout: .now() + 2)
        glidingApplier.stream(glidingRecord, frame: Box(x: 20, y: 0, width: 500, height: 800), forceSize: true)
        glidingApplier.stream(glidingRecord, frame: Box(x: 30, y: 0, width: 500, height: 800))
        glidingApplier.stream(glidingRecord, frame: Box(x: 40, y: 0, width: 500, height: 800))
        laneRelease.signal()
        glidingApplier.flushAndWait()
        glideLock.lock(); let glided = glideFrames; glideLock.unlock()
        check(
            glided.count == 2 && glided.last?.x == 40 && glided.last?.forced == true && glided.last?.positionFirst == true,
            "verification: a glide frame superseded before its forced size was written passes the size on to the newest frame (\(glided.map { Int($0.x) }))"
        )
        glidingApplier.forget(pid: glidingPid)
        ApplicationLane.retire(pid: glidingPid)

        let stalePid: pid_t = 443
        let staleID: WindowId = 4_403
        let staleEntered = DispatchSemaphore(value: 0)
        let staleRelease = DispatchSemaphore(value: 0)
        let staleWriter = ScriptedWriter()
        let staleClock = ManualLaneClock()
        let staleApplier = FrameApplier(writer: staleWriter, applyFrame: { _, _, _, _, _ in
            staleEntered.signal()
            staleRelease.wait()
            return true
        }, clock: staleClock.clock)
        staleWriter.frames = { _ in
            [staleID: Box(x: 10, y: 10, width: 100, height: 71)]
        }
        let staleReportLock = NSLock()
        var staleReports = 0
        staleApplier.onFrameMismatch = { _, _, _ in
            staleReportLock.lock(); staleReports += 1; staleReportLock.unlock()
        }
        staleApplier.enqueue(record(staleID, pid: stalePid), frame: wanted)
        check(
            staleEntered.wait(timeout: .now() + 1) == .success,
            "stale-write setup: the placement write is in flight"
        )
        staleApplier.enqueue(record(staleID, pid: stalePid), frame: wanted)
        staleRelease.signal()
        Self.settle(staleClock, pids: [stalePid])
        staleReportLock.lock()
        let staleProbed = staleReports >= 1
        staleReportLock.unlock()
        check(
            staleProbed,
            "verification: a superseded-ticket success still arms the probe"
        )
        staleApplier.flushAndWait()
        staleApplier.forget(pid: stalePid)
        ApplicationLane.retire(pid: stalePid)

        check(
            WindowChangeInterpreter.shouldScheduleReassert(
                id: 1, isTiled: true, assigned: true, windowAge: 5, dragging: false
            ),
            "reassert: an assigned tiled window re-asserts its target"
        )
        check(
            !WindowChangeInterpreter.shouldScheduleReassert(
                id: 1, isTiled: false, assigned: true, windowAge: 5, dragging: false
            ),
            "reassert: floating frames are app-owned"
        )
        check(
            !WindowChangeInterpreter.shouldScheduleReassert(
                id: 1, isTiled: true, assigned: true, windowAge: 0.1, dragging: false
            ),
            "reassert: young windows belong to the entrance re-assert"
        )
        check(
            !WindowChangeInterpreter.shouldScheduleReassert(
                id: 1, isTiled: true, assigned: true, windowAge: 5, dragging: true
            ),
            "reassert: never fight the user's hand"
        )
        check(
            !WindowChangeInterpreter.shouldScheduleReassert(
                id: 1, isTiled: true, assigned: false, windowAge: 5, dragging: false
            ),
            "reassert: unassigned windows have no model target"
        )
    }

    /// A frame write names the timeout its calls run under and gives the default back afterwards,
    /// for a publication and for a glide's frame alike.
    mutating func aWriteRunsUnderItsCallTimeout() {
        let pid: pid_t = 998_970
        let id: WindowId = 998_971
        let record = WindowRecord(
            windowID: id, pid: pid,
            ownerName: "call timeout fixture", title: "", classification: .tiled,
            frame: Box(x: 0, y: 0, width: 400, height: 300)
        )
        let writer = ScriptedWriter()
        let lock = NSLock()
        var timeoutsAtWrite: [Double] = []
        writer.write = { _, written, _ in
            guard written.windowID == id else { return true }
            lock.lock()
            timeoutsAtWrite.append(writer.callTimeouts.last!.1)
            lock.unlock()
            return true
        }
        let applier = FrameApplier(writer: writer)
        defer {
            applier.forget(pid: pid)
            ApplicationLane.retire(pid: pid)
        }
        // A publication of a new size is two calls, the size and the position; a glide's frame that
        // keeps its size is one.
        let twoCalls = Double(InteractionLatencyPolicy.frameCallTimeout(callCount: 2))
        let oneCall = Double(InteractionLatencyPolicy.frameCallTimeout(callCount: 1))
        let defaultTimeout = Double(InteractionLatencyPolicy.axMessagingTimeoutSeconds)

        applier.enqueue(record, frame: Box(x: 40, y: 40, width: 500, height: 400))
        Self.pumpRunLoop { !applier.hasPendingWork }
        ApplicationLane.of(pid: pid).sync {}
        lock.lock()
        let publicationWrites = timeoutsAtWrite
        lock.unlock()
        check(
            writer.callTimeouts.map(\.1) == [twoCalls, defaultTimeout],
            "write timeout: a publication writes under its calls' shared timeout and gives the default back; set=\(Self.shown(writer.callTimeouts))"
        )
        check(
            publicationWrites == [twoCalls, twoCalls],
            "write timeout: the size and the position are each written while that timeout is set; at write=\(Self.shown(publicationWrites.map { (id, $0) }))"
        )

        applier.stream(record, frame: Box(x: 80, y: 40, width: 500, height: 400))
        Self.pumpRunLoop { writer.callTimeouts.count == 4 }
        ApplicationLane.of(pid: pid).sync {}
        lock.lock()
        let glideWrites = timeoutsAtWrite.dropFirst(publicationWrites.count)
        lock.unlock()
        check(
            writer.callTimeouts.map(\.1) == [twoCalls, defaultTimeout, oneCall, defaultTimeout],
            "write timeout: a glide's frame writes under its one call's timeout and gives the default back; set=\(Self.shown(writer.callTimeouts))"
        )
        check(
            Array(glideWrites) == [oneCall],
            "write timeout: a glide's frame is moved while its call timeout is set; at write=\(Self.shown(Array(glideWrites).map { (id, $0) }))"
        )
    }

    /// A retired lane lets what it queued finish and takes no more work; the next ask makes a new one.
    mutating func aRetiredLaneTakesNoMoreWork() {
        let pid: pid_t = 998_980
        let lane = ApplicationLane.of(pid: pid)
        let queued = DispatchSemaphore(value: 0)
        lane.async { queued.signal() }
        ApplicationLane.retire(pid: pid)
        check(queued.wait(timeout: .now() + 2) == .success, "retired lane: what it had queued still runs")

        // A block the lane accepted would run before the barrier; one it refused never runs.
        let lock = NSLock()
        var lateRuns = 0
        lane.async {
            lock.lock()
            lateRuns += 1
            lock.unlock()
        }
        lane.asyncAfter(deadline: .now(), execute: DispatchWorkItem {
            lock.lock()
            lateRuns += 1
            lock.unlock()
        })
        lane.sync {}
        lock.lock()
        let refused = lateRuns
        lock.unlock()
        check(refused == 0, "retired lane: work queued after the retire never runs")

        let next = ApplicationLane.of(pid: pid)
        check(next !== lane, "retired lane: the next ask makes a new lane")
        next.async {
            lock.lock()
            lateRuns += 1
            lock.unlock()
        }
        next.sync {}
        lock.lock()
        let taken = lateRuns
        lock.unlock()
        check(taken == 1, "retired lane: the new lane takes work")
        ApplicationLane.retire(pid: pid)
        #if DEBUG
        check(!ApplicationLane.isLive(pid: pid), "retired lane: retiring the new lane empties the registry")
        #endif
    }

    /// Retiring a lane returns at once: the thread that retires, the main thread in the daemon,
    /// does not wait for the AX calls the lane still has queued.
    mutating func retiringALaneDoesNotWaitForItsQueue() {
        let pid: pid_t = 998_981
        let lane = ApplicationLane.of(pid: pid)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let retired = DispatchSemaphore(value: 0)
        lane.async {
            entered.signal()
            release.wait()
        }
        check(entered.wait(timeout: .now() + 2) == .success, "retire: the lane is inside a queued call")
        DispatchQueue.global(qos: .userInitiated).async {
            ApplicationLane.retire(pid: pid)
            retired.signal()
        }
        check(
            retired.wait(timeout: .now() + 2) == .success,
            "retire: retiring a lane does not wait for the call it has in flight"
        )
        release.signal()
        lane.sync {}
    }

    private static func shown(_ timeouts: [(WindowId, Double)]) -> String {
        timeouts.map { "\($0.0):\($0.1)" }.joined(separator: " ")
    }

    mutating func observerRegistrationBackoffRules() {
        check(
            WindowObserver.registrationRetryDelay(afterFailures: 0) == 0,
            "observer backoff: no failures means no delay"
        )
        check(
            WindowObserver.registrationRetryDelay(afterFailures: 1) == 2,
            "observer backoff: first failure skips one reconcile cadence"
        )
        check(
            WindowObserver.registrationRetryDelay(afterFailures: 2) == 4,
            "observer backoff: consecutive failures double"
        )
        check(
            WindowObserver.registrationRetryDelay(afterFailures: 3) == 8,
            "observer backoff: consecutive failures double"
        )
        check(
            WindowObserver.registrationRetryDelay(afterFailures: 10) == 30,
            "observer backoff: ceiling at 30 s"
        )
        let delays = (1...10).map { WindowObserver.registrationRetryDelay(afterFailures: $0) }
        check(
            delays == delays.sorted() && delays.allSatisfy { $0 <= 30 },
            "observer backoff: monotonic and bounded"
        )
    }

    mutating func panInputLatencyDecisions() {
        let animatedFirstFrame = Double(InteractionLatencyPolicy.framePublicationBudgetSeconds)
            + InteractionLatencyPolicy.schedulerSlackSeconds
        check(
            animatedFirstFrame <= InteractionLatencyPolicy.endToEndSeconds + 0.000001,
            "an animated command's first interpolated frame lands inside the end-to-end budget"
        )
        check(
            near(InteractionLatencyPolicy.maximumAnimationDurationMs, 100),
            "animation glide cap is 100 ms"
        )
        check(
            near(Config.maximumAnimationDurationMs, InteractionLatencyPolicy.maximumAnimationDurationMs),
            "the longest animation a key may ask for is the policy's glide cap"
        )
        let late = BezierCurve.default().value(0.6)
        check(late > 0.95, "default bezier is front-loaded (60% of time covers >95% of distance)")
        let trailingPanPath = InteractionLatencyPolicy.inputBatchInterval
            + InteractionLatencyPolicy.panTrailingDelay
            + Double(InteractionLatencyPolicy.framePublicationBudgetSeconds)
            + InteractionLatencyPolicy.schedulerSlackSeconds
        check(
            trailingPanPath <= InteractionLatencyPolicy.endToEndSeconds + 0.000001,
            "input, trailing deferral, publication and slack stay inside the end-to-end budget"
        )
        let progressPanPath = InteractionLatencyPolicy.inputBatchInterval
            + InteractionLatencyPolicy.panProgressInterval
            + Double(InteractionLatencyPolicy.framePublicationBudgetSeconds)
            + InteractionLatencyPolicy.schedulerSlackSeconds
        check(
            progressPanPath <= InteractionLatencyPolicy.endToEndSeconds + 0.000001,
            "sustained pan publication follows the same complete budget path"
        )
        check(
            Engine.PanSettle.trailingDelay <= 0.0451,
            "pan budget: input batch + trailing publish stays inside the perception budget"
        )
        check(
            Engine.PanSettle.maxBurstProgress <= 0.0451,
            "pan budget: sustained-scroll progress publishes keep every step inside the budget"
        )

        check(
            InteractionLatencyPolicy.axMessagingTimeoutSeconds <= 0.02,
            "AX budget: one busy app fails fast enough to preserve the 100 ms publication budget"
        )
        let floor = InteractionLatencyPolicy.axCallTimeoutFloorSeconds
        let budget = Float(InteractionLatencyPolicy.framePublicationBudgetSeconds)
        for callCount in [1, 2, 3, 6, 20] {
            let timeout = InteractionLatencyPolicy.frameCallTimeout(callCount: callCount)
            check(
                timeout <= InteractionLatencyPolicy.axMessagingTimeoutSeconds,
                "same-PID per-call timeout never exceeds the messaging cap"
            )
            check(timeout >= floor, "same-PID per-call timeout keeps the healthy-write floor")
            if budget / Float(callCount) >= floor {
                check(
                    timeout * Float(callCount) <= budget + 0.0001,
                    "same-PID serial calls share one bounded publication budget above the floor"
                )
            } else {
                check(
                    near(Double(timeout), Double(floor)),
                    "below the share floor the timeout clamps to the floor"
                )
            }
        }
        check(
            floor >= 0.008,
            "the healthy-write floor covers measured multi-window write tails (5–8 ms)"
        )
        check(
            ApplicationLane.of(pid: 101) === ApplicationLane.of(pid: 101),
            "AX lanes serialize calls to the same application"
        )
        check(
            ApplicationLane.of(pid: 101) !== ApplicationLane.of(pid: 202),
            "AX lanes let independent applications publish concurrently"
        )
        ApplicationLane.retire(pid: 101)
        ApplicationLane.retire(pid: 202)

        check(InteractionLatencyPolicy.frameRetryDelay(count: 1) == 0.02, "retry: fast lane for the first attempts")
        check(InteractionLatencyPolicy.frameRetryDelay(count: 3) == 0.02, "retry: fast lane up to the drain limit")
        check(InteractionLatencyPolicy.frameRetryDelay(count: 4) == 0.1, "retry: slow backoff lane after the fast lane")
        check(InteractionLatencyPolicy.frameRetryDelay(count: 9) == 0.1, "retry: slow lane up to the hard limit")
        check(InteractionLatencyPolicy.frameRetryDelay(count: 10) == nil, "retry: hard limit reports a permanent failure")

        check(
            Engine.panFocusHandoffNeeded(replacement: 10, focused: 10) == false,
            "pan focus: no handoff when the target is already focused"
        )
        check(
            Engine.panFocusHandoffNeeded(replacement: 11, focused: 10) == true,
            "pan focus: a real focus change hands off"
        )
        check(
            Engine.panFocusHandoffNeeded(replacement: 10, focused: nil) == true,
            "pan focus: nil focus adopts the pointer target"
        )

        check(
            Engine.shouldDeferReconcile(lastInputActivityAt: nil, pendingFrameWrites: true),
            "reconcile defers while frame writes are pending"
        )
        check(
            !Engine.shouldDeferReconcile(lastInputActivityAt: nil, pendingFrameWrites: false),
            "reconcile runs when idle with an empty queue"
        )
        check(
            Engine.shouldDeferReconcile(
                lastInputActivityAt: CFAbsoluteTimeGetCurrent() - 0.1,
                pendingFrameWrites: false
            ),
            "reconcile defers right after input activity"
        )
        check(
            !Engine.shouldDeferReconcile(
                lastInputActivityAt: CFAbsoluteTimeGetCurrent() - 1.0,
                pendingFrameWrites: false
            ),
            "reconcile resumes once input has settled"
        )
    }
}

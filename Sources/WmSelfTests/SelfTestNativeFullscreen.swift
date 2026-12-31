import AppKit
import CoreGraphics
import Foundation
import WmCore
import WmKernel

extension SelfTest {
    static let fullscreenMonitors: [MonitorInfo] = [
        MonitorInfo(
            id: 901,
            workArea: Box(x: 0, y: 58, width: 2560, height: 1382),
            frame: Box(x: 0, y: 0, width: 2560, height: 1440)
        ),
        MonitorInfo(
            id: 902,
            workArea: Box(x: 2560, y: 0, width: 2560, height: 1440),
            frame: Box(x: 2560, y: 0, width: 2560, height: 1440)
        ),
    ]

    mutating func nativeFullscreenShapeRules() {
        let monitors = Self.fullscreenMonitors
        check(
            Engine.fullscreenShaped(Box(x: 0, y: 0, width: 2560, height: 1440), monitors: monitors),
            "shape: a window covering the monitor's full frame (menu bar included) is fullscreen-shaped"
        )
        var config = Config()
        config.outerGap = 8
        for monitor in monitors {
            let engine = Self.isolatedEngine(config: config, monitors: [monitor])
            let maximize = engine.tilingArea(for: monitor)
            check(
                !Engine.fullscreenShaped(maximize, monitors: monitors),
                "shape: the mode-1 maximize target (tilingArea) is not fullscreen-shaped on display \(monitor.id)"
            )
        }
        check(
            Engine.fullscreenShaped(Box(x: 0, y: 0, width: 2560, height: 57), monitors: monitors),
            "shape: the degenerate transition sliver (measured 2560x57) is fullscreen-shaped"
        )
        check(
            !Engine.fullscreenShaped(Box(x: 100, y: 200, width: 400, height: 300), monitors: monitors),
            "shape: a small dialog is not fullscreen-shaped"
        )
        check(
            Engine.fullscreenShaped(Box(x: 2560, y: 0, width: 2560, height: 1440), monitors: monitors),
            "shape: the other monitor's full frame is fullscreen-shaped"
        )
    }

    mutating func nativeFullscreenOnePointOffRule() {
        for monitor in Self.fullscreenMonitors {
            let mFrame = monitor.frame
            let short = Box(x: mFrame.x, y: mFrame.y, width: mFrame.width, height: mFrame.height - 1)
            let offset = Box(x: mFrame.x + 1, y: mFrame.y, width: mFrame.width, height: mFrame.height)
            check(
                Engine.fullscreenShaped(short, monitors: Self.fullscreenMonitors),
                "shape: a frame one point short of the monitor's height is fullscreen-shaped (display \(monitor.id))"
            )
            check(
                Engine.fullscreenShaped(offset, monitors: Self.fullscreenMonitors),
                "shape: a frame offset one point in x is fullscreen-shaped (display \(monitor.id))"
            )
            check(
                Engine.fullscreenFlagDisagrees(
                    flagged: false, composited: true, frame: short, monitors: Self.fullscreenMonitors
                ),
                "backstop: an unflagged one-point-short frame disagrees (display \(monitor.id))"
            )
        }
        var config = Config()
        config.outerGap = 1
        let menuBarless = Self.fullscreenMonitors[1]
        let shapedEngine = Self.isolatedEngine(config: config, monitors: [menuBarless])
        check(
            !Engine.fullscreenShaped(shapedEngine.tilingArea(for: menuBarless), monitors: [menuBarless]),
            "shape: a 1 pt outer gap keeps the mode-1 maximize target out of the fullscreen shape"
        )
        config.outerGap = 0.4
        let fractional = Self.isolatedEngine(config: config, monitors: [menuBarless])
        check(
            !Engine.fullscreenShaped(fractional.tilingArea(for: menuBarless), monitors: [menuBarless]),
            "shape: a sub-point outer gap keeps the mode-1 maximize target out of the fullscreen shape"
        )

        let monitor = MonitorInfo(
            id: 903,
            workArea: Box(x: 100_000, y: 0, width: 2560, height: 1440),
            frame: Box(x: 100_000, y: 0, width: 2560, height: 1440)
        )
        let created = Self.isolatedEngine(config: Config(), monitors: [monitor])
        created.activeSpaceID = 7
        created.spaceOfDisplay = [monitor.id: 7]
        created.stateWriter = StateWriter { _ in true }
        Self.scriptedPlatform(of: created).pointer = { Point(x: monitor.frame.x + 40, y: 120) }
        SelfTest.scriptedPlatform(of: created).nativeFullscreen = { _ in true }
        let id: WindowId = 996_061
        let pid: pid_t = 996_060
        created.windowCreated(
            id,
            draft: NewWindowDraft(
                windowID: id, pid: pid,
                ownerName: "restored-fullscreen", title: "restored", classification: .tiled,
                frame: Box(x: monitor.frame.x, y: 0, width: 2560, height: 1439)
            )
        )
        check(
            created.nativeFullscreenProbes.contains(id),
            "created: a one-point-off restored frame asks the probe on intake"
        )
        let deadline = Date().addingTimeInterval(3)
        while created.catalog.records[id]?.isNativeFullscreen != true, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        check(
            created.catalog.records[id]?.isNativeFullscreen == true,
            "created: the probe's answer flags the restored window"
        )
        created.applier.forget(window: id)
        ApplicationLane.retire(pid: pid)
    }

    mutating func nativeFullscreenShapeBoundRules() {
        let monitors = Self.fullscreenMonitors + [
            MonitorInfo(
                id: 912,
                workArea: Box(x: 5120, y: MonitorInfo.barHeight, width: 2560, height: 1668 - MonitorInfo.barHeight),
                frame: Box(x: 5120, y: 0, width: 2560, height: 1668)
            )
        ]
        for monitor in monitors {
            let mFrame = monitor.frame
            let narrower = Box(x: mFrame.x, y: mFrame.y, width: mFrame.width - 200, height: mFrame.height)
            check(
                Engine.fullscreenShaped(mFrame, monitors: monitors),
                "shape: display \(monitor.id)'s exact frame is fullscreen-shaped"
            )
            let misses: [(String, Box)] = [
                ("x - 2", Box(x: mFrame.x - 2, y: mFrame.y, width: mFrame.width, height: mFrame.height)),
                ("x + 2", Box(x: mFrame.x + 2, y: mFrame.y, width: mFrame.width, height: mFrame.height)),
                ("y - 2", Box(x: mFrame.x, y: mFrame.y - 2, width: mFrame.width, height: mFrame.height)),
                ("y + 2", Box(x: mFrame.x, y: mFrame.y + 2, width: mFrame.width, height: mFrame.height)),
                ("width - 2", Box(x: mFrame.x, y: mFrame.y, width: mFrame.width - 2, height: mFrame.height)),
                ("width + 2", Box(x: mFrame.x, y: mFrame.y, width: mFrame.width + 2, height: mFrame.height)),
                ("height - 2", Box(x: mFrame.x, y: mFrame.y, width: mFrame.width, height: mFrame.height - 2)),
                ("height + 2", Box(x: mFrame.x, y: mFrame.y, width: mFrame.width, height: mFrame.height + 2)),
                ("width - 200", narrower),
                ("width + 200", Box(x: mFrame.x, y: mFrame.y, width: mFrame.width + 200, height: mFrame.height)),
            ]
            for (number, frame) in misses {
                check(
                    !Engine.fullscreenShaped(frame, monitors: monitors),
                    "shape: display \(monitor.id)'s frame with \(number) is not fullscreen-shaped"
                )
            }
            let twoNumbers = [
                Box(x: mFrame.x + 1, y: mFrame.y + 1, width: mFrame.width, height: mFrame.height),
                Box(x: mFrame.x, y: mFrame.y, width: mFrame.width - 1, height: mFrame.height - 1),
            ]
            for frame in twoNumbers {
                check(
                    !Engine.fullscreenShaped(frame, monitors: monitors),
                    "shape: display \(monitor.id)'s frame one point off on two numbers is not fullscreen-shaped"
                )
            }
            check(
                !Engine.fullscreenFlagDisagrees(
                    flagged: false, composited: true, frame: narrower, monitors: monitors
                ),
                "backstop: display \(monitor.id)'s unflagged frame with width - 200 asks nothing"
            )
        }
    }

    mutating func nativeFullscreenMenuBarlessMaximizeRule() {
        let monitor = Self.fullscreenMonitors[1]
        var config = Config()
        config.outerGap = 8
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedPlatform(of: engine).nativeFullscreen = { _ in false }
        let record = Self.fullscreenRecord(
            996_051, pid: 996_050,
            frame: Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 300), space: 7
        )
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[record.windowID]])

        engine.focusedWindowID = record.windowID
        let pins = StaticLayoutPins()
        pins.fillsArea = true
        engine.pins.add(pins)
        pins.pin = LayoutPin(window: record.windowID, solitary: false, releasedByPan: false)
        engine.relayout(monitor: monitor, animated: false)
        let stored = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[record.windowID]
        guard let stored else {
            check(false, "menu-bar-less display: fixture resolves a target for the maximized window")
            return
        }
        check(
            stored == engine.tilingArea(for: monitor),
            "menu-bar-less display: a maximized window's stored target is its tiling area"
        )
        check(
            engine.lastApplied[record.windowID] == stored,
            "menu-bar-less display: the frame written for a maximized window is its tiling area"
        )
        check(
            !record.isNativeFullscreen,
            "menu-bar-less display: a maximized window is never flagged native fullscreen"
        )

        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(
                knownAtScanStart: known, seen: [record.windowID],
                frameUpdates: [record.windowID: stored],
                discovered: [], observedAt: CFAbsoluteTimeGetCurrent(),
                offScreen: [], listed: [record.windowID]
            )
        }
        engine.fullReconcile()
        check(
            engine.nativeFullscreenProbes.isEmpty,
            "menu-bar-less display: the reconcile backstop spends no AXFullScreen read on a maximized window"
        )
        check(
            !record.isNativeFullscreen,
            "menu-bar-less display: the maximize target never flips the flag"
        )
    }

    mutating func nativeFullscreenProbeGateRules() {
        let monitors = Self.fullscreenMonitors
        let slot = Box(x: 8, y: 66, width: 800, height: 600)
        let full = Box(x: 0, y: 0, width: 2560, height: 1440)
        check(
            Engine.shouldProbeNativeFullscreen(flagged: false, frame: full, monitors: monitors),
            "probe gate: an unflagged shaped frame asks (transition entry)"
        )
        check(
            Engine.shouldProbeNativeFullscreen(flagged: true, frame: slot, monitors: monitors),
            "probe gate: a flagged frame asks regardless of shape (the same stream is the exit signal)"
        )
        check(
            !Engine.shouldProbeNativeFullscreen(flagged: false, frame: slot, monitors: monitors),
            "probe gate: the steady state (unflagged, slot-sized) never asks"
        )
        check(
            Engine.fullscreenFlagDisagrees(flagged: false, composited: true, frame: full, monitors: monitors),
            "backstop: unflagged + shaped + composited disagrees (missed entry)"
        )
        check(
            Engine.fullscreenFlagDisagrees(flagged: true, composited: true, frame: slot, monitors: monitors),
            "backstop: flagged + unshaped + composited disagrees (missed exit)"
        )
        check(
            !Engine.fullscreenFlagDisagrees(flagged: false, composited: true, frame: slot, monitors: monitors),
            "backstop: agreement on false asks nothing"
        )
        check(
            !Engine.fullscreenFlagDisagrees(flagged: true, composited: true, frame: full, monitors: monitors),
            "backstop: agreement on true asks nothing"
        )
        check(
            !Engine.fullscreenFlagDisagrees(flagged: true, composited: false, frame: slot, monitors: monitors),
            "backstop: non-composited records never ask (the offScreen proxy owns them)"
        )
        check(
            !Engine.fullscreenFlagDisagrees(flagged: false, composited: false, frame: full, monitors: monitors),
            "backstop: non-composited records never ask, even shaped"
        )
    }

    private static func fullscreenRecord(
        _ id: WindowId,
        pid: pid_t,
        frame: Box,
        space: Int? = nil
    ) -> WindowRecord {
        let record = WindowRecord(
            windowID: id,
            pid: pid,
            ownerName: "Vivaldi",
            title: "",
            classification: .tiled,
            frame: frame
        )
        record.spaceID = space
        return record
    }

    /// The frame event that returns a flagged window to its slot is the exit signal, even though
    /// the slot is the frame the window manager wrote and kept.
    mutating func aFlaggedWindowReturningToItsSlotProbesOnThatFrameEvent() {
        let monitor = Self.isolatedDisplay(953, x: 979_000)
        let engine = Self.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 3
        engine.spaceOfDisplay = [monitor.id: 3]
        let record = Self.fullscreenRecord(953_801, pid: 995_815, frame: Box(), space: 3)
        record.offScreen = false
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[record.windowID]])
        engine.relayout(monitor: monitor, animated: false)
        let slot = engine.lastApplied[record.windowID]!
        engine.setNativeFullscreen(true, id: record.windowID)
        let platform = SelfTest.scriptedPlatform(of: engine)
        platform.reportedFrame = { _ in slot }
        platform.nativeFullscreen = { _ in false }
        engine.tell(.moved(record.windowID))
        Self.pumpRunLoop { !record.isNativeFullscreen }
        check(!record.isNativeFullscreen, "the slot frame of a flagged window asks, and the flag clears without a scan")
    }

    mutating func nativeFullscreenWriteSuppression() {
        let monitor = MonitorInfo(
            id: 901,
            workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedPlatform(of: engine).nativeFullscreen = { _ in true }
        let record = Self.fullscreenRecord(996_001, pid: 996_000, frame: Box(x: 100_050, y: 50, width: 400, height: 300), space: 7)
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[record.windowID]])

        record.isNativeFullscreen = true
        engine.applyFrame(record.windowID, Box(x: 100_050, y: 50, width: 400, height: 300))
        check(
            engine.lastApplied[record.windowID] == nil,
            "suppression: applyFrame enqueues nothing for a flagged record"
        )
        func dispatch(_ frame: Box) -> Bool {
            engine.dispatchFrame(id: record.windowID, frame: frame, on: monitor.id)
        }
        check(
            dispatch(Box(x: 100_100, y: 80, width: 380, height: 280)),
            "suppression: dispatchFrame keeps healthy accounting for a flagged record"
        )
        check(
            engine.lastApplied[record.windowID] == nil,
            "suppression: dispatchFrame writes nothing for a flagged record"
        )

        record.isNativeFullscreen = false
        engine.applyFrame(record.windowID, Box(x: 100_050, y: 50, width: 400, height: 300))
        check(
            engine.lastApplied[record.windowID] != nil,
            "suppression: applyFrame resumes the moment the flag clears"
        )
        check(
            dispatch(Box(x: 100_100, y: 80, width: 380, height: 280)),
            "suppression: dispatchFrame resumes for an unflagged record"
        )
        check(
            engine.lastApplied[record.windowID] == Box(x: 100_100, y: 80, width: 380, height: 280),
            "suppression: the unflagged dispatch lands its frame"
        )
        engine.applier.forget(window: record.windowID)
    }

    mutating func nativeFullscreenFlipSideEffects() {
        let monitor = MonitorInfo(
            id: 901,
            workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let record = Self.fullscreenRecord(996_011, pid: 996_010, frame: Box(x: 100_050, y: 50, width: 400, height: 300), space: 7)
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[record.windowID]])

        let lane = ApplicationLane.of(pid: record.pid)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        lane.async { entered.signal(); release.wait() }
        check(entered.wait(timeout: .now() + 2) == .success, "fullscreen flip fixture owns the app lane")
        engine.applyFrame(record.windowID, Box(x: 100_050, y: 50, width: 400, height: 300))
        check(engine.applier.hasPendingWork, "fullscreen flip fixture enqueued an outgoing frame")
        record.writeFailures = 3
        engine.setNativeFullscreen(true, id: record.windowID)
        check(record.isNativeFullscreen, "enter flip sets the flag")
        check(record.writeFailures == 0, "enter flip clears the fight's failure count")
        check(!engine.applier.hasPendingWork, "enter flip revokes in-flight writes before the app lane unblocks")
        engine.setNativeFullscreen(true, id: record.windowID)
        check(record.writeFailures == 0, "the flip funnel is idempotent")
        engine.applier.forget(window: record.windowID)
        release.signal()
        lane.sync {}

        let slot = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[record.windowID]
        engine.setNativeFullscreen(false, id: record.windowID)
        check(!record.isNativeFullscreen, "exit flip clears the flag")
        engine.restoreAfterNativeFullscreenExit(id: record.windowID, monitorID: monitor.id)
        check(
            engine.lastApplied[record.windowID] == slot,
            "exit restore republishes the untouched slot"
        )
        engine.applier.forget(window: record.windowID)

        SelfTest.scriptedPlatform(of: engine).nativeFullscreen = { _ in true }
        engine.probeNativeFullscreen(id: record.windowID)
        check(engine.nativeFullscreenProbes.contains(record.windowID), "probe registers single-flight before the hop")
        let deadline = Date().addingTimeInterval(5)
        while !record.isNativeFullscreen, Date() < deadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        check(record.isNativeFullscreen, "probe answer flips the record through the funnel")
        check(!engine.nativeFullscreenProbes.contains(record.windowID), "probe single-flight drains after the answer")

        let blind = Self.fullscreenRecord(996_012, pid: 996_012, frame: Box(x: 100_050, y: 50, width: 400, height: 300), space: 7)
        engine.catalog.forget(record.windowID)
        engine.catalog.register(blind)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[blind.windowID]])
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            CatalogScan(
                knownAtScanStart: known, seen: [blind.windowID], frameUpdates: [:],
                discovered: [], observedAt: CFAbsoluteTimeGetCurrent(),
                offScreen: [], listed: [blind.windowID]
            )
        }
        SelfTest.scriptedPlatform(of: engine).nativeFullscreen = { _ in nil }
        engine.probeNativeFullscreen(id: blind.windowID)
        let blindDeadline = Date().addingTimeInterval(5)
        while !engine.nativeFullscreenBlindPids.contains(blind.pid), Date() < blindDeadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        check(engine.nativeFullscreenBlindPids.contains(blind.pid), "nil answer memoizes the pid blind")
        check(!blind.isNativeFullscreen, "a nil answer never flips the flag")
        engine.probeNativeFullscreen(id: blind.windowID)
        check(
            !engine.nativeFullscreenProbes.contains(blind.windowID),
            "the event path never re-probes a blind pid"
        )

        blind.isNativeFullscreen = true
        SelfTest.scriptedPlatform(of: engine).nativeFullscreen = { _ in false }
        engine.fullReconcile()
        let rearmDeadline = Date().addingTimeInterval(5)
        while blind.isNativeFullscreen, Date() < rearmDeadline {
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        check(!blind.isNativeFullscreen, "a sighted backstop re-ask clears the stale fullscreen flag")
        check(!engine.nativeFullscreenBlindPids.contains(blind.pid), "a sighted answer re-arms the blind pid")
        let blindSlot = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[blind.windowID]
        check(blindSlot != nil, "fixture: the re-armed window still resolves a slot target")
        engine.restoreAfterNativeFullscreenExit(id: blind.windowID, monitorID: monitor.id)
        check(
            engine.lastApplied[blind.windowID] == blindSlot,
            "the exit restore writes the stored slot"
        )
    }

    mutating func nativeFullscreenMismatchDefer() {
        let monitor = MonitorInfo(
            id: 901,
            workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedPlatform(of: engine).nativeFullscreen = { _ in true }
        let record = Self.fullscreenRecord(996_021, pid: 996_020, frame: Box(x: 100_050, y: 50, width: 400, height: 300), space: 7)
        record.isNativeFullscreen = true
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[record.windowID]])

        let target = Box(x: 100_050, y: 50, width: 400, height: 300)
        engine.lastApplied[record.windowID] = target
        engine.handleFrameMismatch(record.windowID, target: target, observed: Box(x: 0, y: 0, width: 2560, height: 1440))
        check(
            !engine.applier.isConstrained(record.windowID, frame: target),
            "mismatch: a flagged record never accepts a constraint"
        )
        check(
            !engine.applier.hasPendingWork,
            "mismatch: a flagged record enqueues no rewrite"
        )
    }

    mutating func nativeFullscreenRetiredDisplaySkip() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 100_000, width: 1000, height: 800),
                            frame: Box(x: 100_000, width: 1000, height: 800),
                            uuid: "00000000-0000-0000-0000-000000000001")
        let b = MonitorInfo(id: 902, workArea: Box(x: 101_000, width: 1000, height: 800),
                            frame: Box(x: 101_000, width: 1000, height: 800),
                            uuid: "00000000-0000-0000-0000-000000000002")
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedPlatform(of: engine).nativeFullscreen = { _ in true }
        let plain = Self.fullscreenRecord(996_031, pid: 996_030, frame: Box(x: b.frame.x + 100, y: 100, width: 300, height: 200), space: 8)
        let flagged = Self.fullscreenRecord(996_032, pid: 996_030, frame: Box(x: b.frame.x, y: 0, width: 1000, height: 800), space: 8)
        plain.offScreen = false
        flagged.offScreen = false
        flagged.isNativeFullscreen = true
        for record in [plain, flagged] { engine.catalog.register(record) }
        let ids: Set<WindowId> = [plain.windowID, flagged.windowID]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: [:], discovered: [],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: ids)
        }
        let source = engine.store.activeWorkspace(for: b.id)!
        source.state = WorkspaceState(columns: [[plain.windowID, flagged.windowID]], focused: plain.windowID)
        engine.focusedWindowID = nil

        _ = engine.updateDisplayContexts(to: [a])
        for record in [plain, flagged] {
            record.frame = Box(x: a.frame.x + 50, y: 100, width: 400, height: 300)
        }
        engine.restampDisplaySpaces()
        engine.fullReconcile()
        check(
            engine.lastApplied[plain.windowID] != nil,
            "retirement: an unflagged retired window is parked on the survivor"
        )
        check(
            engine.lastApplied[flagged.windowID] == nil,
            "retirement: a native-fullscreen window is not parked (the OS owns its frame)"
        )
    }

    mutating func nativeFullscreenScanDiscovery() {
        let monitor = MonitorInfo(
            id: 901,
            workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedPlatform(of: engine).nativeFullscreen = { _ in true }
        let discovered = Self.fullscreenRecord(996_041, pid: 996_040, frame: monitor.frame, space: nil)
        discovered.isNativeFullscreen = true
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: [discovered.windowID], frameUpdates: [:],
                  discovered: [discovered], observedAt: CFAbsoluteTimeGetCurrent(),
                  offScreen: [], listed: [discovered.windowID])
        }
        engine.catalog.refresh()
        check(
            engine.catalog.records[discovered.windowID]?.isNativeFullscreen == true,
            "scan discovery: a record constructed fullscreen stays fullscreen through the apply phase"
        )
    }
}

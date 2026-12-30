import AppKit
import Foundation
import WmCore
import WmKernel
import WmRuntime

extension SelfTest {
    mutating func typingKeepsFocusUntilPointerMoves() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        var now = CFAbsoluteTimeGetCurrent()
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor], clock: { now })
        let left = Self.isolatedRecord(997_805, on: monitor, space: 7)
        let right = Self.isolatedRecord(997_806, on: monitor, space: 7)
        engine.activeSpaceID = 7
        for record in [left, right] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[left.windowID], [right.windowID]], focused: left.windowID)
        engine.relayout(monitor: monitor, animated: false)
        let point = Point(x: monitor.frame.x + 100, y: 200)
        Self.scriptedPlatform(of: engine).pointer = { point }
        let input = InputController()
        input.engine = engine
        let timer = input.startPointerTracking(engine: engine)
        defer {
            input.stop()
            engine.focusController.cancelPendingFocus()
        }
        _ = engine.focusWindow(right.windowID)
        guard let key = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
            let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                               mouseCursorPosition: CGPoint(x: point.x + 20, y: point.y), mouseButton: .left)
        else { return check(false, "keyboard focus fixture creates local events") }
        key.flags = []
        key.location = CGPoint(x: point.x, y: point.y)
        let context = Unmanaged.passUnretained(input).toOpaque()
        check(InputController.relay(type: .keyDown, event: key, userInfo: context) != nil,
              "typing passes the key through to the selected window")
        _ = InputController.relay(type: .keyUp, event: key, userInfo: context)
        now += 5
        timer.fire()
        check(engine.focusedWindowID == right.windowID,
              "a stationary pointer cannot take keyboard focus after the command intent expires")
        _ = InputController.relay(type: .mouseMoved, event: move, userInfo: context)
        check(engine.focusedWindowID == left.windowID, "moving the pointer resumes follow-mouse after typing")
        _ = engine.focusWindow(right.windowID)
        now += 5
        timer.fire()
        check(engine.focusedWindowID == left.windowID, "pointer movement also re-enables stationary tracking")
    }

    mutating func passiveFocusCannotNavigateNeighbour() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        for scenario in 0..<3 {
            let withCreation = scenario == 1
            let empty = scenario == 2
            var config = Config()
            config.animationDurationMs = 0
            let engine = Self.isolatedEngine(config: config, monitors: [a, b])
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [a.id: 7, b.id: 8]
            engine.stateWriter = StateWriter { _ in true }
            let local = Self.isolatedRecord(997_801, on: a, space: 7)
            let old = Self.isolatedRecord(997_802, on: b, space: 8)
            let current = Self.isolatedRecord(997_803, on: b, space: 8)
            for record in [local, old, current] {
                record.offScreen = false
                engine.catalog.register(record)
            }
            let localWorkspace = engine.store.activeWorkspace(for: a.id)!
            localWorkspace.state = WorkspaceState(columns: [[local.windowID]], focused: local.windowID)
            let oldWorkspace = engine.store.activeWorkspace(for: b.id)!
            oldWorkspace.state = WorkspaceState(columns: [[old.windowID]], focused: old.windowID)
            engine.store.ensureWorkspace(id: 2, for: b.id)
            let currentWorkspace = engine.store.workspaces(for: b.id)[1]
            currentWorkspace.state = WorkspaceState(columns: empty ? [] : [[current.windowID]],
                                                    focused: empty ? nil : current.windowID)
            engine.switchWorkspace(monitorID: b.id, toIndex: 1, forceInstant: true)
            if withCreation {
                let created = Self.isolatedRecord(997_804, on: b, space: 8)
                created.offScreen = false
                engine.catalog.register(created)
                Self.scriptedPlatform(of: engine).pointer = { Point(x: b.frame.x + 200, y: 200) }
                engine.focusArbiter.noteUserInteraction()
                engine.adoptCreatedWindow(created)
            }
            engine.relayout(monitor: a, animated: false)
            let pointer = Point(x: a.frame.x + 200, y: 200)
            Self.scriptedPlatform(of: engine).pointer = { pointer }
            check(engine.focusWindow(at: pointer) == local.windowID,
                  "fixture crosses the pointer from the external display to the internal tile")
            engine.acknowledgeFocusReport(local.windowID, acknowledgeWorkspace: true, reveal: false)
            let before = currentWorkspace.state
            engine.acknowledgeFocusReport(old.windowID, acknowledgeWorkspace: true, reveal: true)
            check(engine.store.activeWorkspace(for: b.id) === currentWorkspace && currentWorkspace.state == before,
                  "pointer crossing cannot switch the external workspace (creation=\(withCreation), empty=\(empty))")
            check(engine.focusedWindowID == local.windowID,
                  "a delayed inactive-workspace report cannot steal the internal focus")
            let input = InputController()
            let focusHold = FocusHoldFixture()
            input.inputExtension = focusHold
            var dragging = false
            Self.scriptedPlatform(of: engine).pointer = { pointer }
            Self.scriptedPlatform(of: engine).mouseDown = { dragging }
            let timer = input.startPointerTracking(engine: engine)
            engine.focusArbiter.noteUserInteraction()
            engine.focusedWindowID = current.windowID
            dragging = true
            timer.fire()
            check(engine.focusedWindowID == current.windowID, "stationary tracking does not interrupt a drag")
            dragging = false
            focusHold.holds = true
            timer.fire()
            check(engine.focusedWindowID == current.windowID, "stationary tracking respects caps focus ownership")
            focusHold.holds = false
            input.noteFrontmostApplication(bundleIdentifier: nil, executableName: "mac-launcher")
            timer.fire()
            check(engine.focusedWindowID == current.windowID, "a stationary pointer cannot take focus from standalone application search")
            input.noteFrontmostApplication(bundleIdentifier: "net.kovidgoyal.kitty", executableName: "kitty")
            timer.fire()
            check(engine.focusedWindowID == local.windowID,
                  "stationary pointer regains focus after another window takes focus")
            input.stop()
            check(!timer.isValid, "stopping input cancels stationary pointer tracking")
            engine.focusController.cancelPendingFocus()
        }
    }

    mutating func focusSelectionsAreScopedAndSingleUse() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        var now = CFAbsoluteTimeGetCurrent()
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b], clock: { now })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        let local = Self.isolatedRecord(997_841, on: a, space: 7)
        let hidden = Self.isolatedRecord(997_842, on: b, space: 8, pid: 993_002)
        hidden.tilingMode = .userFloating
        let visible = Self.isolatedRecord(997_843, on: b, space: 8)
        for record in [local, hidden, visible] { engine.catalog.register(record) }
        engine.store.activeWorkspace(for: a.id)!.state = WorkspaceState(columns: [[local.windowID]], focused: local.windowID)
        engine.store.activeWorkspace(for: b.id)!.floating[hidden.windowID] = hidden.frame
        engine.store.selectWorkspace(id: 2, for: b.id)
        engine.store.activeWorkspace(for: b.id)!.state = WorkspaceState(columns: [[visible.windowID]], focused: visible.windowID)
        engine.focusedWindowID = local.windowID
        let readGeneration = engine.issueFocusRequest()
        _ = engine.requestFocus(local.windowID)
        engine.acceptFocusObservation(visible.windowID, request: readGeneration, reveal: true)
        check(engine.focusedWindowID == local.windowID,
              "an async read started before newer input cannot overwrite even visible focus")

        for acknowledge in [false, true] {
            engine.focusArbiter.noteUserInteraction()
            engine.acknowledgeFocusReport(hidden.windowID, acknowledgeWorkspace: acknowledge, reveal: true)
            check(engine.store.activeWorkspace(for: b.id)?.id == 2 && engine.focusedWindowID == local.windowID,
                  "passive floating reports cannot navigate, including mid-slide")
        }
        let pointer = Point(x: a.frame.x + 200, y: 200)
        Self.scriptedPlatform(of: engine).surfaces = {
            [.init(id: local.windowID, pid: Int(local.pid), layer: 0, frame: local.frame)]
        }
        engine.notePointerSelection(at: pointer, systemPicker: false)
        engine.acknowledgeFocusReport(hidden.windowID, acknowledgeWorkspace: true, reveal: true)
        check(engine.store.activeWorkspace(for: b.id)?.id == 2, "clicking an internal window grants no external selection")
        Self.scriptedPlatform(of: engine).surfaces = {
            [.init(id: 997_849, pid: Int(local.pid), layer: 101, frame: local.frame)]
        }
        engine.notePointerSelection(at: pointer, systemPicker: false)
        engine.acknowledgeFocusReport(hidden.windowID, acknowledgeWorkspace: true, reveal: true)
        check(engine.store.activeWorkspace(for: b.id)?.id == 2,
              "one app's menu click cannot select another app's hidden window")
        Self.scriptedPlatform(of: engine).surfaces = {
            [.init(id: 997_849, pid: Int(hidden.pid), layer: 101, frame: local.frame)]
        }
        engine.notePointerSelection(at: pointer, systemPicker: false)
        engine.acknowledgeFocusReport(hidden.windowID, acknowledgeWorkspace: true, reveal: true)
        check(engine.store.activeWorkspace(for: b.id)?.id == 1 && engine.focusedWindowID == hidden.windowID,
              "the app's own Window-menu selection still reveals its parked window")
        engine.store.setActiveWorkspace(index: 1, for: b.id)
        engine.focusArbiter.noteUserInteraction(selection: .systemPicker)
        _ = engine.requestFocus(local.windowID)
        engine.acknowledgeFocusReport(local.windowID, acknowledgeWorkspace: true, reveal: false)
        engine.acknowledgeFocusReport(hidden.windowID, acknowledgeWorkspace: true, reveal: true)
        check(engine.store.activeWorkspace(for: b.id)?.id == 2, "newer hover revokes a picker permit, even after focus settles")

        engine.focusArbiter.noteUserInteraction(selection: .window(hidden.windowID))
        engine.acknowledgeFocusReport(hidden.windowID, acknowledgeWorkspace: true, reveal: true)
        check(engine.store.activeWorkspace(for: b.id)?.id == 1 && engine.focusedWindowID == hidden.windowID,
              "deliberate selection still reveals a floating window's workspace")
        engine.acknowledgeFocusReport(visible.windowID, acknowledgeWorkspace: true, reveal: true)
        check(engine.store.activeWorkspace(for: b.id)?.id == 1, "one selection cannot authorize a second workspace hop")
        Self.scriptedPlatform(of: engine).surfaces = {
            [.init(id: 997_849, pid: 993_100, layer: 20, frame: local.frame)]
        }
        Self.scriptedPlatform(of: engine).systemPicker = { $0 == 993_100 }
        engine.notePointerSelection(at: pointer, systemPicker: false)
        engine.acknowledgeFocusReport(visible.windowID, acknowledgeWorkspace: true, reveal: true)
        check(engine.store.activeWorkspace(for: b.id)?.id == 2,
              "a recognized Dock/system-picker selection can still reveal a hidden workspace")
        engine.focusArbiter.noteUserInteraction(selection: .window(hidden.windowID))
        now += 10
        engine.acknowledgeFocusReport(hidden.windowID, acknowledgeWorkspace: true, reveal: true)
        check(engine.store.activeWorkspace(for: b.id)?.id == 2, "expired selections cannot authorize delayed reports")
        engine.focusController.cancelPendingFocus()
    }

    mutating func focusRequestIsScopedToItsDisplay() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        var config = Config()
        config.animationDurationMs = 0
        let engine = Self.isolatedEngine(config: config, monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        let aRecord = Self.isolatedRecord(997_861, on: a, space: 7)
        let bRecord = Self.isolatedRecord(997_862, on: b, space: 8)
        let bOther = Self.isolatedRecord(997_863, on: b, space: 8)
        for record in [aRecord, bRecord, bOther] { engine.catalog.register(record) }
        engine.store.activeWorkspace(for: a.id)!.state = WorkspaceState(
            columns: [[aRecord.windowID]], focused: aRecord.windowID)
        engine.store.activeWorkspace(for: b.id)!.state = WorkspaceState(
            columns: [[bRecord.windowID], [bOther.windowID]], focused: bRecord.windowID)

        engine.focusedWindowID = bRecord.windowID
        let shared = engine.issueFocusRequest()
        engine.noteInput(on: a.id)
        check(engine.mayLandPublicationFocus(on: b.id, request: shared),
              "input on A leaves B's pending focus landing current")
        engine.acceptFocusObservation(bOther.windowID, request: shared, reveal: false)
        check(engine.focusedWindowID == bOther.windowID,
              "input on A does not discard B's focus observation")

        let own = engine.issueFocusRequest()
        engine.noteInput(on: b.id)
        check(!engine.mayLandPublicationFocus(on: b.id, request: own),
              "input on B still cancels B's own pending landing")

        let read = engine.issueFocusRequest()
        engine.noteInput(on: a.id)
        engine.focusedWindowID = aRecord.windowID
        check(!engine.mayLandPublicationFocus(on: b.id, request: read),
              "focus settling on another display voids the pending landing too")
        engine.acceptFocusObservation(bOther.windowID, request: read, reveal: false)
        check(engine.focusedWindowID == aRecord.windowID,
              "a read that started before focus settled on another display cannot pull focus back")
        engine.focusController.cancelPendingFocus()
    }

    mutating func decorationCarriesTheNewestInputTime() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        var now = CFAbsoluteTime(1_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b], clock: { now })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]

        now = 1_010
        engine.noteInput(on: a.id)
        now = 1_020
        engine.noteInput(on: b.id)
        check(
            engine.decorationSnapshot().lastInputActivityAt == 1_020,
            "the decoration carries the newest input time across displays")

        now = 1_030
        engine.noteInput(on: a.id)
        check(
            engine.decorationSnapshot().lastInputActivityAt == 1_030,
            "input on either display moves the decoration's input time forward")
    }

    mutating func focusRequestStampsTheFocusModelsDisplay() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        var config = Config()
        config.animationDurationMs = 0
        let engine = Self.isolatedEngine(config: config, monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        let aRecord = Self.isolatedRecord(997_871, on: a, space: 7)
        let bRecord = Self.isolatedRecord(997_872, on: b, space: 8)
        for record in [aRecord, bRecord] { engine.catalog.register(record) }
        engine.store.activeWorkspace(for: a.id)!.state = WorkspaceState(
            columns: [[aRecord.windowID]], focused: aRecord.windowID)
        engine.store.activeWorkspace(for: b.id)!.state = WorkspaceState(
            columns: [[bRecord.windowID]], focused: bRecord.windowID)

        let dock = Self.isolatedRecord(997_873, on: a, space: 7)
        engine.catalog.register(dock)
        _ = Self.claimScriptedRegion(engine, 
            monitor: a.id, width: 250, selected: dock.windowID, windows: [dock.windowID])
        engine.focusedWindowID = dock.windowID
        engine.focusArbiter.noteUserInteraction()
        check(
            engine.focusScope(of: dock.windowID).flatMap { engine.displayWork[$0]?.lastInputSerial }
                == engine.inputSerial,
            "a chord over the dock stamps the display the dock is on")

        let held = Self.isolatedRecord(997_874, on: b, space: 8)
        engine.catalog.register(held)
        engine.focusedWindowID = held.windowID
        let read = engine.issueFocusRequest()
        engine.focusArbiter.noteUserInteraction()
        engine.acceptFocusObservation(bRecord.windowID, request: read, reveal: false)
        check(
            engine.focusedWindowID == held.windowID,
            "a chord over a held window voids the second display's stale focus observation")

        let aOther = Self.isolatedRecord(997_875, on: a, space: 7)
        engine.catalog.register(aOther)
        engine.focusedWindowID = aRecord.windowID
        let clickRead = engine.issueFocusRequest()
        Self.scriptedPlatform(of: engine).surfaces = { [] }
        engine.notePointerSelection(at: Point(x: b.frame.x + 200, y: 200), systemPicker: false)
        check(
            engine.displayWork[b.id]?.lastInputSerial == engine.inputSerial,
            "a click on the second display stamps that display's input serial")
        engine.acceptFocusObservation(aOther.windowID, request: clickRead, reveal: false)
        check(
            engine.focusedWindowID == aOther.windowID,
            "a click on the second display leaves the first display's pending observation current")
        engine.focusController.cancelPendingFocus()
    }

    mutating func reconcilePreservesExistingLayout() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let records = (0..<6).map { Self.isolatedRecord(WindowId(997_851 + $0), on: monitor, space: 7) }
        let ids = Set(records.map(\.windowID))
        for record in records { engine.catalog.register(record) }
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: [:], discovered: records,
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: ids, listed: ids)
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        let original = records.prefix(4).map { [$0.windowID] }
        workspace.state = WorkspaceState(columns: original, viewport: 500, focused: records[1].windowID)
        engine.focusedWindowID = records[1].windowID
        engine.fullReconcile()
        check(Array(workspace.state.columns.prefix(4)) == original && workspace.state.viewport == 500
              && workspace.state.focused == records[1].windowID,
              "recovering multiple orphans never reconstructs or navigates the existing layout")
        check(records.allSatisfy { engine.assignment(of: $0.windowID)?.monitor == monitor.id },
              "layout-preserving recovery still assigns every orphan")
        engine.focusController.cancelPendingFocus()
    }

    mutating func reconcileRepairsEscapedParking() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b], clock: { CFAbsoluteTimeGetCurrent() + 10 })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        let tiled = Self.isolatedRecord(997_821, on: b, space: 8)
        let floating = Self.isolatedRecord(997_822, on: b, space: 8)
        floating.tilingMode = .userFloating
        let source = engine.store.activeWorkspace(for: b.id)!
        source.state = WorkspaceState(columns: [[tiled.windowID]], focused: tiled.windowID)
        source.floating[floating.windowID] = floating.frame
        let savedFloating = floating.frame
        engine.store.selectWorkspace(id: 2, for: b.id)
        let records = [tiled, floating]
        let ids = Set(records.map(\.windowID))
        for record in records { engine.catalog.register(record) }
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: [:], discovered: records,
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: ids)
        }
        engine.fullReconcile()
        for record in records {
            check(engine.lastApplied[record.windowID].flatMap {
                engine.parker.parkedMonitor(of: $0, monitors: [a, b])
            } == b.id, "reconcile reparks escaped inactive members on their owning display")
        }
        check(source.floating[floating.windowID] == savedFloating,
              "repair never overwrites the floating restore frame with its escaped frame")
        check(engine.store.activeWorkspace(for: b.id)?.id == 2 && engine.focusedWindowID == nil,
              "parking repair keeps the user's empty workspace and focus unchanged")
        for record in records {
            if var frame = engine.lastApplied[record.windowID] {
                frame.y -= 27
                record.frame = frame
            }
        }
        engine.lastApplied.removeAll()
        engine.fullReconcile()
        check(engine.lastApplied.isEmpty, "clamped parked frames do not cause a perpetual heal loop")
        engine.focusController.cancelPendingFocus()
    }

    mutating func clampedParkedWindowDoesNotRewriteEveryReconcile() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let engine = Self.isolatedEngine(
            config: Config(), monitors: [a, b], clock: { CFAbsoluteTimeGetCurrent() + 10 })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        let pid: pid_t = 997_866
        let record = Self.isolatedRecord(997_865, on: b, space: 8, pid: pid)
        record.offScreen = false
        let source = engine.store.activeWorkspace(for: b.id)!
        source.state = WorkspaceState(columns: [[record.windowID]], focused: record.windowID)
        engine.store.selectWorkspace(id: 2, for: b.id)
        engine.catalog.register(record)
        let ids: Set<WindowId> = [record.windowID]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: [:], discovered: [],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: ids)
        }
        let target = engine.parkFrame(for: record, monitor: b)
        engine.lastApplied[record.windowID] = target
        record.frame = Box(x: target.x, y: target.y - 51, width: target.width, height: target.height)
        let lock = NSLock()
        var writes = 0
        SelfTest.scriptedWriter(of: engine).write = { _, written, _ in
            guard written.windowID == record.windowID else { return true }
            lock.lock()
            writes += 1
            lock.unlock()
            return true
        }
        defer {
            SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false }
            engine.focusController.cancelPendingFocus()
            ApplicationLane.retire(pid: pid)
        }

        engine.fullReconcile()
        SelfTest.drain(pids: [pid])
        lock.lock()
        let clampedWrites = writes
        lock.unlock()
        check(
            clampedWrites == 0,
            "a parked window the platform clamped past the park tolerance is not rewritten every reconcile (writes \(clampedWrites))"
        )

        record.frame = Box(
            x: b.workArea.x + 120, y: b.workArea.y + 120,
            width: target.width, height: target.height
        )
        engine.fullReconcile()
        SelfTest.drain(pids: [pid])
        lock.lock()
        let repairWrites = writes
        lock.unlock()
        check(
            repairWrites > 0,
            "a parked window that actually escaped its side is still repaired (writes \(repairWrites))"
        )
    }

    mutating func driftOnTheFirstDisplayKeepsRepairAttentionWhileTheLastIsCalm() {
        let first = Self.isolatedDisplay(901, x: 100_000)
        let second = Self.isolatedDisplay(902, x: 101_000)
        let engine = Self.isolatedEngine(
            config: Config(), monitors: [first, second], clock: { CFAbsoluteTimeGetCurrent() + 10 })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [first.id: 7, second.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let stray = Self.isolatedRecord(997_871, on: first, space: 7)
        let calm = Self.isolatedRecord(997_872, on: second, space: 8)
        stray.offScreen = false
        calm.offScreen = false
        let ids: Set<WindowId> = [stray.windowID, calm.windowID]
        var updates: [WindowId: Box] = [:]
        for record in [stray, calm] { engine.catalog.register(record) }
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: updates, discovered: [],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: ids)
        }
        engine.store.activeWorkspace(for: first.id)!.state = WorkspaceState(
            columns: [[stray.windowID]], focused: stray.windowID)
        engine.store.activeWorkspace(for: second.id)!.state = WorkspaceState(
            columns: [[calm.windowID]], focused: calm.windowID)
        engine.focusedWindowID = stray.windowID
        engine.fullReconcile()
        guard let strayTarget = engine.lastApplied[stray.windowID],
            let calmTarget = engine.lastApplied[calm.windowID]
        else {
            check(false, "two-display drift fixture: the first reconcile publishes both targets")
            return
        }
        stray.frame = strayTarget
        calm.frame = calmTarget
        engine.applier.forget(window: stray.windowID)
        engine.applier.forget(window: calm.windowID)
        func disagreeingReadBack(_ record: WindowRecord, _ target: Box) {
            var observed = target
            observed.x += 40
            engine.handleFrameMismatch(record.windowID, target: target, observed: observed)
            engine.applier.forget(window: record.windowID)
        }
        func movedBySomeoneElse(_ record: WindowRecord, _ target: Box) {
            var moved = target
            moved.x += 40
            record.frame = moved
            updates = [record.windowID: moved]
        }

        disagreeingReadBack(calm, calmTarget)
        check(engine.repairAttentionRequired,
              "two-display drift fixture: a read-back that disagrees asks for repair attention")
        engine.lastApplied[calm.windowID] = nil
        movedBySomeoneElse(calm, calmTarget)
        engine.fullReconcile()
        check(engine.lastApplied[calm.windowID] == calmTarget && engine.repairAttentionRequired,
              "two-display drift fixture: drift on the last display is laid out again and keeps the attention")
        engine.applier.forget(window: calm.windowID)

        calm.frame = calmTarget
        updates = [:]
        engine.fullReconcile()
        check(!engine.repairAttentionRequired,
              "two-display drift fixture: a calm pass releases the attention")

        disagreeingReadBack(calm, calmTarget)
        engine.lastApplied[stray.windowID] = nil
        movedBySomeoneElse(stray, strayTarget)
        engine.fullReconcile()
        check(engine.lastApplied[stray.windowID] == strayTarget,
              "the stray on the first display is laid out again")
        check(engine.repairAttentionRequired,
              "drift found on the first display keeps repair attention although the last display is calm")
        engine.applier.forget(window: stray.windowID)
        engine.focusController.cancelPendingFocus()
    }

    mutating func reconcileDriftGateEvidenceRules() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor], clock: { CFAbsoluteTimeGetCurrent() + 10 })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let resident = Self.isolatedRecord(997_861, on: monitor, space: 7)
        resident.offScreen = false
        let neighbor = Self.isolatedRecord(997_862, on: monitor, space: 7)
        neighbor.offScreen = false
        let ids: Set<WindowId> = [resident.windowID, neighbor.windowID]
        var updates: [WindowId: Box] = [resident.windowID: resident.frame]
        engine.catalog.register(resident)
        engine.catalog.register(neighbor)
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: updates,
                  discovered: [], observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: ids)
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[resident.windowID], [neighbor.windowID]], focused: resident.windowID)
        engine.focusedWindowID = resident.windowID
        engine.fullReconcile()
        engine.applier.cancelPending(windowIDs: ids)
        guard let target = engine.lastApplied[resident.windowID], let other = engine.lastApplied[neighbor.windowID] else {
            check(false, "the first reconcile publishes the resident's target")
            return
        }
        updates = [resident.windowID: target, neighbor.windowID: other]
        neighbor.frame = other
        resident.frame = target
        engine.fullReconcile()
        engine.applier.cancelPending(windowIDs: ids)
        updates = [:]
        let pins = StaticLayoutPins()
        pins.fillsArea = true
        engine.pins.add(pins)
        pins.pin = LayoutPin(window: resident.windowID, solitary: false, releasedByPan: false)
        let maximized = engine.tilingArea(for: monitor)
        check(maximized != target, "the maximized frame differs from the tile")
        engine.applier.forget(window: resident.windowID)
        engine.fullReconcile()
        check(engine.lastApplied[resident.windowID] == maximized,
              "a quiet scan repairs a missed maximize")
        engine.applier.forget(window: resident.windowID)
        resident.frame = maximized
        engine.lastApplied[resident.windowID] = maximized
        pins.pin = nil
        engine.fullReconcile()
        check(engine.lastApplied[resident.windowID] == target,
              "a quiet scan restores a window stuck at its maximized frame")
        engine.applier.forget(window: resident.windowID)
        engine.lastApplied[resident.windowID] = nil
        engine.applier.onWriteResults?([], [resident])
        engine.fullReconcile()
        engine.applier.cancelPending(windowIDs: ids)
        check(engine.lastApplied[resident.windowID] == target,
              "write-failure attention re-opens the drift pass and heals the stray")

        check(Engine.scanStride(quietTicks: 0) == 1, "a fresh ladder scans every tick")
        check(Engine.scanStride(quietTicks: 3) == 1, "the first three quiet ticks keep the 2 s cadence")
        check(Engine.scanStride(quietTicks: 4) == 2, "four quiet ticks (8 s) halve the scan cadence")
        check(Engine.scanStride(quietTicks: 19) == 2, "just under 40 s of quiet stays on the 4 s cadence")
        check(Engine.scanStride(quietTicks: 20) == 4, "twenty quiet ticks (40 s) step up to the 8 s cadence")
        check(Engine.scanStride(quietTicks: 39) == 4, "just under 80 s of quiet stays on the 8 s cadence")
        check(Engine.scanStride(quietTicks: 40) == 8, "forty quiet ticks (80 s) step up to the 16 s cadence")
        check(Engine.scanStride(quietTicks: 89) == 8, "just under 180 s of quiet stays on the 16 s cadence")
        check(Engine.scanStride(quietTicks: 90) == 15, "ninety quiet ticks (180 s) step up to the 30 s cadence")
        check(Engine.scanStride(quietTicks: 40_000) == 15, "deep rest stays on the 30 s cadence")

        var ticks = 0
        var scanTicks: [Int] = []
        for _ in 0..<40 {
            let step = Engine.scanLadderStep(current: ticks, quietTick: true)
            ticks = step.ticks
            if step.runsScan { scanTicks.append(ticks) }
        }
        check(Array(scanTicks.prefix(3)) == [1, 2, 3], "the 2 s rung scans every tick")
        check(scanTicks.contains(4) && !scanTicks.contains(5) && scanTicks.contains(6),
              "the 4 s rung scans every second tick")
        check(!scanTicks.contains(22) && !scanTicks.contains(34)
              && scanTicks.contains(20) && scanTicks.contains(32) && scanTicks.contains(36) && scanTicks.contains(40),
              "the 8 s and 16 s rungs scan every fourth and eighth tick")
        check(scanTicks.count == 17, "a fully quiet 80 s runs 17 of 40 scans (got \(scanTicks.count))")
        // Transition from 16 s rung (tick 88) into 30 s rung (tick >= 90) must be monotonic
        // (15 ticks = 30 s to tick 103, never a 4-second aliased scan at tick 90).
        check(Engine.scanLadderStep(current: 87, quietTick: true) == (ticks: 88, runsScan: true),
              "tick 88 is the final 16 s rung scan")
        check(Engine.scanLadderStep(current: 89, quietTick: true) == (ticks: 90, runsScan: false),
              "tick 90 does not fire a 4-second aliased scan across the rung boundary")
        check(Engine.scanLadderStep(current: 102, quietTick: true) == (ticks: 103, runsScan: true),
              "tick 103 fires exactly 15 ticks (30 s) after tick 88")
        check(Engine.scanLadderStep(current: 117, quietTick: true) == (ticks: 118, runsScan: true),
              "tick 118 continues the 30 s cadence cleanly")
        check(Engine.scanLadderStep(current: 500, quietTick: false) == (ticks: 0, runsScan: true),
              "any activity resets the streak and scans on that very tick")
        check(!Engine.notesActivity(.appDeactivated(777), tracksPID: { _ in false })
              && !Engine.notesActivity(.appHidden(777), tracksPID: { _ in false })
              && !Engine.notesActivity(.appShown(777), tracksPID: { _ in false }),
              "background app deactivate/hide/show for untracked pids does not reset idle backoff")
        check(Engine.notesActivity(.appDeactivated(777), tracksPID: { $0 == 777 }),
              "tracked app deactivate still notes activity")

        func quietGate(
            scanReportedChange: Bool = false,
            repairAttention: Bool = false,
            driftForced: Bool = false,
            externalActivity: Bool = false,
            spaceSwitchPending: Bool = false,
            displaySuspended: Bool = false
        ) -> Bool {
            Engine.scanTickIsQuiet(
                scanReportedChange: scanReportedChange,
                repairAttention: repairAttention,
                driftForced: driftForced,
                externalActivity: externalActivity,
                spaceSwitchPending: spaceSwitchPending,
                displaySuspended: displaySuspended
            )
        }
        check(quietGate(), "a fully quiet tick counts toward the backoff streak")
        check(!quietGate(scanReportedChange: true), "a scan that reported change resets the ladder")
        check(
            !Engine.shouldObserveTopologyOnReconcileTick(
                runsScan: false, quiet: true, quietTicks: 5, spaceSwitchPending: false, displaySuspended: false
            )
                && Engine.shouldObserveTopologyOnReconcileTick(
                    runsScan: true, quiet: true, quietTicks: 103, spaceSwitchPending: false, displaySuspended: false
                )
                && Engine.shouldObserveTopologyOnReconcileTick(
                    runsScan: false, quiet: true, quietTicks: 2, spaceSwitchPending: false, displaySuspended: false
                )
                && Engine.shouldObserveTopologyOnReconcileTick(
                    runsScan: false, quiet: true, quietTicks: 20, spaceSwitchPending: true, displaySuspended: false
                ),
            "idle skipped reconcile ticks skip redundant SkyLight space topology polling until a scan or state change is due"
        )
        check(
            InputController.pointerTrackingInterval(keyboardOwnsFocus: true, tapRecoveryPending: false, idleTicks: 0) == nil
                && InputController.pointerTrackingInterval(keyboardOwnsFocus: true, tapRecoveryPending: true, idleTicks: 100) == 0.5
                && InputController.pointerTrackingInterval(keyboardOwnsFocus: false, tapRecoveryPending: false, idleTicks: 0) == 0.5
                && InputController.pointerTrackingInterval(keyboardOwnsFocus: false, tapRecoveryPending: false, idleTicks: 4) == 1.0
                && InputController.pointerTrackingInterval(keyboardOwnsFocus: false, tapRecoveryPending: false, idleTicks: 8) == 2.0
                && InputController.pointerTrackingInterval(keyboardOwnsFocus: false, tapRecoveryPending: false, idleTicks: 14) == 4.0,
            "stationary pointer tracking suspends while keyboard owns focus, stays responsive for tap recovery, and backs off when idle"
        )
        check(!quietGate(repairAttention: true), "pending write repair resets the ladder")
        check(!quietGate(driftForced: true), "the drift bench override keeps full cadence")
        check(!quietGate(externalActivity: true), "an observer event since the last tick resets the ladder")
        check(!quietGate(spaceSwitchPending: true), "a pending space-switch confirmation resets the ladder")
        check(!quietGate(displaySuspended: true), "a suspended display resets the ladder")

        check(!Engine.externalActivityIsFresh(nil, now: 100),
              "no observer activity yet does not count as fresh")
        check(Engine.externalActivityIsFresh(99, now: 100),
              "an activity one second old is fresh for this tick")
        check(!Engine.externalActivityIsFresh(96.5, now: 100),
              "an activity older than one tick plus slack is stale")

        resident.frame = target
        engine.fullReconcile()
        check(!engine.catalog.lastScanReportedChange && !engine.repairAttentionRequired,
              "a settled engine presents quiet evidence to the scan ladder")
        check(
            Engine.scanLadderStep(
                current: 4,
                quietTick: Engine.scanTickIsQuiet(
                    scanReportedChange: engine.catalog.lastScanReportedChange,
                    repairAttention: engine.repairAttentionRequired,
                    driftForced: false,
                    externalActivity: Engine.externalActivityIsFresh(
                        engine.lastExternalActivityAt, now: CFAbsoluteTimeGetCurrent()),
                    spaceSwitchPending: false,
                    displaySuspended: false
                )
            ) == (ticks: 5, runsScan: false),
            "a quiet engine past the first rung skips the next scan tick")

        pins.pin = LayoutPin(window: resident.windowID, solitary: false, releasedByPan: false)
        workspace.state.columns = [[resident.windowID]]
        engine.fullReconcile()
        check(workspace.state.columns.flatMap { $0 }.filter { $0 == neighbor.windowID }.count == 1
              && engine.lastApplied[resident.windowID] == maximized,
              "a quiet scan recovers an unassigned neighbor without releasing maximize")
        engine.applier.cancelPending(windowIDs: ids)

        let parkedWS = engine.store.ensureWorkspace(id: 2, for: monitor.id)!
        parkedWS.state = WorkspaceState(columns: [[neighbor.windowID]], focused: neighbor.windowID)
        workspace.state.columns = [[resident.windowID]]
        pins.pin = nil
        neighbor.frame = other
        engine.applier.forget(window: neighbor.windowID)
        engine.applyFrame(neighbor.windowID, other, on: monitor.id)
        Self.pumpRunLoop(until: { !engine.applier.hasPendingWork })
        engine.fullReconcile()
        check(engine.parker.isParked(engine.lastApplied[neighbor.windowID] ?? Box(), monitors: engine.store.monitors),
              "inactive parking is not suppressed by a stale non-parked lastWritten frame")
        engine.applier.cancelPending(windowIDs: ids)
        engine.focusController.cancelPendingFocus()
    }

    mutating func reconcileTickPersistsWhenStrideSkipsTheScan() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor], clock: { CFAbsoluteTimeGetCurrent() + 10 })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let first = Self.isolatedRecord(997_871, on: monitor, space: 7)
        let second = Self.isolatedRecord(997_872, on: monitor, space: 7)
        for record in [first, second] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(
            columns: [[first.windowID], [second.windowID]], focused: first.windowID)
        engine.focusedWindowID = first.windowID
        let seen: Set<WindowId> = [first.windowID, second.windowID]
        let scans = SelfTestCounter()
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            _ = scans.next()
            return .init(knownAtScanStart: known, seen: seen, frameUpdates: [:], discovered: [],
                         observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: seen)
        }
        let savedPath = NSTemporaryDirectory() + "mac-overflow-stride-save-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: savedPath) }
        engine.stateWriter = StateWriter { StatePersistence.save($0, to: savedPath) }
        func savedFocus() -> WindowId? {
            StatePersistence.load(from: savedPath)?
                .monitors.first { $0.monitorID == monitor.id }?
                .workspaces.first { !$0.state.columns.isEmpty }?
                .state.focused
        }
        func awaitSavedFocus(_ expected: WindowId, seconds: TimeInterval) -> WindowId? {
            let deadline = Date().addingTimeInterval(seconds)
            while savedFocus() != expected, Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            return savedFocus()
        }

        engine.fullReconcile()
        engine.applier.cancelPending(windowIDs: seen)
        engine.repairAttentionRequired = false
        check(awaitSavedFocus(first.windowID, seconds: 3) == first.windowID,
              "the settled pass saves through the real state writer")

        workspace.state.focused = second.windowID
        engine.focusedWindowID = second.windowID
        engine.reconcileQuietTicks = 4
        let scansBeforeSkippedTick = scans.value
        engine.reconcileScanTick()
        let focusAfterSkippedTick = awaitSavedFocus(second.windowID, seconds: 3)
        check(scans.value == scansBeforeSkippedTick,
              "a quiet tick off the scan rung runs no scan;"
                  + " scansBefore=\(scansBeforeSkippedTick), scansAfter=\(scans.value)")
        check(focusAfterSkippedTick == second.windowID,
              "the skipped tick still saves the focus change (at most 2 s old);"
                  + " saved=\(String(describing: focusAfterSkippedTick)),"
                  + " model=\(String(describing: workspace.state.focused)),"
                  + " quietTicks=\(engine.reconcileQuietTicks)")
    }

    mutating func transitioningDisplayFramesDoNotHealFight() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b], clock: { CFAbsoluteTimeGetCurrent() + 10 })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        let tiled = Self.isolatedRecord(997_841, on: b, space: 8)
        tiled.offScreen = false
        engine.catalog.register(tiled)
        let ids: Set<WindowId> = [tiled.windowID]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: [:], discovered: [],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: ids)
        }
        let source = engine.store.activeWorkspace(for: b.id)!
        source.state = WorkspaceState(columns: [[tiled.windowID]], focused: tiled.windowID)
        engine.focusedWindowID = nil

        _ = engine.updateDisplayContexts(to: [a])
        check(engine.lastApplied[tiled.windowID] != nil,
              "unplug parks the retired display's windows on the holder")

        let returned = MonitorInfo(id: 903, workArea: b.workArea, frame: b.frame, uuid: b.uuid)
        _ = engine.updateDisplayContexts(to: [a, returned])
        check(engine.suspendedDisplays.contains(returned.id),
              "the returning display is suspended before its topology confirms")
        tiled.frame = Box(x: returned.frame.x + 200, y: 200, width: 400, height: 300)
        engine.lastApplied.removeAll()
        engine.applier.cancelPending(windowIDs: [tiled.windowID])
        engine.fullReconcile()
check(engine.lastApplied[tiled.windowID] == nil,
              "a frame on a suspended display is relocation in flight, not drift")
        engine.focusController.cancelPendingFocus()
    }

    mutating func offPageParkingDoesNotLeakOntoNeighbour() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
                            frame: Box(x: 100_000, y: 0, width: 1000, height: 800))
        let b = MonitorInfo(id: 902, workArea: Box(x: 101_000, y: -400, width: 1000, height: 800),
                            frame: Box(x: 101_000, y: -400, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        let workspace = engine.store.activeWorkspace(for: b.id)!
        workspace.state = WorkspaceState(columns: [[997_831], [997_832], [997_833], [997_834]], viewport: 1000)
        let boxes = engine.resolveTargetBoxes(monitor: b, workspaceIndex: 0, pinViewport: true)
        check(boxes[997_831].map { !$0.overlaps(a.frame) } == true,
              "off-page tiles use the same safe parking corner as inactive workspaces")
    }

    mutating func noFollowMoveOntoActiveWorkspaceKeepsThePageVisible() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        var config = Config()
        config.animationDurationMs = 220
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        Self.scriptedPlatform(of: engine).runningApplication = { _ in true }
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let displayed = Self.isolatedRecord(997_841, on: monitor, space: 7)
        let moved = Self.isolatedRecord(997_842, on: monitor, space: 7)
        let stayed = Self.isolatedRecord(997_843, on: monitor, space: 7)
        for record in [displayed, moved, stayed] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        engine.store.selectWorkspace(id: 2, for: monitor.id)
        engine.store.setActiveWorkspace(index: 0, for: monitor.id)
        let page = engine.store.activeWorkspace(for: monitor.id)!
        let parked = engine.store.workspaces(for: monitor.id).first { $0.id == 2 }!
        page.state = WorkspaceState(columns: [[displayed.windowID]], focused: displayed.windowID)
        parked.state = WorkspaceState(
            columns: [[moved.windowID], [stayed.windowID]],
            focused: moved.windowID
        )
        engine.focusedWindowID = moved.windowID
        engine.relayout(monitor: monitor, animated: false)
        engine.park(monitorID: monitor.id, workspaceIndex: 1)
        let area = engine.tilingArea(for: monitor)

        engine.moveNodeToWorkspace(target: .id(1), follow: false)

        let activeIndex = engine.store.activeWorkspaceIndex(for: monitor.id)
        check(
            engine.lastApplied[displayed.windowID]?.overlaps(area) == true,
            "a non-follow move onto the displayed workspace never parks its page: "
                + "the page window was written to \(String(describing: engine.lastApplied[displayed.windowID]))"
        )
        let focused = engine.focusedWindowID
        let focusedIndex = focused.flatMap { engine.assignment(of: $0)?.index }
        check(
            focusedIndex == activeIndex,
            "a non-follow move onto the displayed workspace focuses it, not the parked source: "
                + "focus=\(String(describing: focused)) index=\(String(describing: focusedIndex)) active=\(activeIndex)"
        )
        let targets = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: activeIndex)
        check(
            focused.flatMap { targets[$0] }?.overlaps(area) == true,
            "the focused window's published target is on the displayed page"
        )
        engine.relayout(monitor: monitor, animated: false)
        check(
            [displayed.windowID, moved.windowID].allSatisfy {
                engine.lastApplied[$0]?.overlaps(area) == true
            },
            "both page windows settle on screen after the move"
        )
        engine.focusController.cancelPendingFocus()
    }

    mutating func reconcileRecoversUnownedDispositions() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        Self.scriptedPlatform(of: engine).pointer = { Point(x: a.frame.x + 200, y: 200) }
        let tiled = Self.isolatedRecord(997_811, on: b, space: 8)
        let userFloat = Self.isolatedRecord(997_812, on: b, space: 8)
        userFloat.tilingMode = .userFloating
        let failedFloat = Self.isolatedRecord(997_813, on: b, space: 8)
        failedFloat.tilingMode = .writeFailureFloating
        let tracked = Self.isolatedRecord(997_814, on: b, space: 8, classification: .floatingTracked)
        let excluded = Self.isolatedRecord(997_815, on: b, space: 8, classification: .unmanaged)
        let overlay = Self.isolatedRecord(997_816, on: b, space: 8, classification: .floatingTracked)
        engine.catalog.claimFloating(overlay.windowID, owner: "overlay")
        let foreign = Self.isolatedRecord(997_817, on: b, space: 9)
        let records = [tiled, userFloat, failedFloat, tracked, excluded, overlay, foreign]
        let ids = Set(records.map(\.windowID))
        for record in records { engine.catalog.register(record) }
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: [:], discovered: records,
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: ids, listed: ids)
        }
        engine.fullReconcile()
        for record in [tiled, userFloat, failedFloat, tracked] {
            check(engine.assignment(of: record.windowID)?.monitor == b.id,
                  "reconcile restores ownership for \(record.classification)/\(record.tilingMode)")
        }
        check(engine.store.activeWorkspace(for: b.id)?.floating[userFloat.windowID] == userFloat.frame,
              "recovery retains an intentional floating disposition")
        for record in [excluded, overlay, foreign] {
            check(engine.assignment(of: record.windowID) == nil,
                  "recovery cannot appropriate excluded/overlay/foreign windows")
        }
        let snapshot = engine.snapshotForPersistence()
        engine.fullReconcile()
        check(snapshot.monitors == engine.snapshotForPersistence().monitors,
              "ownership repair is idempotent and never follows the pointer to another display")
        engine.focusController.cancelPendingFocus()
    }
}

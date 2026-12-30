import ApplicationServices
import Foundation
import WmCore
import WmKernel

private struct DeliveryProbe: Decodable {
    struct Waiting: Decodable {
        var id: WindowId
        var owner: String
        var stage: String
    }

    struct Unplaced: Decodable {
        var id: WindowId
        var owner: String
        var reason: String
        var requested: Box?
        var shown: Box?
    }

    var settling: Bool
    var outstanding: [Waiting]
    var unplaced: [Unplaced]
    var gaveUp: [WindowId]?
}

private struct StatusProbe: Decodable {
    var delivery: DeliveryProbe?
}

extension SelfTest {
    private func deliveryProbe(_ engine: Engine) -> DeliveryProbe? {
        guard let data = engine.statusJSON().data(using: .utf8) else { return nil }
        return (try? JSONDecoder().decode(StatusProbe.self, from: data))?.delivery
    }

    mutating func deliverySnapshotContracts() {
        let monitor = Self.isolatedDisplay(903, x: 102_000)
        var config = Config()
        config.visibleColumns = 3
        let laneClock = ManualLaneClock()
        let engine = Self.isolatedEngine(config: config, monitors: [monitor], laneClock: laneClock.clock)
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let pid: pid_t = 994_100
        let ids: [WindowId] = [994_101, 994_102, 994_103]
        let opened = CFAbsoluteTimeGetCurrent() - Engine.DragGate.minimumAge * 3
        let records = ids.map { id -> WindowRecord in
            let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid, createdAt: opened)
            record.offScreen = false
            engine.catalog.register(record)
            return record
        }
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
            columns: ids.map { [$0] }, focused: ids[0]
        )
        engine.focusedWindowID = ids[0]

        let lane = ApplicationLane.of(pid: pid)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        lane.async { entered.signal(); release.wait() }
        check(entered.wait(timeout: .now() + 2) == .success, "delivery fixture owns the app lane")

        let writeLock = NSLock()
        var written: [WindowId: Box] = [:]
        var positionWrites: [WindowId: Int] = [:]
        SelfTest.scriptedWriter(of: engine).write = { attribute, record, frame in
            let id = record.windowID
            writeLock.lock()
            written[id] = frame
            if attribute == .position {
                positionWrites[id, default: 0] += 1
            }
            writeLock.unlock()
            return true
        }
        defer { SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false } }

        SelfTest.scriptedWriter(of: engine).frames = { _ in [:] }
        engine.relayout(monitor: monitor, animated: false)
        let queued = deliveryProbe(engine)
        check(
            queued?.outstanding.map(\.id) == ids,
            "delivery lists the owed write for every tiled window, sorted by id"
        )
        check(
            queued?.outstanding.map(\.stage) == Array(repeating: "write", count: ids.count),
            "a write still queued on its app lane reports stage write"
        )
        let owners = queued?.outstanding.map(\.owner) ?? []
        check(
            owners == Array(repeating: "Display fixture", count: ids.count),
            "an owed write names the app that owns the window"
        )
        check(queued?.settling == false, "a publication with no cover and no pan does not settle")

        let drained = DispatchSemaphore(value: 0)
        let releaseVerify = DispatchSemaphore(value: 0)
        lane.async { drained.signal(); releaseVerify.wait() }
        release.signal()
        check(drained.wait(timeout: .now() + 2) == .success, "the app lane drains every queued write")
        check(
            deliveryProbe(engine)?.outstanding.map(\.stage)
                == Array(repeating: "verify", count: ids.count),
            "a frame written and applied but not yet verified reports stage verify"
        )

        let strangerID: WindowId = 994_104
        engine.applier.enqueue(
            WindowRecord(
                windowID: strangerID,
                pid: pid,
                ownerName: "stranger",
                title: "",
                classification: .tiled,
                frame: Box(x: 102_100, y: 100, width: 400, height: 300)
            ),
            frame: Box(x: 102_100, y: 100, width: 400, height: 300)
        )
        check(
            deliveryProbe(engine)?.outstanding.first { $0.id == strangerID }?.owner == "",
            "an owed write for a window outside the catalog has no owner"
        )

        let transitions = ScriptedTransitions()
        engine.transitionExtension = transitions
        _ = transitions.cover(
            monitor: monitor,
            viewport: monitor.workArea,
            entries: [
                TransitionEntry(
                    id: ids[0],
                    from: records[0].frame,
                    to: Box(x: 102_010, y: 10, width: 300, height: 200)
                )
            ],
            operation: FixtureTransitionOperation(),
            reveal: {},
            settled: {}
        )
        check(deliveryProbe(engine)?.settling == true, "an armed proxy cover settles the snapshot")
        transitions.cancel(on: monitor.id, except: [])

        SelfTest.scriptedWriter(of: engine).frames = { requested in
            writeLock.lock()
            defer { writeLock.unlock() }
            return requested.reduce(into: [WindowId: Box]()) { result, id in
                result[id] = written[id]
            }
        }
        releaseVerify.signal()
        Self.settle(laneClock, pids: [pid])
        check(
            deliveryProbe(engine)?.outstanding.isEmpty == true,
            "a drained and answered write leaves nothing outstanding"
        )

        SelfTest.scriptedWriter(of: engine).frames = { requested in
            writeLock.lock()
            defer { writeLock.unlock() }
            return requested.reduce(into: [WindowId: Box]()) { result, id in
                guard let frame = written[id] else { return }
                result[id] = id == ids[1]
                    ? Box(x: frame.x, y: frame.y, width: frame.width, height: frame.height + 10)
                    : frame
            }
        }
        engine.removeWindow(id: ids[2])
        engine.relayout(monitor: monitor, animated: false)
        Self.settle(laneClock, pids: [pid])
        let refused = deliveryProbe(engine)?.unplaced.first { $0.id == ids[1] }
        writeLock.lock()
        let target = written[ids[1]]
        let acceptedWrites = positionWrites[ids[1]]
        writeLock.unlock()
        let clamped = target.map {
            Box(x: $0.x, y: $0.y, width: $0.width, height: $0.height + 10)
        }
        check(
            target != nil && refused?.reason == "app-frame" && refused?.requested == target,
            "an app-frame entry reports the requested target"
        )
        check(
            clamped != target && refused?.shown == clamped,
            "an app-frame entry reports the frame the app shows instead"
        )

        engine.relayout(monitor: monitor, animated: false)
        Self.settle(laneClock, pids: [pid])
        writeLock.lock()
        let afterRepublish = positionWrites[ids[1]]
        writeLock.unlock()
        let kept = deliveryProbe(engine)?.unplaced.first { $0.id == ids[1] }
        check(
            afterRepublish == acceptedWrites,
            "an identical target the applier skips issues no new write"
        )
        check(
            kept?.reason == "app-frame" && kept?.requested == target && kept?.shown == clamped,
            "a skipped identical target keeps the requested and shown frames"
        )

        lane.sync {}
        engine.applier.forget(pid: pid)
        ApplicationLane.retire(pid: pid)

        let requested = Box(x: 102_300, y: 100, width: 300, height: 200)
        let shown = Box(x: 102_300, y: 100, width: 300, height: 260)
        engine.applier.accept(ids[1], infeasible: requested, shown: shown)
        engine.catalog.records[ids[2]]?.tilingMode = .writeFailureFloating
        let unplaced = deliveryProbe(engine)?.unplaced ?? []
        check(
            unplaced.map(\.id) == [ids[1], ids[2]],
            "unplaced names only the windows the engine is not placing, sorted by id"
        )
        check(
            unplaced.first?.reason == "app-frame" && unplaced.first?.requested == requested
                && unplaced.first?.shown == shown,
            "an app-frame entry carries the requested and shown frames"
        )
        check(
            unplaced.last?.reason == "write-failure" && unplaced.last?.requested == nil
                && unplaced.last?.shown == nil,
            "a demoted window is a write-failure entry with no frame pair"
        )
        check(deliveryProbe(engine)?.settling == false, "a finished publication settles again")
    }

    mutating func deliverySilentVerifyProbeRules() {
        let monitor = Self.isolatedDisplay(906, x: 105_000)
        var config = Config()
        config.animationDurationMs = 0
        let laneClock = ManualLaneClock()
        let engine = Self.engineFixture(monitors: [monitor], config: config, laneClock: laneClock.clock)
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let pid: pid_t = 996_000
        let id: WindowId = 996_001
        let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
        record.offScreen = false
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
            columns: [[id]], focused: id
        )
        engine.focusedWindowID = id

        let writeLock = NSLock()
        var attempts = 0
        var written: Box?
        var omit = true
        SelfTest.scriptedWriter(of: engine).write = { attribute, record, frame in
            let writtenID = record.windowID
            guard writtenID == id, attribute == .position else { return true }
            writeLock.lock()
            attempts += 1
            written = frame
            writeLock.unlock()
            return true
        }
        defer { SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false } }
        SelfTest.scriptedWriter(of: engine).frames = { requested in
            writeLock.lock()
            defer { writeLock.unlock() }
            if omit {
                omit = false
                return [:]
            }
            guard let written else { return [:] }
            return requested.reduce(into: [WindowId: Box]()) { result, requestedID in
                if requestedID == id { result[requestedID] = written }
            }
        }
        engine.relayout(monitor: monitor, animated: false)
        Self.settle(laneClock, pids: [pid])
        Self.settle(laneClock, pids: [pid])

        writeLock.lock()
        let landed = attempts
        writeLock.unlock()
        check(landed == 1, "a verify probe with no frame for the written id does not rewrite it")
        check(
            record.writeFailures == 0 && record.tilingMode == .tiled,
            "a silent verify probe leaves the record placed"
        )
        check(
            deliveryProbe(engine)?.outstanding.isEmpty == true,
            "a silent verify probe leaves nothing outstanding"
        )
    }

    mutating func deliverySecondSilentVerifyProbeRules() {
        let monitor = Self.isolatedDisplay(916, x: 115_000)
        var config = Config()
        config.animationDurationMs = 0
        let laneClock = ManualLaneClock()
        let engine = Self.engineFixture(monitors: [monitor], config: config, laneClock: laneClock.clock)
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let pid: pid_t = 996_200
        let id: WindowId = 996_201
        let other: WindowId = 996_202
        let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
        record.offScreen = false
        let second = Self.isolatedRecord(other, on: monitor, space: 7, pid: pid)
        second.offScreen = false
        engine.catalog.register(record)
        engine.catalog.register(second)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
            columns: [[id], [other]], focused: id
        )
        engine.focusedWindowID = id

        let writeLock = NSLock()
        var writes = 0
        var written: Box?
        var misses = 0
        SelfTest.scriptedWriter(of: engine).write = { _, record, frame in
            let writtenID = record.windowID
            guard writtenID == id else { return true }
            writeLock.lock()
            if written != frame {
                writes += 1
                written = frame
            }
            writeLock.unlock()
            return true
        }
        defer { SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false } }
        SelfTest.scriptedWriter(of: engine).frames = { requested in
            guard requested.contains(id) else { return [:] }
            writeLock.lock()
            misses += 1
            writeLock.unlock()
            return [:]
        }

        engine.relayout(monitor: monitor, animated: false)
        Self.settle(laneClock, pids: [pid])
        engine.removeWindow(id: other)
        engine.relayout(monitor: monitor, animated: false)
        Self.settle(laneClock, pids: [pid])

        writeLock.lock()
        let landed = writes
        let probeMisses = misses
        let target = written
        writeLock.unlock()
        let delivery = deliveryProbe(engine)
        check(
            probeMisses == 2 && landed == 2
                && target == engine.lastApplied[id]
                && record.writeFailures == 0
                && record.tilingMode == .tiled
                && delivery?.outstanding.isEmpty == true
                && delivery?.gaveUp == [],
            "a second silent verify probe in a row is still no information (misses \(probeMisses), writes \(landed))"
        )
    }

    mutating func deliveryVerifyWaitsForAnAnimatingFrame() {
        do {
            let monitor = Self.isolatedDisplay(918, x: 117_000)
            var config = Config()
            config.animationDurationMs = 0
            let laneClock = ManualLaneClock()
            let engine = Self.engineFixture(monitors: [monitor], config: config, laneClock: laneClock.clock)
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            let pid: pid_t = 997_400
            let id: WindowId = 997_401
            let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
            record.offScreen = false
            engine.catalog.register(record)
            engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
                columns: [[id]], focused: id
            )
            engine.focusedWindowID = id
            let target = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[id]!
            record.frame = Box(
                x: target.x - 24, y: target.y + 16,
                width: target.width - 12, height: target.height - 8
            )

            let writeLock = NSLock()
            var shown = record.frame
            var lastWritten = record.frame
            var probes = 0
            var positionWrites = 0
            SelfTest.scriptedWriter(of: engine).write = { attribute, record, frame in
                guard record.windowID == id else { return true }
                writeLock.lock()
                lastWritten = frame
                if attribute == .position { positionWrites += 1 }
                writeLock.unlock()
                return true
            }
            defer {
                SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false }
                SelfTest.scriptedWriter(of: engine).frames = { _ in [:] }
                engine.applier.forget(pid: pid)
                ApplicationLane.retire(pid: pid)
            }
            SelfTest.scriptedWriter(of: engine).frames = { requested in
                guard requested.contains(id) else { return [:] }
                writeLock.lock()
                defer { writeLock.unlock() }
                shown = Box(
                    x: shown.x + (lastWritten.x - shown.x) / 3,
                    y: shown.y + (lastWritten.y - shown.y) / 3,
                    width: shown.width + (lastWritten.width - shown.width) / 3,
                    height: shown.height + (lastWritten.height - shown.height) / 3
                )
                probes += 1
                return [id: shown]
            }

            engine.relayout(monitor: monitor, animated: false)
            Self.settle(laneClock, pids: [pid])
            Self.settle(laneClock, pids: [pid])

            writeLock.lock()
            let writes = positionWrites
            let probeCount = probes
            let settled = FrameApplier.verificationMatch(target, shown)
            writeLock.unlock()
            let accepted = engine.applier.acceptedConstraints()[id]
            let verifying = engine.applier.unsettledWrites().verifying.contains(id)
            check(
                settled && writes == 1 && accepted == nil && !verifying,
                "an animating window is verified once it settles without a rewrite (settled \(settled), probes \(probeCount), position writes \(writes), accepted \(accepted != nil), verifying \(verifying))"
            )
        }

        do {
            let monitor = Self.isolatedDisplay(919, x: 118_000)
            var config = Config()
            config.animationDurationMs = 0
            let laneClock = ManualLaneClock()
            let engine = Self.engineFixture(monitors: [monitor], config: config, laneClock: laneClock.clock)
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            let pid: pid_t = 997_410
            let id: WindowId = 997_411
            let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
            record.offScreen = false
            engine.catalog.register(record)
            engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
                columns: [[id]], focused: id
            )
            engine.focusedWindowID = id
            let writeLock = NSLock()
            var positionWrites = 0
            let queued = record.frame
            SelfTest.scriptedWriter(of: engine).write = { attribute, record, _ in
                guard record.windowID == id else { return true }
                if attribute == .position {
                    writeLock.lock()
                    positionWrites += 1
                    writeLock.unlock()
                }
                return true
            }
            defer {
                SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false }
                SelfTest.scriptedWriter(of: engine).frames = { _ in [:] }
                engine.applier.forget(pid: pid)
                ApplicationLane.retire(pid: pid)
            }
            SelfTest.scriptedWriter(of: engine).frames = { requested in
                requested.contains(id) ? [id: queued] : [:]
            }

            func rewritten() -> Bool {
                writeLock.lock()
                defer { writeLock.unlock() }
                return positionWrites > 1
            }
            engine.relayout(monitor: monitor, animated: false)
            SelfTest.drain(pids: [pid])
            while SelfTest.step(laneClock, pids: [pid]), !rewritten() {}
            writeLock.lock()
            let writes = positionWrites
            writeLock.unlock()
            check(
                writes > 1,
                "a window that keeps showing its queued frame is still rewritten by the first mismatch (position writes \(writes))"
            )
        }

        let reference = Box(x: 0, y: 0, width: 100, height: 100)
        for axis in [\Box.x, \.y, \.width, \.height] {
            var observed = reference
            observed[keyPath: axis] -= 0.25
            check(!FrameApplier.frameMoving(reference, observed), "sub-half-point jitter is stable on \(axis)")
            observed[keyPath: axis] -= 0.25
            check(FrameApplier.frameMoving(reference, observed), "half a point counts as movement on \(axis)")
            observed[keyPath: axis] -= 0.5
            check(FrameApplier.verificationMatch(reference, observed), "verification accepts one point on \(axis)")
            observed[keyPath: axis] -= 0.25
            check(!FrameApplier.verificationMatch(reference, observed), "verification rejects over one point on \(axis)")
        }
    }

    /// A window the display cannot show, minimized here before its read-back, reports a frame
    /// that neither confirms nor refuses the target. The verification ends unjudged: no
    /// constraint, and no probe re-armed every 50 ms for as long as the window stays hidden.
    mutating func deliveryMismatchOnAHiddenWindowEndsUnjudged() {
        do {
            let monitor = Self.isolatedDisplay(931, x: 128_000)
            var config = Config()
            config.animationDurationMs = 0
            let laneClock = ManualLaneClock()
            let engine = Self.engineFixture(monitors: [monitor], config: config, laneClock: laneClock.clock)
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            let pid: pid_t = 997_500
            let id: WindowId = 997_501
            let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
            record.offScreen = false
            engine.catalog.register(record)
            engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
                columns: [[id]], focused: id
            )
            engine.focusedWindowID = id
            let target = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[id]!
            record.frame = Box(
                x: target.x - 24, y: target.y + 16,
                width: target.width - 12, height: target.height - 8
            )

            let writeLock = NSLock()
            var probes = 0
            SelfTest.scriptedWriter(of: engine).write = { _, record, _ in record.windowID == id }
            defer {
                SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false }
                SelfTest.scriptedWriter(of: engine).frames = { _ in [:] }
                engine.applier.forget(pid: pid)
                ApplicationLane.retire(pid: pid)
            }
            SelfTest.scriptedWriter(of: engine).frames = { requested in
                guard requested.contains(id) else { return [:] }
                writeLock.lock()
                probes += 1
                writeLock.unlock()
                return [id: Box(x: target.x + 300, y: target.y, width: target.width, height: target.height)]
            }

            engine.relayout(monitor: monitor, animated: false)
            Self.drain(pids: [pid])
            record.offScreen = true
            Self.settle(laneClock, pids: [pid])

            writeLock.lock()
            let probeCount = probes
            writeLock.unlock()
            let accepted = engine.applier.acceptedConstraints()[id]
            let verifying = engine.applier.unsettledWrites().verifying.contains(id)
            check(
                probeCount == 2 && accepted == nil && !verifying,
                "a mismatch on a minimized window ends the verification unjudged (probes \(probeCount), accepted \(accepted != nil), verifying \(verifying))"
            )
        }
    }

    mutating func deliverySupersededGiveUpReportsNoFailure() {
        let monitor = Self.isolatedDisplay(917, x: 116_000)
        let laneClock = ManualLaneClock()
        let engine = Self.engineFixture(monitors: [monitor], laneClock: laneClock.clock)
        let pid: pid_t = 997_200
        let id: WindowId = 997_201
        let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
        record.offScreen = false
        engine.catalog.register(record)

        let landed = Box(x: 116_100, y: 100, width: 600, height: 460)
        let refused = Box(x: 116_140, y: 120, width: 500, height: 400)
        let lock = NSLock()
        var writes = 0
        var strikes = 0
        var blockerReady = false
        var newestWrites = 0
        let parked = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let traceDirectory = NSTemporaryDirectory()
            + "mac-overflow-superseded-give-up-\(UUID().uuidString)"
        let previousDestination = Trace.destinationOverride
        Trace.destinationOverride = Trace.Destination(
            directory: traceDirectory, isFixture: true
        )
        defer {
            release.signal()
            Trace.destinationOverride = previousDestination
            try? FileManager.default.removeItem(atPath: traceDirectory)
            SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false }
            engine.applier.forget(pid: pid)
            ApplicationLane.retire(pid: pid)
        }

        let struck = DispatchSemaphore(value: 0)
        SelfTest.scriptedWriter(of: engine).write = { attribute, record, frame in
            let writtenID = record.windowID
            guard writtenID == id else { return true }
            if frame == refused, attribute == .position {
                lock.lock()
                strikes += 1
                let strike = strikes
                lock.unlock()
                struck.signal()
                if strike == 10 {
                    DispatchQueue.global().async {
                        Trace.log({
                            parked.signal()
                            _ = release.wait(timeout: .now() + 10)
                            return "superseded give-up park"
                        }())
                    }
                    let ready = parked.wait(timeout: .now() + 2) == .success
                    lock.lock()
                    blockerReady = ready
                    lock.unlock()
                }
                return false
            }
            lock.lock()
            writes += 1
            lock.unlock()
            return true
        }

        /// The tenth refusal returns and the lane stops at the give-up's trace line, on the lock the
        /// parked block holds. Nothing observable says when it has, so the test gives it time.
        func letTheLaneReachTheGiveUp() {
            _ = DispatchSemaphore(value: 0).wait(timeout: .now() + 0.5)
        }

        engine.applier.enqueue(record, frame: landed, verifiable: false)
        Self.drain(pids: [pid])
        engine.applier.enqueue(record, frame: refused, verifiable: false)
        check(struck.wait(timeout: .now() + 2) == .success, "superseded give-up fixture: the first refusal is written")
        func refusal(_ strike: Int) -> Bool {
            ApplicationLane.of(pid: pid).sync {}
            return laneClock.fireNext() && struck.wait(timeout: .now() + 2) == .success
        }
        check((2...10).allSatisfy(refusal), "superseded give-up fixture: the ladder's waits bring the tenth refusal")
        letTheLaneReachTheGiveUp()
        engine.applier.enqueue(record, frame: landed, verifiable: false)
        lock.lock()
        newestWrites = writes
        lock.unlock()
        release.signal()
        Self.settle(laneClock, pids: [pid])

        lock.lock()
        let after = writes
        let finalStrikes = strikes
        lock.unlock()
        let trace = (try? String(
            contentsOfFile: traceDirectory + "/trace.log", encoding: .utf8
        )) ?? ""
        let delivery = deliveryProbe(engine)
        check(
            blockerReady && finalStrikes == 10
                && trace.contains("write FAILED id=\(id)")
                && after == newestWrites
                && delivery?.gaveUp == []
                && record.writeFailures == 0
                && record.tilingMode == .tiled,
            "a superseded give-up emits no failed report (parked \(blockerReady), strikes \(finalStrikes), trace \(trace.contains("write FAILED id=\(id)")), gaveUp \(delivery?.gaveUp ?? []), writes \(after)/\(newestWrites))"
        )
    }

    mutating func deliveryJSONContracts() {
        let monitor = Self.isolatedDisplay(904, x: 103_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let record = Self.isolatedRecord(994_201, on: monitor, space: 7, pid: 994_200)
        record.offScreen = false
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[record.windowID]])

        guard let data = engine.statusJSON().data(using: .utf8),
            let status = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            check(false, "status carries a delivery section")
            return
        }
        check(status["delivery"] is [String: Any], "status carries a delivery section")
        let delivery = status["delivery"] as? [String: Any] ?? [:]
        check(delivery["settling"] is Bool, "delivery settles as a JSON bool")
        check(delivery["outstanding"] is [Any], "delivery lists outstanding writes")
        check(delivery["unplaced"] is [Any], "delivery lists unplaced windows")
        check(delivery["gaveUp"] is [Any], "delivery lists the windows it stopped retrying")
    }

    mutating func deliveryGiveUpContracts() {
        let monitor = Self.isolatedDisplay(905, x: 104_000)
        let laneClock = ManualLaneClock()
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor], laneClock: laneClock.clock)
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let pid: pid_t = 995_000
        let ids: [WindowId] = [995_001, 995_002]
        for id in ids {
            let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
            record.offScreen = false
            engine.catalog.register(record)
        }
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
            columns: ids.map { [$0] }, focused: ids[0]
        )
        engine.focusedWindowID = ids[0]
        engine.relayout(monitor: monitor, animated: false)

        Self.settle(laneClock, pids: [pid])
        let refused = deliveryProbe(engine)
        check(
            refused?.gaveUp == ids,
            "a target write the applier stopped retrying appears in gaveUp, sorted"
        )
        check(
            refused?.outstanding.isEmpty == true,
            "a given-up target write is no longer outstanding"
        )
        check(refused?.settling == false, "a given-up target write still settles the snapshot")

        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        defer { SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false } }
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
            columns: [[ids[0]]], focused: ids[0]
        )
        engine.relayout(monitor: monitor, animated: false)
        Self.settle(laneClock, pids: [pid])
        Self.settle(laneClock, pids: [pid])
        check(
            deliveryProbe(engine)?.gaveUp == [ids[1]],
            "a later write that lands clears that window from gaveUp"
        )

        engine.forgetWindow(ids[1])
        check(
            deliveryProbe(engine)?.gaveUp == [],
            "a window destroyed after a give-up leaves gaveUp"
        )
    }

}

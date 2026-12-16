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
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let pid: pid_t = 994_100
        let ids: [WindowId] = [994_101, 994_102, 994_103]
        let records = ids.map { id -> WindowRecord in
            let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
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
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, deliveryProbe(engine)?.outstanding.isEmpty != true {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        check(
            deliveryProbe(engine)?.outstanding.isEmpty == true,
            "a drained and answered write leaves nothing outstanding"
        )

        while CFAbsoluteTimeGetCurrent() - records[1].createdAt
            < Engine.DragGate.minimumAge * 2 + 0.05
        {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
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
        let acceptDeadline = Date().addingTimeInterval(3)
        while Date() < acceptDeadline,
            deliveryProbe(engine)?.unplaced.first(where: { $0.id == ids[1] })?.reason != "app-frame"
        {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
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
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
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
        let engine = Self.engineFixture(monitors: [monitor], config: config)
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
        let deadline = Date().addingTimeInterval(1)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            writeLock.lock()
            let firstWriteLanded = attempts >= 1
            writeLock.unlock()
            if firstWriteLanded, !engine.applier.hasPendingWork { break }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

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
        let engine = Self.engineFixture(monitors: [monitor], config: config)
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
        SelfTest.scriptedWriter(of: engine).write = { attribute, record, frame in
            let writtenID = record.windowID
            guard writtenID == id, attribute == .position else { return true }
            writeLock.lock()
            writes += 1
            written = frame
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

        func pump(until ready: () -> Bool) {
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline, !ready() {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
        }

        engine.relayout(monitor: monitor, animated: false)
        pump {
            writeLock.lock()
            defer { writeLock.unlock() }
            return writes >= 1 && misses >= 1
        }
        engine.removeWindow(id: other)
        engine.relayout(monitor: monitor, animated: false)
        pump {
            writeLock.lock()
            defer { writeLock.unlock() }
            return writes >= 2 && misses >= 2
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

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
            let engine = Self.engineFixture(monitors: [monitor], config: config)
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
            var settled = false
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
                settled = FrameApplier.verificationMatch(lastWritten, shown)
                return [id: shown]
            }

            engine.relayout(monitor: monitor, animated: false)
            Self.pumpRunLoop(3) {
                writeLock.lock()
                let ready = positionWrites >= 1 && probes >= 1 && settled
                writeLock.unlock()
                return ready && !engine.applier.unsettledWrites().verifying.contains(id)
            }
            Self.pumpRunLoop(InteractionLatencyPolicy.frameVerificationDelay + 0.02) { false }

            writeLock.lock()
            let writes = positionWrites
            let probeCount = probes
            writeLock.unlock()
            let accepted = engine.applier.acceptedConstraints()[id]
            let verifying = engine.applier.unsettledWrites().verifying.contains(id)
            check(
                writes == 1 && accepted == nil && !verifying,
                "an animating window is verified once it settles without a rewrite (probes \(probeCount), position writes \(writes), accepted \(accepted != nil), verifying \(verifying))"
            )
        }

        do {
            let monitor = Self.isolatedDisplay(919, x: 118_000)
            var config = Config()
            config.animationDurationMs = 0
            let engine = Self.engineFixture(monitors: [monitor], config: config)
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

            engine.relayout(monitor: monitor, animated: false)
            Self.pumpRunLoop(0.3) { false }
            writeLock.lock()
            let writes = positionWrites
            writeLock.unlock()
            check(
                writes > 1,
                "a window that keeps showing its queued frame is still rewritten by the first mismatch (position writes \(writes))"
            )
        }

        check(
            !FrameApplier.frameMoving(
                Box(x: 0, y: 0, width: 100, height: 100),
                Box(x: 0.4, y: 0, width: 100, height: 100)
            ),
            "verification: a frame under half a point from the last look is not moving"
        )
        check(
            FrameApplier.frameMoving(
                Box(x: 0, y: 0, width: 100, height: 100),
                Box(x: 0, y: 0, width: 100, height: 99)
            ),
            "verification: a frame a point away from the last look is moving"
        )
    }

    mutating func deliverySupersededGiveUpReportsNoFailure() {
        let monitor = Self.isolatedDisplay(917, x: 116_000)
        let engine = Self.engineFixture(monitors: [monitor])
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

        SelfTest.scriptedWriter(of: engine).write = { attribute, record, frame in
            let writtenID = record.windowID
            guard writtenID == id else { return true }
            if frame == refused, attribute == .position {
                lock.lock()
                strikes += 1
                let strike = strikes
                lock.unlock()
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

        func pump(until ready: () -> Bool) {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline, !ready() {
                RunLoop.main.run(until: Date().addingTimeInterval(0.005))
            }
        }

        engine.applier.enqueue(record, frame: landed, verifiable: false)
        pump { !engine.applier.hasPendingWork }
        engine.applier.enqueue(record, frame: refused, verifiable: false)
        var queuedNewer = false
        pump {
            lock.lock()
            let ready = blockerReady
            let strike = strikes
            let queued = queuedNewer
            lock.unlock()
            if strike == 10, ready, !queued {
                _ = DispatchSemaphore(value: 0).wait(timeout: .now() + 0.5)
                engine.applier.enqueue(record, frame: landed, verifiable: false)
                lock.lock()
                newestWrites = writes
                lock.unlock()
                release.signal()
                queuedNewer = true
            }
            return queuedNewer && !engine.applier.hasPendingWork
        }

        lock.lock()
        let after = writes
        let finalStrikes = strikes
        lock.unlock()
        let trace = (try? String(
            contentsOfFile: traceDirectory + "/trace.log", encoding: .utf8
        )) ?? ""
        let delivery = deliveryProbe(engine)
        check(
            blockerReady && finalStrikes == 10 && queuedNewer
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
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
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

        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, (deliveryProbe(engine)?.gaveUp ?? []).count < ids.count {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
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
        let landedDeadline = Date().addingTimeInterval(3)
        while Date() < landedDeadline, deliveryProbe(engine)?.outstanding.isEmpty != true {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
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

import AppKit
import ApplicationServices
import Foundation
import WmCore
import WmKernel

extension SelfTest {
    mutating func refusedFrameRetriesOnNextPublication() {
        let monitor = Self.isolatedDisplay(924, x: 106_000)
        let laneClock = ManualLaneClock()
        let engine = Self.engineFixture(monitors: [monitor], laneClock: laneClock.clock)
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let pid: pid_t = 998_700
        let ids: [WindowId] = [998_701, 998_702, 998_703]
        let target = ids[1]
        var appOwned = monitor.workArea
        for (column, id) in ids.enumerated() {
            let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
            record.offScreen = false
            record.frame = Box(
                x: monitor.frame.x + 100 + Double(column) * 60,
                y: 100,
                width: 400,
                height: 300
            )
            if id == target { appOwned = record.frame }
            engine.catalog.register(record)
        }
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
            columns: ids.map { [$0] },
            focused: ids[0]
        )
        engine.focusedWindowID = ids[0]

        let lock = NSLock()
        var refusing = false
        var attempts = 0
        var shown = appOwned
        SelfTest.scriptedWriter(of: engine).write = { _, record, frame in
            let id = record.windowID
            lock.lock()
            defer { lock.unlock() }
            guard id == target else { return true }
            attempts += 1
            if refusing { return false }
            shown = frame
            return true
        }
        SelfTest.scriptedWriter(of: engine).frames = { _ in [:] }
        defer {
            SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false }
            SelfTest.scriptedWriter(of: engine).frames = { _ in [:] }
            engine.applier.forget(pid: pid)
            ApplicationLane.retire(pid: pid)
        }

        func snapshot() -> (attempts: Int, shown: Box) {
            lock.lock()
            defer { lock.unlock() }
            return (attempts, shown)
        }

        engine.relayout(monitor: monitor, animated: false)
        Self.settle(laneClock, pids: [pid])
        let landed = engine.lastApplied[target]
        check(
            landed.map { FrameApplier.verificationMatch($0, snapshot().shown) } == true,
            "retry fixture: the first publication lands its target"
        )

        lock.lock()
        shown = appOwned
        lock.unlock()
        check(
            landed.map { !FrameApplier.verificationMatch($0, appOwned) } == true,
            "retry fixture: the app restored its own frame after the accepted write"
        )

        engine.visibleColumnsByDisplay[monitor.display] = 3
        lock.lock()
        refusing = true
        let ladderBase = attempts
        lock.unlock()
        engine.relayout(monitor: monitor, animated: false)
        let refused = engine.lastApplied[target]
        check(
            refused != nil && refused != landed,
            "retry fixture: the refused publication carries a different target"
        )
        Self.settle(laneClock, pids: [pid])
        check(
            snapshot().attempts == ladderBase + 10,
            "retry: a refused target walks the ladder to its give-up (attempts \(snapshot().attempts - ladderBase))"
        )

        lock.lock()
        refusing = false
        let retryBase = attempts
        lock.unlock()
        engine.visibleColumnsByDisplay[monitor.display] = 2
        engine.relayout(monitor: monitor, animated: false)
        Self.settle(laneClock, pids: [pid])
        check(
            snapshot().attempts > retryBase,
            "retry: the next publication of the given-up frame writes again (attempts \(snapshot().attempts - retryBase))"
        )
        check(
            engine.lastApplied[target] == landed,
            "retry: the next publication carries the frame the cache already held"
        )
        check(
            landed.map { FrameApplier.verificationMatch($0, snapshot().shown) } == true,
            "retry: the retried write lands the window on that frame"
        )

        lock.lock()
        refusing = true
        let ladder2Base = attempts
        lock.unlock()
        engine.visibleColumnsByDisplay[monitor.display] = 3
        engine.relayout(monitor: monitor, animated: false)
        Self.settle(laneClock, pids: [pid])
        check(
            snapshot().attempts == ladder2Base + 10,
            "retry: a second refused target walks a full second ladder (attempts \(snapshot().attempts - ladder2Base))"
        )
        lock.lock()
        refusing = false
        let retry2Base = attempts
        lock.unlock()
        engine.visibleColumnsByDisplay[monitor.display] = 2
        engine.relayout(monitor: monitor, animated: false)
        Self.settle(laneClock, pids: [pid])
        check(
            snapshot().attempts > retry2Base,
            "retry: the next publication after the second give-up writes again (attempts \(snapshot().attempts - retry2Base))"
        )
        check(
            landed.map { FrameApplier.verificationMatch($0, snapshot().shown) } == true,
            "retry: the write after the second give-up lands the window on that frame"
        )
    }

    mutating func giveUpKeepsANewerPublicationInTheCache() {
        let laneClock = ManualLaneClock()
        let writer = ScriptedWriter()
        let applier = FrameApplier(writer: writer, clock: laneClock.clock)
        let pid: pid_t = 998_950
        let id: WindowId = 998_951
        let record = WindowRecord(
            windowID: id, pid: pid,
            ownerName: "give-up cache fixture", title: "", classification: .tiled,
            frame: Box(x: 100, y: 100, width: 400, height: 300)
        )
        let landed = Box(x: 260, y: 140, width: 600, height: 460)
        let refused = Box(x: 300, y: 160, width: 500, height: 400)

        let lock = NSLock()
        var writes = 0
        var strikes = 0
        var newestWrites = 0
        let struck = DispatchSemaphore(value: 0)
        let parked = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let traceDirectory = NSTemporaryDirectory()
            + "mac-overflow-give-up-\(UUID().uuidString)"
        let previousDestination = Trace.destinationOverride
        Trace.destinationOverride = Trace.Destination(
            directory: traceDirectory, isFixture: true
        )
        defer {
            release.signal()
            Trace.destinationOverride = previousDestination
            try? FileManager.default.removeItem(atPath: traceDirectory)
            applier.forget(pid: pid)
            ApplicationLane.retire(pid: pid)
        }

        writer.frames = { _ in [:] }
        writer.write = { attribute, record, frame in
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
                            return "give-up park"
                        }())
                    }
                    _ = parked.wait(timeout: .now() + 2)
                }
                return false
            }
            lock.lock()
            writes += 1
            lock.unlock()
            return true
        }

        applier.enqueue(record, frame: landed, verifiable: false)
        Self.drain(pids: [pid])
        applier.enqueue(record, frame: refused, verifiable: false)
        check(struck.wait(timeout: .now() + 2) == .success, "give-up fixture: the first refusal is written")
        func refusal(_ strike: Int) -> Bool {
            ApplicationLane.of(pid: pid).sync {}
            return laneClock.fireNext() && struck.wait(timeout: .now() + 2) == .success
        }
        /// The tenth refusal returns and the lane stops at the give-up's trace line, on the lock the
        /// parked block holds. Nothing observable says when it has, so the test gives it time.
        func letTheLaneReachTheGiveUp() {
            Thread.sleep(forTimeInterval: 0.5)
        }
        check((2...10).allSatisfy(refusal), "give-up fixture: the ladder's waits bring the tenth refusal")
        letTheLaneReachTheGiveUp()
        applier.enqueue(record, frame: landed, verifiable: false)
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
        check(
            finalStrikes == 10,
            "give-up: the newer publication is queued after the latest check (strikes \(finalStrikes))"
        )
        check(
            trace.contains("write FAILED id=\(id)"),
            "give-up: the refused lane reaches the give-up branch"
        )
        check(
            after == newestWrites,
            "give-up: a newer publication of the cached frame keeps its duplicate skip (writes \(after - newestWrites))"
        )
    }

    /// A lane drains its landings and its glide frames in two blocks. A landing queued after a
    /// glide frame rides the landing block scheduled first, and the frame block then wrote the old
    /// frame over the park, for a landing that reads nothing back.
    mutating func aParkLandingDropsTheGlideFrameQueuedBeforeIt() {
        let laneClock = ManualLaneClock()
        let writer = ScriptedWriter()
        let landed = LandedFrames()
        let applier = FrameApplier(writer: writer, applyFrame: { record, frame, _, _, _ in
            landed.append(record.windowID, frame)
            return true
        }, clock: laneClock.clock)
        let pid: pid_t = 998_965
        func window(_ id: WindowId) -> WindowRecord {
            WindowRecord(windowID: id, pid: pid, ownerName: "two windows of an app", title: "", classification: .tiled,
                         frame: Box(x: 0, y: 0, width: 400, height: 300))
        }
        let first = window(998_966)
        let second = window(998_967)
        defer {
            applier.forget(pid: pid)
            ApplicationLane.retire(pid: pid)
        }

        let home = Box(x: 100, y: 100, width: 400, height: 300)
        let gliding = Box(x: 300, y: 100, width: 400, height: 300)
        let parked = Box(x: -5000, y: 100, width: 400, height: 300)
        // The lane is held while the three are queued, so its blocks run in the order they took.
        let gate = DispatchSemaphore(value: 0)
        ApplicationLane.of(pid: pid).async { gate.wait() }
        applier.enqueue(first, frame: home)
        applier.stream(second, frame: gliding)
        applier.enqueue(second, frame: parked, verifiable: false)
        gate.signal()
        Self.drain(pids: [pid])
        check(landed.frames(of: second.windowID) == [parked],
              "a park landing drops the glide frame queued before it (wrote \(landed.frames(of: second.windowID)))")

        applier.stream(second, frame: gliding)
        Self.drain(pids: [pid])
        check(landed.frames(of: second.windowID).last == gliding,
              "a glide frame queued after the park landing is written")
    }

    /// A glide frame in flight when its window was forgotten wrote its frame into the cache
    /// after the forget had cleared it. The window server hands the number to the next window,
    /// whose first write then took the old frame as its reference and left its size unwritten.
    /// (Dec 18.)
    mutating func aForgottenWindowsGlideFrameDoesNotStayInTheCache() {
        let laneClock = ManualLaneClock()
        let writer = ScriptedWriter()
        // The write holds the lane until the forget has come and gone.
        let writing = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        var references: [Box?] = []
        var first = true
        let applier = FrameApplier(writer: writer, applyFrame: { _, _, reference, _, _ in
            references.append(reference)
            if first {
                first = false
                writing.signal()
                release.wait()
            }
            return true
        }, clock: laneClock.clock)
        let pid: pid_t = 998_975
        let id: WindowId = 998_976
        let start = Box(x: 0, y: 0, width: 400, height: 300)
        let record = WindowRecord(
            windowID: id, pid: pid, ownerName: "forgotten mid-glide", title: "", classification: .tiled,
            frame: start
        )
        defer {
            applier.forget(pid: pid)
            ApplicationLane.retire(pid: pid)
        }
        let gliding = Box(x: 300, y: 100, width: 400, height: 300)
        applier.stream(record, frame: gliding)
        writing.wait()
        applier.forget(window: id)
        release.signal()
        Self.drain(pids: [pid])
        check(references.count == 1, "fixture: the glide frame in flight was written (\(references.count) writes)")
        let newcomer = WindowRecord(
            windowID: id, pid: pid, ownerName: "the next window, same number", title: "", classification: .tiled,
            frame: start
        )
        applier.enqueue(newcomer, frame: gliding)
        Self.drain(pids: [pid])
        let last = references.last ?? nil
        check(references.count == 2 && last == start,
              "the next window's first landing is written, with its own frame as the reference (writes \(references.count), last reference \(last.map { "\($0.x),\($0.y) \($0.width)x\($0.height)" } ?? "none"))")
    }

    /// `delivery.outstanding` lists a window whose verification is at an end no longer: one whose
    /// frame cannot be read, and one that spent its rewrites.
    mutating func aVerificationThatEndedIsNotListedAsOutstanding() {
        for ending in ["unreadable", "spent"] {
            let pid: pid_t = 998_970
            let id: WindowId = 998_971
            let laneClock = ManualLaneClock()
            let writer = ScriptedWriter()
            let observed = Box(x: 40, y: 40, width: 400, height: 300)
            writer.frames = { asked in asked.reduce(into: [:]) { $0[$1] = observed } }
            let applier = FrameApplier(writer: writer, applyFrame: { _, _, _, _, _ in true }, clock: laneClock.clock)
            let record = WindowRecord(
                windowID: id, pid: pid,
                ownerName: "ended verification fixture", title: "", classification: .tiled,
                frame: Box(x: 0, y: 0, width: 400, height: 300)
            )
            let mismatches = MismatchCount()
            applier.onFrameMismatch = { _, _, _ in mismatches.add() }
            defer {
                applier.onFrameMismatch = nil
                applier.forget(pid: pid)
                ApplicationLane.retire(pid: pid)
            }

            applier.enqueue(record, frame: Box(x: 100, y: 100, width: 400, height: 300))
            Self.drain(pids: [pid])
            while mismatches.count == 0, Self.step(laneClock, pids: [pid]) {}
            check(mismatches.count >= 1, "\(ending) fixture: one mismatch lands")
            if ending == "unreadable" {
                writer.frames = { _ in [:] }
                _ = Self.step(laneClock, pids: [pid])
            } else {
                while Self.step(laneClock, pids: [pid]) {}
            }
            check(!applier.unsettledWrites().verifying.contains(id),
                  "a verification that is \(ending) is not listed as outstanding (verifying \(applier.unsettledWrites().verifying.sorted()))")
        }
    }

    mutating func glideDropsThePendingVerification() {
        let laneClock = ManualLaneClock()
        let writer = ScriptedWriter()
        let applier = FrameApplier(writer: writer, applyFrame: { _, frame, _, _, _ in
            FrameApplierGlideFixture.land(frame)
            return true
        }, clock: laneClock.clock)
        let pid: pid_t = 998_960
        let id: WindowId = 998_961
        let record = WindowRecord(
            windowID: id, pid: pid,
            ownerName: "glide verification fixture", title: "", classification: .tiled,
            frame: Box(x: 0, y: 0, width: 400, height: 300)
        )
        let stage = Box(x: -1000, y: 100, width: 400, height: 300)
        let glide = Box(x: -600, y: 100, width: 400, height: 300)
        FrameApplierGlideFixture.reset()
        writer.frames = { _ in [id: FrameApplierGlideFixture.server] }
        applier.onFrameMismatch = { _, _, _ in FrameApplierGlideFixture.noteMismatch() }
        defer {
            applier.onFrameMismatch = nil
            applier.forget(pid: pid)
            ApplicationLane.retire(pid: pid)
        }

        applier.enqueue(record, frame: stage)
        Self.drain(pids: [pid])
        applier.stream(record, frame: glide)
        Self.drain(pids: [pid])
        laneClock.advance(by: InteractionLatencyPolicy.frameVerificationDelay * 6)
        Self.drain(pids: [pid])

        check(
            FrameApplierGlideFixture.mismatches == 0 && FrameApplierGlideFixture.writes == [stage, glide],
            "glide: a glide frame drops the verification of the write it supersedes, so nothing rewrites the old frame"
        )
        check(
            applier.unsettledWrites().verifying.isEmpty,
            "glide: the dropped verification leaves no wake behind"
        )

        let landing = Box(x: 100, y: 100, width: 400, height: 300)
        applier.enqueue(record, frame: landing)
        Self.drain(pids: [pid])
        FrameApplierGlideFixture.server = Box(x: 130, y: 100, width: 400, height: 300)
        Self.settle(laneClock, pids: [pid])
        check(
            FrameApplierGlideFixture.mismatches == InteractionLatencyPolicy.frameVerificationRewrites + 1,
            "glide: the landing after the glide is verified again (mismatches \(FrameApplierGlideFixture.mismatches))"
        )
    }

    mutating func aWriteWhoseTransitionEndedIsNotRearmedForever() {
        let pid: pid_t = 998_970
        let ended = EndedTransitionFixture()
        let id: WindowId = 998_971
        let neighbour: WindowId = 998_972
        let latecomer: WindowId = 998_973
        let frames = [
            id: Box(x: 100, y: 100, width: 400, height: 300),
            neighbour: Box(x: 520, y: 100, width: 400, height: 300),
            latecomer: Box(x: 940, y: 100, width: 400, height: 300),
        ]
        func record(_ window: WindowId) -> WindowRecord {
            WindowRecord(
                windowID: window, pid: pid,
                ownerName: "ended transition fixture", title: "", classification: .tiled,
                frame: Box(x: 0, y: 0, width: 400, height: 300)
            )
        }
        let laneClock = ManualLaneClock()
        let writer = ScriptedWriter()
        writer.frames = { asked in asked.reduce(into: [:]) { $0[$1] = frames[$1] } }
        let applier = FrameApplier(writer: writer, applyFrame: { _, _, _, _, _ in true }, clock: laneClock.clock)
        defer {
            applier.forget(pid: pid)
            ApplicationLane.retire(pid: pid)
        }

        applier.enqueue(record(id), frame: frames[id]!, operation: ended)
        applier.enqueue(record(neighbour), frame: frames[neighbour]!)
        Self.drain(pids: [pid])
        check(
            applier.unsettledWrites().verifying == [id, neighbour],
            "ended transition fixture: both writes wait for their read-back"
        )
        ended.isLive = false
        Self.settle(laneClock, pids: [pid])
        check(
            !applier.unsettledWrites().verifying.contains(neighbour),
            "ended transition fixture: the lane ran a read-back that cleared the neighbour"
        )
        applier.enqueue(record(latecomer), frame: frames[latecomer]!)
        Self.settle(laneClock, pids: [pid])
        check(
            applier.unsettledWrites().verifying.isEmpty,
            "a write whose transition ended is not re-armed at every wake (still verifying \(applier.unsettledWrites().verifying.sorted()))"
        )
    }

    mutating func aLandingOnAVerifiedGlideFrameDoesNotProbeAgain() {
        let pid: pid_t = 998_990
        let id: WindowId = 998_991
        let record = WindowRecord(
            windowID: id, pid: pid,
            ownerName: "verified glide landing fixture", title: "", classification: .tiled,
            frame: Box(x: 0, y: 0, width: 400, height: 300)
        )
        let stage = Box(x: -1000, y: 100, width: 400, height: 300)
        let glide = Box(x: -600, y: 100, width: 400, height: 300)
        let lock = NSLock()
        var probes = 0
        let laneClock = ManualLaneClock()
        let writer = ScriptedWriter()
        writer.frames = { asked in
            if asked.contains(id) {
                lock.lock()
                probes += 1
                lock.unlock()
            }
            return asked.reduce(into: [:]) { $0[$1] = glide }
        }
        let applier = FrameApplier(writer: writer, applyFrame: { _, _, _, _, _ in true }, clock: laneClock.clock)
        defer {
            applier.forget(pid: pid)
            ApplicationLane.retire(pid: pid)
        }
        func probeCount() -> Int {
            lock.lock()
            defer { lock.unlock() }
            return probes
        }

        applier.enqueue(record, frame: stage, verifiable: false)
        applier.stream(record, frame: glide)
        applier.enqueue(record, frame: glide)
        Self.settle(laneClock, pids: [pid])
        check(
            probeCount() == 1,
            "verified glide landing fixture: a landing on a glide frame probes once (probes \(probeCount()))"
        )

        applier.enqueue(record, frame: glide)
        Self.settle(laneClock, pids: [pid])
        check(
            probeCount() == 1 && applier.unsettledWrites().verifying.isEmpty,
            "a landing on a glide frame the applier verified already does not probe again (probes \(probeCount()))"
        )
    }

    mutating func aLandingOnTheLastGlideFrameIsVerifiedAndAForcedSizeIsWritten() {
        let pid: pid_t = 998_980
        let lane = ApplicationLane.of(pid: pid)
        let id: WindowId = 998_981
        let record = WindowRecord(
            windowID: id, pid: pid,
            ownerName: "cached landing fixture", title: "", classification: .tiled,
            frame: Box(x: 0, y: 0, width: 400, height: 300)
        )
        let stage = Box(x: -1000, y: 100, width: 400, height: 300)
        let glide = Box(x: -600, y: 100, width: 400, height: 300)
        let writes = WriteLedger()
        let writer = ScriptedWriter()
        writer.frames = { asked in asked.reduce(into: [:]) { $0[$1] = glide } }
        let applier = FrameApplier(writer: writer, applyFrame: { _, frame, _, _, forceSize in
            writes.note(frame, forceSize)
            return true
        })
        defer {
            applier.forget(pid: pid)
            ApplicationLane.retire(pid: pid)
        }

        applier.enqueue(record, frame: stage)
        lane.sync {}
        check(
            applier.unsettledWrites().verifying.contains(id),
            "cached landing fixture: a plain landing waits for its read-back"
        )
        applier.stream(record, frame: glide)
        lane.sync {}
        applier.enqueue(record, frame: glide)
        lane.sync {}
        check(
            applier.unsettledWrites().verifying.contains(id),
            "the landing on a glide's last frame is verified like every other landing"
        )

        let landed = writes.entries.count
        applier.enqueue(record, frame: glide, verifiable: false, forceSize: true)
        lane.sync {}
        check(
            writes.entries.count == landed + 1 && writes.entries.last?.forceSize == true,
            "a forced size is written although the cached frame already holds it (writes \(writes.entries.count - landed))"
        )
    }
    mutating func anEndedTransitionReleasesItsLanding() {
        enum End { case beforeEnqueue, duringSuccess, duringFailure, beforeRetry }
        let pid: pid_t = 998_989
        let record = WindowRecord(
            windowID: 998_989, pid: pid, ownerName: "transition landing", title: "",
            classification: .tiled, frame: Box(x: 0, y: 0, width: 400, height: 300)
        )
        for end in [End.beforeEnqueue, .duringSuccess, .duringFailure, .beforeRetry] {
            let clock = ManualLaneClock()
            let operation = EndedTransitionFixture()
            let applier = FrameApplier(writer: ScriptedWriter(), applyFrame: { _, _, _, _, _ in
                if end != .beforeRetry { operation.isLive = false }
                return end == .duringSuccess
            }, clock: clock.clock)
            defer {
                applier.forget(pid: pid)
                ApplicationLane.retire(pid: pid)
            }
            var successes: [WindowId] = []
            var failures: [WindowId] = []
            applier.onWriteResults = { ok, bad in
                successes += ok.map(\.windowID)
                failures += bad.map(\.windowID)
            }
            if end == .beforeEnqueue { operation.isLive = false }
            applier.enqueue(record, frame: Box(x: 50, y: 50, width: 400, height: 300), operation: operation)
            Self.drain(pids: [pid])
            if end == .beforeRetry { operation.isLive = false }
            Self.settle(clock, pids: [pid])
            check(!applier.hasPendingWork && applier.unsettledWrites().queued.isEmpty,
                  "ended transition releases pending landing: \(end)")
            check(successes == (end == .duringSuccess ? [record.windowID] : []) && failures.isEmpty,
                  "only a completed landing reports success: \(end)")
        }
    }

    mutating func anEndedTransitionDropsItsVerificationAttemptsToo() {
        let pid: pid_t = 998_996
        let ended = EndedTransitionFixture()
        let id: WindowId = 998_997
        let target = Box(x: 100, y: 100, width: 400, height: 300)
        let observed = Box(x: 140, y: 100, width: 400, height: 300)
        let record = WindowRecord(
            windowID: id, pid: pid,
            ownerName: "ended mismatch fixture", title: "", classification: .tiled,
            frame: Box(x: 0, y: 0, width: 400, height: 300)
        )
        let lock = NSLock()
        var mismatches = 0
        var probes = 0
        let laneClock = ManualLaneClock()
        let writer = ScriptedWriter()
        writer.frames = { asked in
            if asked.contains(id) {
                lock.lock()
                probes += 1
                lock.unlock()
            }
            return asked.reduce(into: [:]) { $0[$1] = observed }
        }
        let applier = FrameApplier(writer: writer, applyFrame: { _, _, _, _, _ in true }, clock: laneClock.clock)
        applier.onFrameMismatch = { _, _, _ in
            lock.lock()
            mismatches += 1
            lock.unlock()
        }
        defer {
            applier.onFrameMismatch = nil
            applier.forget(pid: pid)
            ApplicationLane.retire(pid: pid)
        }
        func count(_ value: (inout Int) -> Int) -> Int {
            lock.lock()
            defer { lock.unlock() }
            return value(&mismatches)
        }

        applier.enqueue(record, frame: target, operation: ended)
        Self.drain(pids: [pid])
        while Self.step(laneClock, pids: [pid]), count({ $0 }) == 0 {}
        check(count { $0 } >= 1, "ended mismatch fixture: one mismatch lands before the transition ends")
        lock.lock()
        let probesAtEnd = probes
        lock.unlock()

        ended.isLive = false
        Self.settle(laneClock, pids: [pid])
        check(
            !applier.unsettledWrites().verifying.contains(id),
            "an item whose transition ended drops its verification attempt state (verifying \(applier.unsettledWrites().verifying.sorted()))"
        )
        lock.lock()
        let probeTotal = probes
        lock.unlock()
        check(
            probeTotal == probesAtEnd,
            "an ended transition stops probing after its verification is dropped (probes \(probeTotal - probesAtEnd) more)"
        )
    }

    mutating func aLandingWhoseWindowLeftBeforeTheSettleIsNotRearmedForever() {
        let screen = MonitorInfo(id: 927, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                                 frame: Box(x: 0, y: 0, width: 1000, height: 800))
        let pid: pid_t = 994_081
        let id: WindowId = 81
        let laneClock = ManualLaneClock()
        func fixture() -> Engine {
            let engine = Self.engineFixture(monitors: [screen], laneClock: laneClock.clock)
            engine.transitionExtension = ScriptedTransitions()
            SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
            SelfTest.scriptedPlatform(of: engine).pointer = { Point(x: 500, y: 400) }
            engine.catalog.register(
                WindowRecord(
                    windowID: id, pid: pid, ownerName: "ended settle fixture", title: "",
                    classification: .tiled, frame: Box(x: 10, y: 10, width: 400, height: 700)
                )
            )
            engine.store.workspaces(for: screen.id)[0].state = WorkspaceState(columns: [[id]], focused: id)
            engine.relayout(monitor: screen, animated: false)
            ApplicationLane.of(pid: pid).sync {}
            return engine
        }
        for leavesBeforeTheSettle in [false, true] {
            let engine = fixture()
            let operation = Self.holdTransition([81], on: screen.id, in: engine, onEnd: { _ in
                engine.settleAfterPublication(on: screen.id)
            })
            operation.applyFrame(id, Box(x: 30, y: 20, width: 420, height: 700), forceSize: false)
            ApplicationLane.of(pid: pid).sync {}
            if leavesBeforeTheSettle { engine.catalog.records[id]!.offScreen = true }
            engine.stopTransitions(on: screen.id)
            ApplicationLane.of(pid: pid).sync {}
            Self.settle(laneClock, pids: [pid])
            let still = engine.applier.unsettledWrites().verifying
            check(still.isEmpty,
                  leavesBeforeTheSettle
                      ? "a landing whose window left before the settle is not re-armed at every wake (still verifying \(still.sorted()))"
                      : "ended settle fixture: a landing followed by its settle's write is read back once and released (\(still.sorted()))")
            engine.focusController.cancelPendingFocus()
            engine.applier.forget(window: id)
        }
    }
}

private final class EndedTransitionFixture: TransitionOperation {
    let id: UInt64 = 0
    let monitor: MonitorId = 0
    private let lock = NSLock()
    private var live = true

    var isLive: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return live
        }
        set {
            lock.lock()
            live = newValue
            lock.unlock()
        }
    }

    func applyFrame(_ window: WindowId, _ frame: Box, forceSize: Bool) {}
    func dispatchFrame(_ window: WindowId, _ frame: Box, forceSize: Bool) -> Bool { false }
    func raise(_ windows: [WindowId]) {}
}

private final class WriteLedger {
    private let lock = NSLock()
    private var noted: [(frame: Box, forceSize: Bool)] = []

    var entries: [(frame: Box, forceSize: Bool)] {
        lock.lock()
        defer { lock.unlock() }
        return noted
    }

    func note(_ frame: Box, _ forceSize: Bool) {
        lock.lock()
        noted.append((frame, forceSize))
        lock.unlock()
    }
}

private enum FrameApplierGlideFixture {
    private static let lock = NSLock()
    private static var serverBox = Box(x: 0, y: 0, width: 0, height: 0)
    private static var written: [Box] = []
    private static var mismatchCount = 0

    static var server: Box {
        get {
            lock.lock()
            defer { lock.unlock() }
            return serverBox
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            serverBox = newValue
        }
    }

    static var writes: [Box] {
        lock.lock()
        defer { lock.unlock() }
        return written
    }

    static var mismatches: Int {
        lock.lock()
        defer { lock.unlock() }
        return mismatchCount
    }

    static func land(_ frame: Box) {
        lock.lock()
        defer { lock.unlock() }
        serverBox = frame
        written.append(frame)
    }

    static func noteMismatch() {
        lock.lock()
        defer { lock.unlock() }
        mismatchCount += 1
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        serverBox = Box(x: 0, y: 0, width: 0, height: 0)
        written = []
        mismatchCount = 0
    }
}

private final class MismatchCount {
    private let lock = NSLock()
    private var added = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return added
    }

    func add() {
        lock.lock()
        defer { lock.unlock() }
        added += 1
    }
}

private final class LandedFrames {
    private let lock = NSLock()
    private var landed: [(WindowId, Box)] = []

    func append(_ id: WindowId, _ frame: Box) {
        lock.lock()
        defer { lock.unlock() }
        landed.append((id, frame))
    }

    func frames(of id: WindowId) -> [Box] {
        lock.lock()
        defer { lock.unlock() }
        return landed.filter { $0.0 == id }.map(\.1)
    }
}

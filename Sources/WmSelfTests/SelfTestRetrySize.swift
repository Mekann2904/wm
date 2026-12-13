import AppKit
import ApplicationServices
import Foundation
import WmCore
import WmKernel

extension SelfTest {
    mutating func frameRetryKeepsTheSizeThatLanded() {
        var config = Config()
        config.visibleColumns = 1
        config.innerGap = 5
        config.outerGap = 10

        do {
            let monitor = Self.isolatedDisplay(930, x: 106_500)
            let engine = Self.engineFixture(monitors: [monitor], config: config)
            let pid: pid_t = 998_900
            let id: WindowId = 998_901
            let record = Self.retrySizeFixtureRecord(id, on: monitor, pid: pid, engine: engine)
            let probe = FrameRetrySizeProbe(id: id)
            probe.attach(to: engine)
            defer { Self.tearDownRetrySizeFixture(engine, pid: pid) }

            let target = Box(x: monitor.frame.x + 300, y: 120, width: 600, height: 460)
            engine.applyFrame(id, target, on: monitor.id)
            Self.pumpRetrySize(2.5) { probe.counts().position >= 10 }
            Self.pumpRetrySize(0.3)
            let refused = probe.counts()
            check(
                refused == (size: 1, position: 10),
                "retry size: a position-refusing ladder writes its size once (size \(refused.size), position \(refused.position))"
            )
            check(
                engine.gaveUpWrites.contains(id) && record.writeFailures == 1,
                "retry size: that ladder ends in the give-up (gaveUp \(engine.gaveUpWrites.contains(id)), failures \(record.writeFailures))"
            )
        }

        do {
            let monitor = Self.isolatedDisplay(931, x: 107_500)
            let engine = Self.engineFixture(monitors: [monitor], config: config)
            let pid: pid_t = 998_910
            let id: WindowId = 998_911
            _ = Self.retrySizeFixtureRecord(id, on: monitor, pid: pid, engine: engine)
            let probe = FrameRetrySizeProbe(id: id)
            probe.attach(to: engine)
            defer { Self.tearDownRetrySizeFixture(engine, pid: pid) }
            probe.acceptPosition(after: 1)

            let target = Box(x: monitor.frame.x + 300, y: 120, width: 600, height: 460)
            engine.applyFrame(id, target, on: monitor.id)
            Self.pumpRetrySize(1.0) { probe.counts().position >= 2 }
            Self.pumpRetrySize(0.2)
            let once = probe.counts()
            check(
                once == (size: 1, position: 2),
                "retry size: one refusal then acceptance writes the size once (size \(once.size), position \(once.position))"
            )
            check(
                engine.lastApplied[id] == target,
                "retry size: the accepted retry lands the target"
            )
        }

        do {
            let monitor = Self.isolatedDisplay(932, x: 108_500)
            let engine = Self.engineFixture(monitors: [monitor], config: config)
            let pid: pid_t = 998_920
            let id: WindowId = 998_921
            let record = Self.retrySizeFixtureRecord(id, on: monitor, pid: pid, engine: engine)
            let probe = FrameRetrySizeProbe(id: id)
            probe.attach(to: engine)
            defer { Self.tearDownRetrySizeFixture(engine, pid: pid) }

            let target = Box(x: monitor.frame.x + 260, y: 160, width: record.frame.width, height: record.frame.height)
            engine.applyFrame(id, target, on: monitor.id, forceSize: true)
            Self.pumpRetrySize(2.5) { probe.counts().position >= 10 }
            Self.pumpRetrySize(0.3)
            let forced = probe.counts()
            check(
                forced == (size: 10, position: 10),
                "retry size: a forced rewrite keeps resending its size on every retry (size \(forced.size), position \(forced.position))"
            )
        }

        do {
            let pid: pid_t = 998_930
            let id: WindowId = 998_931
            let element = AXUIElementCreateSystemWide()
            let record = WindowRecord(
                windowID: id, pid: pid, element: element, appElement: element,
                ownerName: "retry size fixture", title: "", classification: .tiled,
                frame: Box(x: 100, y: 100, width: 400, height: 300)
            )
            let writer = ScriptedWriter()
            let applier = FrameApplier(writer: writer)
            let probe = FrameRetrySizeProbe(id: id)
            probe.attach(to: writer)
            probe.refuseSize()
            probe.acceptPosition(after: 0)
            defer {
                applier.forget(pid: pid)
                ApplicationLane.retire(pid: pid)
            }

            applier.enqueue(
                record,
                frame: Box(x: 260, y: 140, width: 600, height: 460),
                verifiable: false,
                anchoredRight: true
            )
            Self.pumpRetrySize(2.5) { probe.counts().size >= 10 }
            Self.pumpRetrySize(0.3)
            let refused = probe.counts()
            check(
                refused == (size: 10, position: 10),
                "retry size: a refused size is resent on every strike (size \(refused.size), position \(refused.position))"
            )
        }

        do {
            let monitor = Self.isolatedDisplay(933, x: 109_500)
            let engine = Self.engineFixture(monitors: [monitor], config: config)
            let pid: pid_t = 998_940
            let id: WindowId = 998_941
            _ = Self.retrySizeFixtureRecord(id, on: monitor, pid: pid, engine: engine)
            let probe = FrameRetrySizeProbe(id: id)
            probe.attach(to: engine)
            defer { Self.tearDownRetrySizeFixture(engine, pid: pid) }

            engine.applyFrame(
                id,
                Box(x: monitor.frame.x + 300, y: 120, width: 600, height: 460),
                on: monitor.id
            )
            Self.pumpRetrySize(2.5) { probe.counts().position >= 10 }
            Self.pumpRetrySize(0.3)
            let givenUp = probe.counts()

            probe.acceptPosition(after: 0)
            engine.applyFrame(
                id,
                Box(x: monitor.frame.x + 360, y: 140, width: 640, height: 520),
                on: monitor.id
            )
            Self.pumpRetrySize(0.6) { probe.counts().position > givenUp.position }
            Self.pumpRetrySize(0.2)
            let republished = probe.counts()
            check(
                republished == (size: givenUp.size + 1, position: givenUp.position + 1),
                "retry size: a publication after a give-up writes its new size on the first strike (size +\(republished.size - givenUp.size), position +\(republished.position - givenUp.position))"
            )
        }
    }

    private static func retrySizeFixtureRecord(
        _ id: WindowId, on monitor: MonitorInfo, pid: pid_t, engine: Engine
    ) -> WindowRecord {
        let record = Self.isolatedRecord(id, on: monitor, space: 7, pid: pid)
        record.offScreen = false
        record.frame = Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 300)
        engine.catalog.register(record)
        engine.activeSpaceID = 7
        engine.spaceOfDisplay[monitor.id] = 7
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
            columns: [[id]], focused: id
        )
        engine.focusedWindowID = id
        return record
    }

    private static func tearDownRetrySizeFixture(_ engine: Engine, pid: pid_t) {
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false }
        SelfTest.scriptedWriter(of: engine).frames = { _ in [:] }
        engine.applier.forget(pid: pid)
        ApplicationLane.retire(pid: pid)
    }

    private static func pumpRetrySize(_ seconds: TimeInterval, until ready: () -> Bool = { false }) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, !ready() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
    }
}

private final class FrameRetrySizeProbe {
    private let lock = NSLock()
    private let id: WindowId
    private var sizeWrites = 0
    private var positionWrites = 0
    private var acceptsSize = true
    private var acceptsAfter = Int.max

    init(id: WindowId) {
        self.id = id
    }

    func attach(to engine: Engine) {
        attach(to: SelfTest.scriptedWriter(of: engine))
    }

    func attach(to writer: ScriptedWriter) {
        writer.write = { [self] attribute, record, _ in
            guard record.windowID == self.id else { return true }
            lock.lock()
            defer { lock.unlock() }
            if attribute == .position {
                positionWrites += 1
                return positionWrites > acceptsAfter
            }
            if attribute == .size {
                sizeWrites += 1
                return acceptsSize
            }
            return true
        }
        writer.frames = { _ in [:] }
    }

    func acceptPosition(after count: Int) {
        lock.lock()
        acceptsAfter = count
        lock.unlock()
    }

    func refuseSize() {
        lock.lock()
        acceptsSize = false
        lock.unlock()
    }

    func counts() -> (size: Int, position: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (sizeWrites, positionWrites)
    }
}

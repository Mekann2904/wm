import AppKit
import ApplicationServices
import Foundation
import WmCore
import WmKernel

extension SelfTest {

    mutating func openReassertProbesBeforeRewriting() {
        let probe = OpenReassertProbe()
        let steadyPID: pid_t = 993_511
        let driftPID: pid_t = 993_611
        let steadyID: WindowId = 993_504
        let driftID: WindowId = 993_604
        let steady = makeOpenReassertFixture(
            probe: probe, monitorID: 993, x: 100_000, pid: steadyPID, ids: [993_501, 993_502, 993_503]
        )
        let drift = makeOpenReassertFixture(
            probe: probe, monitorID: 994, x: 101_000, pid: driftPID, ids: [993_601, 993_602, 993_603]
        )
        let pids = [steadyPID, driftPID]
        defer {
            for (engine, pid) in [(steady, steadyPID), (drift, driftPID)] {
                engine.applier.forget(pid: pid)
                ApplicationLane.retire(pid: pid)
                SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false }
            }
        }
        pumpOpenReassert(to: CFAbsoluteTimeGetCurrent() + 0.1, pids: pids, engines: [steady, drift])

        let startedAt = CFAbsoluteTimeGetCurrent()
        openAdoptedWindow(steady, steadyID, pid: steadyPID)
        openAdoptedWindow(drift, driftID, pid: driftPID)
        pumpOpenReassert(to: startedAt + 0.3, pids: pids, engines: [steady, drift]) {
            probe.hasWritten(steadyID) && probe.hasWritten(driftID)
        }
        let steadyFirst = probe.writes(steadyID)
        let driftFirst = probe.writes(driftID)
        let steadyProbesFirst = probe.probeCount(steadyID)
        let driftFrame = probe.writtenFrame(driftID).map {
            Box(x: $0.x + 40, y: $0.y, width: $0.width, height: $0.height)
        }
        check(
            steadyFirst["position"] == 1 && steadyFirst["size"] == 1,
            "open: the first publication writes the adopted window once (position \(steadyFirst["position"] ?? 0), size \(steadyFirst["size"] ?? 0))"
        )
        check(
            driftFirst["position"] == 1 && driftFirst["size"] == 1,
            "open: the drifted fixture's first publication writes once (position \(driftFirst["position"] ?? 0), size \(driftFirst["size"] ?? 0))"
        )
        if let driftFrame {
            probe.restore(driftFrame, for: driftID, at: startedAt + 0.55)
        }
        pumpOpenReassert(to: startedAt + 0.7, pids: pids, engines: [steady, drift])
        let steadyAfter = probe.writes(steadyID)
        let driftAfter = probe.writes(driftID)
        let steadyProbes = probe.probeCount(steadyID)
        let driftWriteAt = probe.lastWriteAt(driftID)
        check(
            steadyProbes > steadyProbesFirst,
            "open: the 0.6 s closure probes the adopted window (probes \(steadyProbesFirst) -> \(steadyProbes))"
        )
        check(
            steadyAfter["position"] == 1 && steadyAfter["size"] == 1,
            "open: a frame already in place is not rewritten at 0.6 s (position 1 -> \(steadyAfter["position"] ?? 0), size 1 -> \(steadyAfter["size"] ?? 0))"
        )
        check(
            (driftAfter["position"] ?? 0) > (driftFirst["position"] ?? 0)
                && (driftAfter["size"] ?? 0) > (driftFirst["size"] ?? 0)
                && driftWriteAt - startedAt >= 0.5,
            "open: an app that restored its own frame still gets the 0.6 s rewrite (last write at \(String(format: "%.2f s", driftWriteAt - startedAt)))"
        )
    }

    mutating func openReassertPageSwitchAndMissingProbeRules() {
        let probe = OpenReassertProbe()
        let switchPID: pid_t = 993_711
        let missingPID: pid_t = 993_811
        let switchID: WindowId = 993_704
        let missingID: WindowId = 993_804
        let switched = makeOpenReassertFixture(
            probe: probe, monitorID: 995, x: 102_000, pid: switchPID, ids: [993_701, 993_702, 993_703]
        )
        let missing = makeOpenReassertFixture(
            probe: probe, monitorID: 996, x: 103_000, pid: missingPID, ids: [993_801, 993_802, 993_803]
        )
        let pids = [switchPID, missingPID]
        defer {
            for (engine, pid) in [(switched, switchPID), (missing, missingPID)] {
                engine.applier.forget(pid: pid)
                ApplicationLane.retire(pid: pid)
                SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false }
            }
        }
        pumpOpenReassert(to: CFAbsoluteTimeGetCurrent() + 0.1, pids: pids, engines: [switched, missing])

        let monitor = switched.store.monitors[0]
        _ = switched.store.selectWorkspace(id: 2, for: monitor.id)
        switched.store.setActiveWorkspace(index: 0, for: monitor.id)
        let startedAt = CFAbsoluteTimeGetCurrent()
        openAdoptedWindow(switched, switchID, pid: switchPID)
        openAdoptedWindow(missing, missingID, pid: missingPID)
        pumpOpenReassert(to: startedAt + 0.3, pids: pids, engines: [switched, missing]) {
            probe.hasWritten(switchID) && probe.hasWritten(missingID)
        }
        probe.omitNextProbe(missingID, after: startedAt + 0.5)
        _ = switched.switchWorkspace(monitorID: monitor.id, toIndex: 1, forceInstant: true)
        pumpOpenReassert(to: startedAt + 0.45, pids: pids, engines: [switched, missing]) {
            (probe.writes(switchID)["position"] ?? 0) >= 2
        }
        let switchedWrites = probe.writes(switchID)
        let switchedFrame = probe.writtenFrame(switchID)
        pumpOpenReassert(to: startedAt + 0.75, pids: pids, engines: [switched, missing])
        let switchedAfter = probe.writes(switchID)
        let switchedPosition = (switchedAfter["position"] ?? 0) - (switchedWrites["position"] ?? 0)
        let switchedSize = (switchedAfter["size"] ?? 0) - (switchedWrites["size"] ?? 0)
        check(
            switchedPosition == 0 && switchedSize == 0
                && probe.writtenFrame(switchID) == switchedFrame,
            "open: a page switch during the 0.6 s window writes nothing (position +\(switchedPosition), size +\(switchedSize))"
        )
        let missingAfter = probe.writes(missingID)
        let missingWriteAt = probe.lastWriteAt(missingID) - startedAt
        check(
            missingAfter["position"] == 2 && missingAfter["size"] == 2
                && missingWriteAt >= 0.5,
            "open: a missing observation at 0.6 s still writes the target (position \(missingAfter["position"] ?? 0), size \(missingAfter["size"] ?? 0), last write at \(String(format: "%.2f s", missingWriteAt)))"
        )
    }

    /// The publication that admits a window glides it; the frames the transition
    /// plugin streams for it must reach the window, as they do for its neighbours.
    mutating func openingGlideFramesReachTheWindow() {
        let probe = OpenReassertProbe()
        let pid: pid_t = 993_711
        let monitorID: MonitorId = 995
        let residentID: WindowId = 993_701
        let newcomerID: WindowId = 993_704
        let engine = makeOpenReassertFixture(
            probe: probe, monitorID: monitorID, x: 102_000, pid: pid, ids: [residentID]
        )
        defer {
            engine.applier.forget(pid: pid)
            ApplicationLane.retire(pid: pid)
            SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false }
        }
        pumpOpenReassert(to: CFAbsoluteTimeGetCurrent() + 0.1, pids: [pid], engines: [engine])
        let monitor = engine.store.monitors[0]
        let transitions = ScriptedTransitions()
        engine.transitionExtension = transitions

        openAdoptedWindow(engine, newcomerID, pid: pid)
        pumpOpenReassert(to: CFAbsoluteTimeGetCurrent() + 0.1, pids: [pid], engines: [engine])
        let publication = transitions.published.last
        check(
            publication.map { $0.opening.contains(newcomerID) && !$0.snap.contains(newcomerID) } == true,
            "open glide: the publication that admits the window glides it"
        )
        check(
            probe.writes(newcomerID).isEmpty,
            "open glide: nothing is written for the window before the plugin moves it"
        )
        guard let target = publication?.targets[newcomerID], let record = engine.catalog.records[newcomerID] else { return }
        let opened = Box(x: monitor.frame.x + 200, y: 150, width: 400, height: 300)
        let suppressed = engine.frameWriteSuppressed(record, to: monitor.id)
        for step in 1...3 {
            let t = Double(step) / 4
            let frame = Box(
                x: opened.x + (target.x - opened.x) * t, y: opened.y + (target.y - opened.y) * t,
                width: opened.width + (target.width - opened.width) * t,
                height: opened.height + (target.height - opened.height) * t
            )
            engine.dispatchFrame(id: newcomerID, frame: frame, on: monitor.id)
            pumpOpenReassert(to: CFAbsoluteTimeGetCurrent() + 0.05, pids: [pid], engines: [engine])
        }
        let during = probe.writes(newcomerID)
        check(
            during["position"] == 3 && during["size"] == 3,
            "open glide: the frames the plugin streams for the window reach it (position \(during["position"] ?? 0), size \(during["size"] ?? 0), suppressed \(suppressed))"
        )
        engine.applyFrame(newcomerID, target, on: monitor.id)
        pumpOpenReassert(to: CFAbsoluteTimeGetCurrent() + 0.1, pids: [pid], engines: [engine]) {
            probe.writtenFrame(newcomerID) == target
        }
        check(probe.writtenFrame(newcomerID) == target, "open glide: the landing writes the target")
    }
}

private final class OpenReassertProbe {
    private let lock = NSLock()
    private var frames: [WindowId: Box] = [:]
    private var writeCounts: [WindowId: [String: Int]] = [:]
    private var writeTimes: [WindowId: CFAbsoluteTime] = [:]
    private var probeCounts: [WindowId: Int] = [:]
    private var restored: [WindowId: (after: CFAbsoluteTime, frame: Box)] = [:]
    private var omittedProbes: [WindowId: CFAbsoluteTime] = [:]

    func attach(to engine: Engine) {
        SelfTest.scriptedWriter(of: engine).write = { [self] attribute, record, frame in
            let id = record.windowID
            let kind = attribute == .size ? "size" : "position"
            lock.lock()
            frames[id] = frame
            writeCounts[id, default: [:]][kind, default: 0] += 1
            writeTimes[id] = CFAbsoluteTimeGetCurrent()
            lock.unlock()
            return true
        }
        SelfTest.scriptedWriter(of: engine).frames = { [self] ids in
            lock.lock()
            defer { lock.unlock() }
            let now = CFAbsoluteTimeGetCurrent()
            var result: [WindowId: Box] = [:]
            for id in ids {
                probeCounts[id, default: 0] += 1
                if let omitAt = omittedProbes[id], now >= omitAt {
                    omittedProbes[id] = nil
                    continue
                }
                if let entry = restored[id], now >= entry.after {
                    result[id] = entry.frame
                } else if let frame = frames[id] {
                    result[id] = frame
                }
            }
            return result
        }
    }

    func restore(_ frame: Box, for id: WindowId, at time: CFAbsoluteTime) {
        lock.lock()
        restored[id] = (time, frame)
        lock.unlock()
    }

    func omitNextProbe(_ id: WindowId, after time: CFAbsoluteTime) {
        lock.lock()
        omittedProbes[id] = time
        lock.unlock()
    }

    func hasWritten(_ id: WindowId) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return frames[id] != nil
    }

    func writtenFrame(_ id: WindowId) -> Box? {
        lock.lock()
        defer { lock.unlock() }
        return frames[id]
    }

    func writes(_ id: WindowId) -> [String: Int] {
        lock.lock()
        defer { lock.unlock() }
        return writeCounts[id] ?? [:]
    }

    func probeCount(_ id: WindowId) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return probeCounts[id] ?? 0
    }

    func lastWriteAt(_ id: WindowId) -> CFAbsoluteTime {
        lock.lock()
        defer { lock.unlock() }
        return writeTimes[id] ?? 0
    }
}

private func makeOpenReassertFixture(
    probe: OpenReassertProbe, monitorID: MonitorId, x: Double, pid: pid_t, ids: [WindowId]
) -> Engine {
    var config = Config()
    config.visibleColumns = 2
    config.innerGap = 5
    config.outerGap = 10
    let monitor = SelfTest.isolatedDisplay(monitorID, x: x)
    let engine = SelfTest.isolatedEngine(config: config, monitors: [monitor])
    engine.activeSpaceID = 7
    engine.spaceOfDisplay = [monitor.id: 7]
    engine.stateWriter = StateWriter { _ in true }
    probe.attach(to: engine)
    let policy = LayoutPolicy(visibleColumns: 2)
    let workspace = engine.store.workspaces(for: monitor.id)[0]
    for id in ids {
        let record = SelfTest.isolatedRecord(id, on: monitor, space: 7, pid: pid)
        record.offScreen = false
        engine.catalog.register(record)
        Model.insert(&workspace.state, id, nil, policy: policy)
    }
    engine.focusedWindowID = ids.first
    workspace.state.focused = ids.first
    engine.relayout(monitor: monitor, animated: false)
    return engine
}

private func pumpOpenReassert(
    to deadline: CFAbsoluteTime, pids: [pid_t], engines: [Engine], until predicate: () -> Bool = { false }
) {
    let controllers = engines.map(\.focusController)
    while CFAbsoluteTimeGetCurrent() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        for controller in controllers { controller.hopQueue.sync {} }
        for pid in pids { ApplicationLane.of(pid: pid).sync {} }
        if predicate() { break }
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    for pid in pids { ApplicationLane.of(pid: pid).sync {} }
}

private func openAdoptedWindow(_ engine: Engine, _ id: WindowId, pid: pid_t) {
    let monitor = engine.store.monitors[0]
    let element = AXUIElementCreateApplication(993_001)
    engine.windowCreated(
        id,
        draft: NewWindowDraft(
            windowID: id, pid: pid, element: element, appElement: element,
            ownerName: "open-reassert fixture", title: "adopted", classification: .tiled,
            frame: Box(x: monitor.frame.x + 200, y: 150, width: 400, height: 300)
        )
    )
}

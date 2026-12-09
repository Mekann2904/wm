import ApplicationServices
import Foundation
@testable import WmCore

enum Bench {
    static func run() -> Int32 {
        let samples = 5
        let iterations = 100
        print("bench samples=\(samples) iterations=\(iterations)")
        var errors: Int32 = 0
        errors += measure(label: "idle_small", windows: 5, samples: samples, iterations: iterations, dirty: false)
        errors += measure(label: "idle_full", windows: 30, samples: samples, iterations: iterations, dirty: false)
        errors += measure(label: "dirty_full", windows: 30, samples: samples, iterations: iterations, dirty: true)
        errors += measurePan(label: "pan_flush_full", windows: 30, samples: samples, iterations: iterations, forceLeading: true)
        errors += measurePan(label: "pan_burst_full", windows: 30, samples: samples, iterations: iterations, forceLeading: false)
        print("errors=\(errors)")
        return errors
    }

    final class ScanScript {
        var ids: Set<WindowId> = []
        var updates: [WindowId: Box] = [:]
    }

    static func buildFixture(
        windows: Int, monitors: [MonitorInfo]? = nil, wallpaperCache: WallpaperCache = WallpaperCache()
    ) -> (engine: Engine, script: ScanScript, all: [WindowId], nudge: WindowRecord) {
        buildEngine(windows: windows, monitors: monitors, wallpaperCache: wallpaperCache)
    }

    private static func buildEngine(
        windows: Int, monitors: [MonitorInfo]? = nil, wallpaperCache: WallpaperCache = WallpaperCache()
    ) -> (engine: Engine, script: ScanScript, all: [WindowId], nudge: WindowRecord) {
        let a = monitors?.first ?? MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
                            frame: Box(x: 100_000, y: 0, width: 1000, height: 800))
        let b = monitors.flatMap { $0.count > 1 ? $0[1] : nil } ?? MonitorInfo(id: 902, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800),
                            frame: Box(x: 101_000, y: 0, width: 1000, height: 800))
        let engine = Engine(config: Config(), monitors: [a, b], wallpaperCache: wallpaperCache)
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        // The fixture's pid does not exist: without this the applier would spend
        // ~1 ms per write in bootstrap_look_up2 on the ax lane, and that noise
        // would reach the main thread's timings through the applier's locks.
        engine.applier.onWrite = { _, _, _ in true }

        let tiledA: Int
        let floatingA: Int
        let tiledA2: Int
        let tiledB: Int
        if windows >= 30 {
            (tiledA, floatingA, tiledA2, tiledB) = (12, 4, 6, 8)
        } else {
            (tiledA, floatingA, tiledA2, tiledB) = (3, 0, 1, 1)
        }
        _ = engine.store.ensureWorkspace(id: 2, for: a.id)
        let wsA1 = engine.store.activeWorkspace(for: a.id)!
        let wsA2 = engine.store.workspace(id: 2, for: a.id)!
        let wsB1 = engine.store.activeWorkspace(for: b.id)!

        func record(_ id: WindowId, on monitor: MonitorInfo, space: Int, classification: WindowClass) -> WindowRecord {
            let element = AXUIElementCreateApplication(993_001)
            let frame = Box(x: monitor.frame.x + 20 + Double(id % 4) * 220, y: 60 + Double(id % 3) * 180,
                            width: 200, height: 160)
            let record = WindowRecord(windowID: id, pid: 993_001, element: element, appElement: element,
                                      ownerName: "Bench fixture", title: "", classification: classification,
                                      frame: frame)
            record.spaceID = space
            record.offScreen = true
            engine.catalog.register(record)
            return record
        }

        var next: WindowId = 996_000
        var ids: [WindowId] = []
        func seed(_ count: Int, on monitor: MonitorInfo, space: Int, into columns: inout [[WindowId]], floating: inout [WindowId: Box], classification: WindowClass = .tiled) {
            for _ in 0..<count {
                let rec = record(next, on: monitor, space: space, classification: classification)
                ids.append(rec.windowID)
                if classification == .tiled {
                    if columns.isEmpty || columns[columns.count - 1].count >= 3 { columns.append([]) }
                    columns[columns.count - 1].append(rec.windowID)
                } else {
                    engine.catalog.claimFloating(rec.windowID, owner: "bench")
                    floating[rec.windowID] = rec.frame
                }
                next += 1
            }
        }

        var c1: [[WindowId]] = []
        var f1: [WindowId: Box] = [:]
        seed(tiledA, on: a, space: 7, into: &c1, floating: &f1)
        seed(floatingA, on: a, space: 7, into: &c1, floating: &f1, classification: .floatingTracked)
        wsA1.state.columns = c1
        wsA1.state.focused = c1.first?.first
        wsA1.floating = f1
        var c2: [[WindowId]] = []
        var f2: [WindowId: Box] = [:]
        seed(tiledA2, on: a, space: 7, into: &c2, floating: &f2)
        wsA2.state.columns = c2
        var cb: [[WindowId]] = []
        var fb: [WindowId: Box] = [:]
        seed(tiledB, on: b, space: 8, into: &cb, floating: &fb)
        wsB1.state.columns = cb
        wsB1.state.focused = cb.first?.first
        engine.focusedWindowID = wsA1.state.focused ?? wsB1.state.focused

        let script = ScanScript()
        script.ids = Set(ids)
        engine.catalog.readScan = { known, _ in
            WindowCatalog.Scan(knownAtScanStart: known, seen: script.ids, frameUpdates: script.updates,
                 discovered: [], observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: script.ids)
        }

        let nudge = engine.catalog.records[ids[0]]!
        return (engine, script, ids, nudge)
    }

    private static func measurePan(label: String, windows: Int, samples: Int, iterations: Int, forceLeading: Bool) -> Int32 {
        let (engine, script, _, _) = buildEngine(windows: windows)
        var direction = 1
        var perSample: [Double] = []
        for _ in 0..<20 {
            if forceLeading { engine.work(on: 901).pan.lastFlushAt = 0 }
            engine.pan(monitorID: 901, direction: direction)
            direction = -direction
        }
        if forceLeading { engine.work(on: 901).pan.lastFlushAt = 0 }
        engine.pan(monitorID: 901, direction: -1)
        for _ in 0..<samples {
            let t0 = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<iterations {
                if forceLeading { engine.work(on: 901).pan.lastFlushAt = 0 }
                engine.pan(monitorID: 901, direction: direction)
                direction = -direction
            }
            let t1 = DispatchTime.now().uptimeNanoseconds
            perSample.append(Double(t1 &- t0) / Double(iterations) / 1000.0)
        }
        _ = script
        let sorted = perSample.sorted()
        let median = sorted[sorted.count / 2]
        let range = "\(sorted.first!.formatted(.number.precision(.fractionLength(1))))-\(sorted.last!.formatted(.number.precision(.fractionLength(1))))"
        print("\(label) median_us=\(median.formatted(.number.precision(.fractionLength(1)))) range=\(range) work=\(samples * iterations) events windows=\(windows) errors=0")
        return 0
    }

    private static func measure(label: String, windows: Int, samples: Int, iterations: Int, dirty: Bool) -> Int32 {
        let (engine, script, all, nudge) = buildEngine(windows: windows)
        let baseFrame = nudge.frame
        let publisher = dirty ? engine.store.monitor(with: 901) : nil
        var flip = 1
        for _ in 0..<20 {
            advance(script: script, nudge: nudge, base: baseFrame, flip: &flip)
            engine.fullReconcile()
            if let publisher { engine.relayout(monitor: publisher, animated: false) }
        }
        var landed: [WindowId: Box] = [:]
        for id in all {
            if let frame = engine.lastApplied[id], let record = engine.catalog.records[id] {
                record.frame = frame
                landed[id] = frame
            }
        }
        script.updates = landed
        engine.fullReconcile()
        script.updates = [:]
        var perSample: [Double] = []
        for _ in 0..<samples {
            let t0 = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<iterations {
                advance(script: script, nudge: nudge, base: baseFrame, flip: &flip)
                engine.fullReconcile()
                if let publisher { engine.relayout(monitor: publisher, animated: false) }
            }
            let t1 = DispatchTime.now().uptimeNanoseconds
            perSample.append(Double(t1 &- t0) / Double(iterations) / 1000.0)
        }
        var errors: Int32 = 0
        for id in all where engine.assignment(of: id) == nil { errors += 1 }
        if dirty && engine.lastApplied[nudge.windowID] == nil { errors += 1 }
        let sorted = perSample.sorted()
        let median = sorted[sorted.count / 2]
        let range = "\(sorted.first!.formatted(.number.precision(.fractionLength(1))))-\(sorted.last!.formatted(.number.precision(.fractionLength(1))))"
        print("\(label) median_us=\(median.formatted(.number.precision(.fractionLength(1)))) range=\(range) work=\(samples * iterations) ticks windows=\(windows) errors=\(errors)")
        return errors
    }

    private static func advance(script: ScanScript, nudge: WindowRecord, base: Box, flip: inout Int) {
        flip *= -1
        script.updates = [nudge.windowID: Box(x: base.x + Double(40 * flip), y: base.y,
                                              width: base.width, height: base.height)]
    }}

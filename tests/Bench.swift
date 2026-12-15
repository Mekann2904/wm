import ApplicationServices
import Foundation
import WmCore
import WmKernel
import WmSelfTests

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

    typealias ScanScript = BenchKernel.ScanScript

    static func buildFixture(
        windows: Int, monitors: [MonitorInfo]? = nil
    ) -> (engine: Engine, script: ScanScript, all: [WindowId], nudge: WindowRecord) {
        let kernel = BenchKernel(windows: windows, monitors: monitors)
        return (kernel.engine, kernel.script, kernel.all, kernel.nudge)
    }

    private static func measurePan(label: String, windows: Int, samples: Int, iterations: Int, forceLeading: Bool) -> Int32 {
        let (engine, script, _, _) = buildFixture(windows: windows)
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
        let kernel = BenchKernel(windows: windows)
        let engine = kernel.engine
        let (script, all, nudge) = (kernel.script, kernel.all, kernel.nudge)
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
        let asksBefore = kernel.sessionAsks.count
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
        let asks = Double(kernel.sessionAsks.count - asksBefore) / Double(samples * iterations)
        print("\(label) median_us=\(median.formatted(.number.precision(.fractionLength(1)))) range=\(range) work=\(samples * iterations) ticks windows=\(windows) errors=\(errors) session_asks=\(asks.formatted(.number.precision(.fractionLength(2))))")
        return errors
    }

    private static func advance(script: ScanScript, nudge: WindowRecord, base: Box, flip: inout Int) {
        flip *= -1
        script.updates = [nudge.windowID: Box(x: base.x + Double(40 * flip), y: base.y,
                                              width: base.width, height: base.height)]
    }}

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
    }
}

enum LayoutBench {
    private static func usage() -> rusage_info_v6? {
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        return status == 0 ? info : nil
    }

    private static func overlaps(_ frames: [CGRect]) -> (pairs: Int, maxArea: Double) {
        var pairs = 0
        var maxArea = 0.0
        for (i, frame) in frames.enumerated() {
            for other in frames.prefix(i) {
                let intersection = frame.intersection(other)
                guard !intersection.isEmpty else { continue }
                pairs += 1
                maxArea = max(maxArea, intersection.width * intersection.height)
            }
        }
        return (pairs, maxArea)
    }

    static func run() -> Int32 {
        let tile = CGRect(x: 0, y: 0, width: 10, height: 10)
        guard overlaps([tile, tile.offsetBy(dx: 10, dy: 0)]).pairs == 0,
              overlaps([tile, tile.offsetBy(dx: 9, dy: 0)]).maxArea == 10 else {
            print("overlap detector failed its edge-contact control")
            return 1
        }
        let fixture = BenchKernel(windows: 30)
        let engine = fixture.engine
        guard validate(engine, displays: [901], tiles: 12) else { return 1 }
        for paced in [false, true] {
            if !measure(engine, paced: paced) { return 1 }
        }
        return 0
    }

    static func dual(_ arguments: [String]) -> Int32 {
        var scales = [1, 2, 4, 8]
        var shapes: [BenchKernel.BenchDisplay] = [.qhd, .qhd]
        var rest = Array(arguments.dropFirst())
        while let flag = rest.first {
            rest.removeFirst()
            guard let value = rest.first else { return dualUsage() }
            rest.removeFirst()
            switch flag {
            case "--scale":
                guard let scale = Int(value), (1...32).contains(scale) else { return dualUsage() }
                scales = [scale]
            case "--display":
                let names = value.split(separator: "+").map(String.init)
                guard (1...2).contains(names.count) else { return dualUsage() }
                let parsed = names.compactMap(BenchKernel.BenchDisplay.init(rawValue:))
                guard parsed.count == names.count else { return dualUsage() }
                shapes = parsed.count == 2 ? parsed : [parsed[0], parsed[0]]
            default:
                return dualUsage()
            }
        }
        for scale in scales {
            let fixture = BenchKernel(dualScale: scale, displays: shapes)
            let engine = fixture.engine
            let total = 36 * scale
            print("dual displays=2 points=\(shapes.map(\.label).joined(separator: "+")) hz=60 windows=\(total) active_tiles=\(24 * scale) floats=\(4 * scale) inactive=\(8 * scale)")
            engine.fullReconcile()
            guard fixture.all.count == total, engine.catalog.records.count == total,
                  validate(engine, displays: [901, 902], tiles: 12 * scale),
                  measure(engine, paced: true, dualWindows: total),
                  engine.catalog.records.count == total,
                  validate(engine, displays: [901, 902], tiles: 12 * scale) else {
                print("dual fixture or measurement failed windows=\(total)")
                return 1
            }
        }
        return 0
    }

    private static func dualUsage() -> Int32 {
        print("usage: wm-diagnostics --bench-dual [--scale 1..32] [--display qhd|uhd|uhdHidpi[+qhd|uhd|uhdHidpi]]")
        return 2
    }

    private static let widths = [2, 3, 4]

    private static func validate(_ engine: Engine, displays: [MonitorId], tiles: Int) -> Bool {
        var seen = Set<WindowId>()
        for display in displays {
            guard let workspace = engine.store.activeWorkspace(for: display),
                  let monitor = engine.store.monitor(with: display) else { return false }
            let ids = workspace.state.columns.flatMap { $0 }
            guard ids.count == tiles, ids.allSatisfy({ seen.insert($0).inserted }) else { return false }
            let area = monitor.workArea
            let screen = CGRect(x: area.x, y: area.y, width: area.width, height: area.height)
            for columns in widths {
                guard engine.setColumns(.count(columns), monitorID: display).didApply else { return false }
                var parked = 0
                let frames = ids.compactMap { id -> CGRect? in
                    guard let box = engine.lastLayoutBoxes[id],
                          box.x.isFinite, box.y.isFinite, box.width.isFinite, box.height.isFinite,
                          box.width > 0, box.height > 0 else { return nil }
                    if engine.parker.isParked(box, monitors: engine.store.monitors) {
                        parked += 1
                        return nil
                    }
                    let frame = CGRect(x: box.x, y: box.y, width: box.width, height: box.height)
                    return screen.contains(frame) ? frame : nil
                }
                let overlap = overlaps(frames)
                let invalid = ids.count - frames.count - parked
                print("layout display=\(display) columns=\(columns) visible=\(frames.count) parked=\(parked) invalid=\(invalid) overlap_pairs=\(overlap.pairs) max_overlap_pt2=\(overlap.maxArea)")
                if invalid != 0 || frames.count != columns * 3 || overlap.pairs != 0 { return false }
            }
        }
        return true
    }

    private static func measure(_ engine: Engine, paced: Bool, dualWindows: Int? = nil) -> Bool {
        let iterations = paced ? 120 : 150_000
        let mode = dualWindows != nil ? "dual60" : (paced ? "60hz" : "burst")
        var samples = [UInt64](repeating: 0, count: iterations)
        let writer = dualWindows == nil ? nil : SelfTest.scriptedWriter(of: engine)
        for round in 0...5 {
            let callsBefore = writer?.callTimeoutCount ?? 0
            var errors = 0
            var late = 0
            var overBudget = 0
            let before = usage()
            let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            let start = DispatchTime.now().uptimeNanoseconds
            for i in samples.indices {
                let columns = widths[i % widths.count]
                let t = DispatchTime.now().uptimeNanoseconds
                if dualWindows != nil {
                    autoreleasepool {
                        let other = widths[(i + 1) % widths.count]
                        if !engine.setColumns(.count(columns), monitorID: 901).didApply { errors += 1 }
                        if !engine.setColumns(.count(other), monitorID: 902).didApply { errors += 1 }
                        if i % 6 == 0 { engine.fullReconcile() }
                    }
                } else if !engine.setColumns(.count(columns), monitorID: 901).didApply {
                    errors += 1
                }
                let finish = DispatchTime.now().uptimeNanoseconds
                samples[i] = finish - t
                if paced {
                    let deadline = start + UInt64(i + 1) * 1_000_000_000 / 60
                    if finish > deadline { late += 1 }
                    if samples[i] > 1_000_000_000 / 60 { overBudget += 1 }
                    let now = DispatchTime.now().uptimeNanoseconds
                    if deadline > now {
                        if dualWindows != nil {
                            autoreleasepool {
                                RunLoop.current.run(until: Date(timeIntervalSinceNow: Double(deadline - now) / 1e9))
                            }
                        } else {
                            usleep(useconds_t((deadline - now) / 1000))
                        }
                    }
                }
            }
            let wall = DispatchTime.now().uptimeNanoseconds - start
            let cpuTime = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu
            let after = usage()
            guard errors == 0, wall > 0 else { print("rejected commands=\(errors)"); return false }
            if round == 0 { continue }
            samples.sort()
            func percentile(_ p: Int) -> Double { Double(samples[(iterations * p - 1) / 100]) / 1000 }
            var line = "mode=\(mode) round=\(round) commands=\(iterations * (dualWindows == nil ? 1 : 2)) errors=0"
            if let dualWindows {
                let timeoutCount = (writer?.callTimeoutCount ?? 0) - callsBefore
                guard timeoutCount > 0 else { print("no writer activity"); return false }
                line += " timeout_sets=\(timeoutCount) windows=\(dualWindows) ticks=\(iterations) scans=\(iterations / 6) over_budget=\(overBudget) late=\(late)"
                line += String(format: " max_us=%.2f", percentile(100))
            }
            line += String(format: " wall_ms=%.2f p50_us=%.2f p95_us=%.2f p99_us=%.2f cpu_ms=%.2f cpu_pct=%.2f",
                           Double(wall) / 1e6, percentile(50), percentile(95), percentile(99),
                           Double(cpuTime) / 1e6, 100 * Double(cpuTime) / Double(wall))
            if let before, let after {
                let mib = 1048576.0
                line += String(format: " footprint_mib=%.2f delta_mib=%+.3f",
                               Double(after.ri_phys_footprint) / mib,
                               (Double(after.ri_phys_footprint) - Double(before.ri_phys_footprint)) / mib)
                if after.ri_energy_nj > before.ri_energy_nj {
                    let energy = Double(after.ri_energy_nj - before.ri_energy_nj)
                    line += String(format: " energy_mj=%.3f avg_mw=%.2f", energy / 1e6, energy * 1000 / Double(wall))
                } else {
                    line += " energy_mj=NA avg_mw=NA reason=energy_counter_not_advancing"
                }
            } else {
                line += " footprint_mib=NA energy_mj=NA avg_mw=NA reason=rusage_v6_unavailable"
            }
            print(line)
        }
        return true
    }
}

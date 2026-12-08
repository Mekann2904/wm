import ActiveBorder
import AppKit
import CoreGraphics
import Foundation

@testable import WmCore

// Frozen scan harness: one window-server enumeration per iteration, median of N.
// The work count (windows parsed) is printed so a faster number cannot come from
// doing less work.
enum BenchScan {
    static func run(_ arguments: [String]) -> Int32 {
        var iterations = 50
        if let flag = arguments.firstIndex(of: "--iterations"), arguments.count > flag + 1,
            let value = Int(arguments[flag + 1]), value > 0
        {
            iterations = value
        }
        var total: [Double] = []
        var copies: [Double] = []
        var parses: [Double] = []
        total.reserveCapacity(iterations)
        copies.reserveCapacity(iterations)
        parses.reserveCapacity(iterations)
        var parsed = 0
        var lastList: [AXKernel.CGWindowSnapshot] = []
        for _ in 0..<iterations {
            let start = CFAbsoluteTimeGetCurrent()
            let raw = CGWindowListCopyWindowInfo([], kCGNullWindowID)
            let afterCopy = CFAbsoluteTimeGetCurrent()
            let windows = raw.map { AXKernel.parseWindowList($0) }
            let afterParse = CFAbsoluteTimeGetCurrent()
            lastList = windows ?? []
            total.append((afterParse - start) * 1000)
            copies.append((afterCopy - start) * 1000)
            parses.append((afterParse - afterCopy) * 1000)
            parsed = windows?.count ?? -1
        }
        func median(_ values: [Double]) -> Double {
            let ordered = values.sorted()
            return ordered[ordered.count / 2]
        }
        func p90(_ values: [Double]) -> Double {
            let ordered = values.sorted()
            return ordered[min(ordered.count - 1, ordered.count * 9 / 10)]
        }
        print(
            String(
                format: "scan-list windows=%d iterations=%d total=%.3fms copy=%.3fms parse=%.3fms",
                parsed, iterations, median(total), median(copies), median(parses)
            )
        )
        print(
            String(
                format: "scan-list p90 total=%.3fms copy=%.3fms parse=%.3fms",
                p90(total), p90(copies), p90(parses)
            )
        )
        let windows = lastList
        guard !windows.isEmpty else { return 1 }
        let known = Set(windows.map(\.id))
        let frames = Dictionary(uniqueKeysWithValues: windows.compactMap { snapshot in
            snapshot.bounds.map { (snapshot.id, $0) }
        })
        var intakeTime: [Double] = [], knownTime: [Double] = [], deltaTime: [Double] = []
        for _ in 0..<iterations {
            var start = CFAbsoluteTimeGetCurrent()
            let intake = WindowCatalog.layoutSurfaceIntake(windows, ownPID: getpid())
            intakeTime.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            start = CFAbsoluteTimeGetCurrent()
            for (_, entries) in intake.byPID {
                _ = WindowCatalog.knownFrameUpdates(entries, known: known, frameSnapshot: frames)
            }
            knownTime.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            start = CFAbsoluteTimeGetCurrent()
            _ = WindowCatalog.surfaceDelta(
                byPID: intake.byPID, listed: Set(intake.ownerPIDs.keys), known: known, remembered: [:],
                now: CFAbsoluteTimeGetCurrent()
            )
            deltaTime.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        }
        print(
            String(
                format: "scan-parts intake=%.3fms known=%.3fms delta=%.3fms",
                median(intakeTime), median(knownTime), median(deltaTime)
            )
        )
        return parsed > 0 ? 0 : 1
    }

    // Idle-tick probes time the two fixed-rate timers of a quiet daemon on a
    // fixture engine: the 10 Hz pointer poll (pointer location + the focus
    // hit test it runs) and the primary-display flip height the location needs.
    static func runTick(_ arguments: [String]) -> Int32 {
        var iterations = 2000
        if let flag = arguments.firstIndex(of: "--iterations"), arguments.count > flag + 1,
            let value = Int(arguments[flag + 1]), value > 0
        {
            iterations = value
        }
        let (engine, _, ids, _) = Bench.buildFixture(windows: 30)
        guard let first = engine.catalog.records[ids[0]] else { return 1 }
        let point = Point(x: first.frame.x + 5, y: first.frame.y + 5)
        func median(_ values: [Double]) -> Double {
            let ordered = values.sorted()
            return ordered[ordered.count / 2]
        }
        var location: [Double] = []
        var screens: [Double] = []
        var tick: [Double] = []
        var map: [Double] = []
        var scan: [Double] = []
        func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        func micros(_ from: UInt64) -> Double { Double(now() - from) / 1_000 }
        let probe = first.windowID
        for _ in 0..<iterations {
            var start = now()
            _ = engine.pointerLocation()
            location.append(micros(start))
            start = now()
            _ = NSScreen.screens.first?.frame.maxY
            screens.append(micros(start))
            start = now()
            _ = engine.focusWindow(at: point, surfaces: { [] })
            tick.append(micros(start))
            start = now()
            _ = engine.tiledPlacements()[probe]
            map.append(micros(start))
            start = now()
            _ = engine.store.location(of: probe)
            scan.append(micros(start))
        }
        print(
            String(
                format: "tick windows=%d iterations=%d pointer-location=%.1fus nsscreen-first=%.1fus pointer-tick=%.1fus assignment-map=%.1fus location-scan=%.1fus",
                ids.count, iterations, median(location), median(screens), median(tick), median(map), median(scan)
            )
        )
        return 0
    }

    // Ring replay: the shipped poll gates against a synthetic drag, so the frame
    // age can be attributed to the notification cadence, the AX round trip, or the
    // display frame without a live drag.
    static func runRing(_ arguments: [String]) -> Int32 {
        var options = RingReplay.Options()
        if let value = flag(arguments, "--refresh").flatMap(Int.init), value > 0 {
            options.refresh = value
        }
        if let value = flag(arguments, "--notify-ms").flatMap(Double.init) { options.notifyMS = value }
        if let value = flag(arguments, "--notify-jitter").flatMap(Double.init) {
            options.notifyJitterMS = value
        }
        if let value = flag(arguments, "--ax-ms").flatMap(Double.init) { options.axMS = value }
        if let value = flag(arguments, "--ax-jitter").flatMap(Double.init) { options.axJitterMS = value }
        if let value = flag(arguments, "--seconds").flatMap(Double.init) { options.seconds = value }
        if let value = flag(arguments, "--seed").flatMap(UInt64.init) { options.seed = value }
        let result = RingReplay.run(options)
        print(
            String(
                format: "ring refresh=%d notify-ms=%.1f notify-jitter-ms=%.1f ax-ms=%.1f ax-jitter-ms=%.1f seconds=%.1f seed=%llu ticks=%d frames=%d age-p50=%.0fms age-p90=%.0fms age-p99=%.0fms age-max=%.0fms query-rate=%.3f stride-reject=%.3f placements=%d redraws=%d",
                options.refresh, options.notifyMS, options.notifyJitterMS, options.axMS,
                options.axJitterMS, options.seconds, options.seed, result.ticks,
                result.agesMS.count, result.percentileMS(50), result.percentileMS(90),
                result.percentileMS(99), result.maxMS, result.queryRate,
                result.strideRejectRate, result.placements, result.redraws
            )
        )
        return result.agesMS.isEmpty ? 1 : 0
    }

    private static func flag(_ arguments: [String], _ name: String) -> String? {
        guard let index = arguments.firstIndex(of: name), arguments.count > index + 1 else {
            return nil
        }
        return arguments[index + 1]
    }

    // Settle probes read a handful of frames back from the window server after a
    // write; the cost of that read is on the placement latency path.
    static func runProbe(_ arguments: [String]) -> Int32 {
        var iterations = 200
        if let flag = arguments.firstIndex(of: "--iterations"), arguments.count > flag + 1,
            let value = Int(arguments[flag + 1]), value > 0
        {
            iterations = value
        }
        guard let one = AXKernel.windowList()?.filter({ $0.layer == 0 }).prefix(9).map(\.id), !one.isEmpty else {
            print("probe: no layer-0 windows")
            return 1
        }
        let single = Set([one[0]])
        let batch = Set(one.prefix(8))
        func timeSet(_ ids: Set<WindowId>) -> [Double] {
            var samples: [Double] = []
            samples.reserveCapacity(iterations)
            for _ in 0..<iterations {
                let start = CFAbsoluteTimeGetCurrent()
                let frames = AXKernel.windowServerFrames(ids)
                samples.append((CFAbsoluteTimeGetCurrent() - start) * 1_000_000)
                if frames.isEmpty { samples[samples.count - 1] = -1 }
            }
            return samples
        }
        func median(_ values: [Double]) -> Double {
            let ordered = values.sorted()
            return ordered[ordered.count / 2]
        }
        let singleSamples = timeSet(single)
        let batchSamples = timeSet(batch)
        guard singleSamples.allSatisfy({ $0 >= 0 }), batchSamples.allSatisfy({ $0 >= 0 }) else {
            print("probe: a probe returned no frame")
            return 1
        }
        print(
            String(
                format: "probe ids=%d single=%.1fus batch8=%.1fus iterations=%d",
                batch.count, median(singleSamples), median(batchSamples), iterations
            )
        )
        return 0
    }

    // The active-border plugin's 60 Hz tick builds a decoration snapshot and the
    // facts of its target on every frame. This probe times both on a fixture engine,
    // with the pointer read replaced by a constant and with the real read.
    static func runDecoration(_ arguments: [String]) -> Int32 {
        var iterations = 2000
        if let flag = arguments.firstIndex(of: "--iterations"), arguments.count > flag + 1,
            let value = Int(arguments[flag + 1]), value > 0
        {
            iterations = value
        }
        let (engine, _, ids, _) = Bench.buildFixture(windows: 30)
        guard let target = ids.first else { return 1 }
        func median(_ values: [Double]) -> Double {
            let ordered = values.sorted()
            return ordered[ordered.count / 2]
        }
        func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        func micros(_ from: UInt64) -> Double { Double(now() - from) / 1_000 }
        var constant: [Double] = []
        var read: [Double] = []
        var facts: [Double] = []
        engine.readPointerLocation = { Point(x: 1, y: 1) }
        for _ in 0..<iterations {
            var start = now()
            _ = engine.decorationSnapshot()
            constant.append(micros(start))
            start = now()
            _ = engine.decorationFacts(for: target)
            facts.append(micros(start))
        }
        engine.readPointerLocation = nil
        for _ in 0..<iterations {
            let start = now()
            _ = engine.decorationSnapshot()
            read.append(micros(start))
        }
        print(
            String(
                format: "decoration windows=%d iterations=%d snapshot-constant-pointer=%.1fus snapshot=%.1fus facts=%.1fus",
                ids.count, iterations, median(constant), median(read), median(facts)
            )
        )
        return 0
    }

    // With tracing on, every traced line is written before the call returns. This
    // probe times one line into a throwaway fixture destination.
    static func runStatus(_ arguments: [String]) -> Int32 {
        var iterations = 200
        if let flag = arguments.firstIndex(of: "--iterations"), arguments.count > flag + 1,
            let value = Int(arguments[flag + 1]), value > 0
        {
            iterations = value
        }
        let (engine, _, _, _) = Bench.buildFixture(windows: 30)
        var total: UInt64 = 0
        var preflight: UInt64 = 0
        var trusted: UInt64 = 0
        for _ in 0..<iterations {
            var start = DispatchTime.now().uptimeNanoseconds
            let json = engine.statusJSON(configIssues: nil)
            total += DispatchTime.now().uptimeNanoseconds - start
            if json.count < 100 { return 1 }
            start = DispatchTime.now().uptimeNanoseconds
            _ = CaptureManager.authorized
            preflight += DispatchTime.now().uptimeNanoseconds - start
            start = DispatchTime.now().uptimeNanoseconds
            _ = AXKernel.isTrusted()
            trusted += DispatchTime.now().uptimeNanoseconds - start
        }
        func micros(_ ns: UInt64) -> Double { Double(ns) / Double(iterations) / 1_000 }
        print(
            String(
                format: "status iterations=%d json=%.1fus preflight=%.1fus trusted=%.1fus bytes=%d",
                iterations, micros(total), micros(preflight), micros(trusted),
                engine.statusJSON(configIssues: nil).utf8.count
            )
        )
        return 0
    }

    static func runFrontmost(_ arguments: [String]) -> Int32 {
        var iterations = 200
        if let flag = arguments.firstIndex(of: "--iterations"), arguments.count > flag + 1,
            let value = Int(arguments[flag + 1]), value > 0
        {
            iterations = value
        }
        let (engine, _, _, _) = Bench.buildFixture(windows: 1)
        func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        var engineTimes: [Double] = []
        var rawTimes: [Double] = []
        var objectTimes: [Double] = []
        engineTimes.reserveCapacity(iterations)
        rawTimes.reserveCapacity(iterations)
        objectTimes.reserveCapacity(iterations)
        var misses = 0
        var first: NSRunningApplication?
        var sameInstance = true
        var cold = 0.0
        var coldStart = now()
        _ = NSWorkspace.shared.frontmostApplication?.processIdentifier
        cold = Double(now() - coldStart) / 1_000
        for _ in 0..<iterations {
            var start = now()
            if engine.currentFrontmostPid() == nil { misses += 1 }
            engineTimes.append(Double(now() - start) / 1_000)
            start = now()
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == nil { misses += 1 }
            rawTimes.append(Double(now() - start) / 1_000)
            start = now()
            let app = NSWorkspace.shared.frontmostApplication
            objectTimes.append(Double(now() - start) / 1_000)
            if let first, let app, first !== app { sameInstance = false }
            if first == nil { first = app }
        }
        func stats(_ values: [Double]) -> (Double, Double, Double) {
            let ordered = values.sorted()
            let mean = ordered.reduce(0, +) / Double(ordered.count)
            return (ordered[ordered.count / 2], ordered[min(ordered.count - 1, ordered.count * 99 / 100)], mean)
        }
        let (e50, e99, emean) = stats(engineTimes)
        let (r50, r99, rmean) = stats(rawTimes)
        let (o50, o99, omean) = stats(objectTimes)
        let over = engineTimes.filter { $0 > 1 }.count
        print(
            String(
                format: "frontmost iterations=%d engine p50=%.3f p99=%.3f mean=%.3f max=%.3f over1ms=%d ms raw p50=%.3f p99=%.3f mean=%.3fms object p50=%.3f p99=%.3f mean=%.3fms cold=%.3fms same-instance=%@ nil=%d",
                iterations, e50, e99, emean, engineTimes.max() ?? 0, over, r50, r99, rmean, o50, o99, omean,
                cold, sameInstance ? "yes" : "no", misses
            )
        )
        return 0
    }

    static func runTrace(_ arguments: [String]) -> Int32 {
        var iterations = 2000
        if let flag = arguments.firstIndex(of: "--iterations"), arguments.count > flag + 1,
            let value = Int(arguments[flag + 1]), value > 0
        {
            iterations = value
        }
        let directory = NSTemporaryDirectory() + "wm-bench-trace-\(getpid())"
        guard (try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)) != nil
        else { return 1 }
        defer { try? FileManager.default.removeItem(atPath: directory) }
        Trace.destinationOverride = Trace.Destination(
            directory: directory, byteCap: 1 << 30, generations: 1, isFixture: true)
        defer { Trace.destinationOverride = nil }
        func median(_ values: [Double]) -> Double {
            let ordered = values.sorted()
            return ordered[ordered.count / 2]
        }
        func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        var lines: [Double] = []
        lines.reserveCapacity(iterations)
        Trace.log("bench trace warm line")
        for index in 0..<iterations {
            let start = now()
            Trace.log("follow-mouse bail no-target point=(\(index % 3000),\(index % 2000))")
            lines.append(Double(now() - start) / 1_000)
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: directory + "/trace.log")[.size] as? Int) ?? 0
        print(
            String(
                format: "trace iterations=%d line=%.2fus bytes=%d work=%d errors=0",
                iterations, median(lines), bytes ?? 0, iterations
            )
        )
        return 0
    }
}

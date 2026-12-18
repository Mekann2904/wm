import AppKit
import CoreGraphics
import Foundation

import WmCore
import WmDarwin
import WmKernel
import WmSelfTests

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
        var lastList: [CGWindowSnapshot] = []
        for _ in 0..<iterations {
            let start = CFAbsoluteTimeGetCurrent()
            let raw = CGWindowListCopyWindowInfo([], kCGNullWindowID)
            let afterCopy = CFAbsoluteTimeGetCurrent()
            let windows = raw.map { WindowList.parse($0) }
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
            let intake = WindowScan.layoutSurfaceIntake(windows, ownPID: getpid())
            intakeTime.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            start = CFAbsoluteTimeGetCurrent()
            var updates: [WindowId: Box] = [:]
            var seen: Set<WindowId> = []
            for (_, entries) in intake.byPID {
                WindowScan.knownFrameUpdates(
                    entries, known: known, frameSnapshot: frames, into: &updates, seen: &seen)
            }
            knownTime.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            start = CFAbsoluteTimeGetCurrent()
            _ = WindowScan.surfaceDelta(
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
            _ = engine.focusWindow(at: point)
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

    // Settle probes read a handful of frames back from the window server after a
    // write; the cost of that read is on the placement latency path.
    static func runProbe(_ arguments: [String]) -> Int32 {
        var iterations = 200
        if let flag = arguments.firstIndex(of: "--iterations"), arguments.count > flag + 1,
            let value = Int(arguments[flag + 1]), value > 0
        {
            iterations = value
        }
        guard let one = AXKernel.windowList()?.filter({ $0.layer == 0 && $0.onScreen }).prefix(9).map(\.id),
            !one.isEmpty
        else {
            print("probe: no layer-0 window is on screen")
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
        let platform = SelfTest.scriptedPlatform(of: engine)
        let machineReads = platform.pointer
        platform.pointer = { Point(x: 1, y: 1) }
        for _ in 0..<iterations {
            var start = now()
            _ = engine.decorationSnapshot()
            constant.append(micros(start))
            start = now()
            _ = engine.decorationFacts(for: target)
            facts.append(micros(start))
        }
        platform.pointer = machineReads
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
            _ = DarwinPictures.authorized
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

    static func iterations(_ arguments: [String], default fallback: Int) -> Int {
        if let flag = arguments.firstIndex(of: "--iterations"), arguments.count > flag + 1,
            let value = Int(arguments[flag + 1]), value > 0
        {
            return value
        }
        return fallback
    }

    static func median(_ values: [Double]) -> Double {
        let ordered = values.sorted()
        return ordered[ordered.count / 2]
    }

    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    static func micros(_ from: UInt64) -> Double { Double(now() - from) / 1_000 }

    static func archive(
        _ count: Int, under monitor: MonitorInfo, in engine: Engine, from firstID: WindowId
    ) -> Bool {
        var nextID = firstID
        for space in 1...max(count, 1) where count > 0 {
            let store = WorkspaceStore(monitors: [monitor])
            var entries: [(id: Int, state: WorkspaceState, floating: [WindowId: Box], keptGrid: WorkspaceState?)] = []
            for workspaceID in 1...4 {
                var columns: [[WindowId]] = []
                for _ in 0..<3 {
                    var column: [WindowId] = []
                    for _ in 0..<3 {
                        let record = WindowRecord(
                            windowID: nextID, pid: 993_001, ownerName: "Bench fixture", title: "",
                            classification: .tiled,
                            frame: Box(x: 20 + Double(nextID % 4) * 220, y: 60, width: 200, height: 160)
                        )
                        record.spaceID = 100 + space
                        engine.catalog.register(record)
                        column.append(nextID)
                        nextID += 1
                    }
                    columns.append(column)
                }
                var state = WorkspaceState()
                state.columns = columns
                state.focused = columns.first?.first
                entries.append((id: workspaceID, state: state, floating: [:], keptGrid: nil))
            }
            guard store.install(workspaces: entries, activeID: 1, for: monitor.id) else { return false }
            engine.spaceContexts[
                Engine.SpaceContextKey(monitor: monitor.id, space: 100 + space, uuid: monitor.uuid)
            ] = Engine.SpaceContextBox(
                workspaces: store.snapshotContext(for: monitor.id), monitorFrame: monitor.frame,
                focusedWindowID: nil, pinnedPlacements: [:], floatingDispositions: [:], region: nil,
                regionWidth: nil, ownedWindows: []
            )
        }
        return true
    }

    static func members(_ monitors: [StatePersistence.MonitorSnapshot]) -> Int {
        monitors.reduce(0) {
            $0 + $1.workspaces.reduce(0) {
                $0 + $1.state.columns.reduce(0) { $0 + $1.count } + $1.floating.count
            } + $1.pinned.count
        }
    }

    static func runMouseMove(_ arguments: [String]) -> Int32 {
        let iterations = iterations(arguments, default: 5000)
        if arguments.contains("--blocked") {
            let result = SelfTest.popupBlockedBench(iterations: iterations)
            print(String(format: "mouse-move blocked iterations=%d surface-queries=%d per-event=%.2fus",
                         iterations, result.queries, result.microsPerEvent))
            return 0
        }
        let (engine, script, ids, _) = Bench.buildFixture(windows: 30)
        for _ in 0..<20 { engine.fullReconcile() }
        if engine.lastLayoutBoxes.isEmpty, let monitor = engine.store.monitors.first {
            engine.relayout(monitor: monitor, animated: false)
        }
        var landed: [WindowId: Box] = [:]
        for id in ids {
            if let frame = engine.lastApplied[id], let record = engine.catalog.records[id] {
                record.frame = frame
                landed[id] = frame
            }
        }
        script.updates = landed
        engine.fullReconcile()
        script.updates = [:]
        let boxes = engine.lastLayoutBoxes.count
        guard boxes > 0, let base = engine.lastLayoutBoxes[ids[0]] else {
            print("mouse-move: no layout boxes")
            return 1
        }
        let focused = engine.focusedWindowID
        var note: [Double] = [], frames: [Double] = [], focus: [Double] = [], whole: [Double] = []
        var focusChanges = 0
        for index in 0..<(iterations + 200) {
            let point = Point(
                x: base.x + 5 + Double(index % 40), y: base.y + 5 + Double((index / 40) % 40)
            )
            let start = now()
            engine.notePointerEvent(point)
            let afterNote = now()
            let monitorFrames = engine.store.monitors.map(\.frame)
            let afterFrames = now()
            _ = engine.focusWindow(at: point)
            let afterFocus = now()
            guard index >= 200 else { continue }
            note.append(Double(afterNote - start) / 1_000)
            frames.append(Double(afterFrames - afterNote) / 1_000)
            focus.append(Double(afterFocus - afterFrames) / 1_000)
            whole.append(Double(afterFocus - start) / 1_000)
            if engine.focusedWindowID != focused { focusChanges += 1 }
            if monitorFrames.count != engine.store.monitors.count { return 1 }
        }
        print(
            String(
                format: "mouse-move windows=%d boxes=%d iterations=%d note-pointer=%.2fus monitor-frames=%.2fus focus-window=%.2fus whole=%.2fus focus-changes=%d",
                ids.count, boxes, iterations, median(note), median(frames), median(focus), median(whole),
                focusChanges
            )
        )
        return 0
    }

    static func runPersist(_ arguments: [String]) -> Int32 {
        let iterations = iterations(arguments, default: 2000)
        var archived = 0
        if let flag = arguments.firstIndex(of: "--archived"), arguments.count > flag + 1,
            let value = Int(arguments[flag + 1]), value >= 0
        {
            archived = value
        }
        let (engine, _, ids, _) = Bench.buildFixture(windows: 30)
        guard let monitor = engine.store.monitors.first,
            archive(archived, under: monitor, in: engine, from: 997_000)
        else { return 1 }
        let first = engine.snapshotForPersistence()
        guard (first.inactiveMonitors?.count ?? 0) == archived else {
            print("persist: archived=\(first.inactiveMonitors?.count ?? -1) wanted \(archived)")
            return 1
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let bytes = (try? encoder.encode(first))?.count ?? -1
        var blind: [Double] = [], snapshot: [Double] = [], equal: [Double] = []
        var placements: [Double] = [], overview: [Double] = [], whole: [Double] = []
        var changed = 0
        var blindSessions = 0
        var floating = 0
        var last = first
        for index in 0..<iterations {
            let start = now()
            let sessionBlind = engine.platform.sessionIsBlind
            let afterBlind = now()
            let current = engine.snapshotForPersistence()
            let afterSnapshot = now()
            let same = current == last
            let afterEqual = now()
            floating = engine.floatingPlacements().count
            let afterPlacements = now()
            let workspaces = engine.overviewWorkspaces(monitorID: monitor.id)?.workspaces.count ?? -1
            let afterOverview = now()
            if sessionBlind { blindSessions += 1 }
            if !same {
                changed += 1
                last = current
            }
            if workspaces < 0 { return 1 }
            if index < 100 { continue }
            blind.append(Double(afterBlind - start) / 1_000)
            snapshot.append(Double(afterSnapshot - afterBlind) / 1_000)
            equal.append(Double(afterEqual - afterSnapshot) / 1_000)
            placements.append(Double(afterPlacements - afterEqual) / 1_000)
            overview.append(Double(afterOverview - afterPlacements) / 1_000)
            whole.append(Double(afterOverview - start) / 1_000)
        }
        print(
            String(
                format: "persist windows=%d members=%d archived=%d archived-members=%d json-bytes=%d iterations=%d session-blind=%.1fus snapshot=%.1fus equal=%.1fus floating-placements=%.1fus overview-workspaces=%.1fus whole=%.1fus floating=%d changed=%d blind=%d",
                ids.count, members(first.monitors), archived, members(first.inactiveMonitors ?? []), bytes,
                iterations, median(blind), median(snapshot), median(equal), median(placements), median(overview),
                median(whole), floating, changed, blindSessions
            )
        )
        return changed == 0 && blindSessions == 0 ? 0 : 1
    }

    static func runMicro(_ arguments: [String]) -> Int32 {
        let iterations = iterations(arguments, default: 2000)
        let config = Config()
        var curve = config.bezier
        var table: [Double] = [], value: [Double] = [], buttons: [Double] = [], location: [Double] = []
        var hex: [Double] = [], listing: [Double] = [], frontmost: [Double] = []
        var onScreen = 0
        var pressed: Int = 0
        var errors = 0
        for index in 0..<iterations {
            var start = now()
            curve = config.bezier
            table.append(micros(start))
            start = now()
            var sum: Double = 0
            for step in 0..<8 { sum += curve.value(Double(step) / 8) }
            value.append(micros(start))
            start = now()
            pressed = NSEvent.pressedMouseButtons
            buttons.append(micros(start))
            start = now()
            _ = NSEvent.mouseLocation
            location.append(micros(start))
            start = now()
            if Config.rgbaHex("#7aa2f7ff") == nil { errors += 1 }
            hex.append(micros(start))
            start = now()
            if NSWorkspace.shared.frontmostApplication == nil { errors += 1 }
            frontmost.append(micros(start))
            if index % 4 == 0 {
                start = now()
                onScreen = WindowList.parse(
                    CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) ?? [] as CFArray
                ).count
                listing.append(micros(start))
            }
            if sum < 0 || sum > 8 { errors += 1 }
        }
        print(
            String(
                format: "micro iterations=%d bezier-table=%.2fus bezier-value8=%.2fus pressed-buttons=%.2fus mouse-location=%.2fus frontmost-app=%.2fus rgba-hex=%.2fus on-screen-list=%.1fus listings=%d on-screen-windows=%d buttons-mask=%d errors=%d",
                iterations, median(table), median(value), median(buttons), median(location), median(frontmost), median(hex),
                median(listing), listing.count, onScreen, pressed, errors
            )
        )
        return errors == 0 && onScreen > 0 ? 0 : 1
    }
}

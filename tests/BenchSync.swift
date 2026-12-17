import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

import WmCore
import WmDarwin
import WmKernel

/// The synchronous window-server reads and the small scans the second list named, each timed
/// alone on the main thread of the bench process.
enum BenchSync {
    static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        let ordered = values.sorted()
        return ordered[min(ordered.count - 1, Int(Double(ordered.count) * fraction))]
    }

    static func count(_ arguments: [String], _ flag: String, _ fallback: Int) -> Int? {
        guard let index = arguments.firstIndex(of: flag) else { return fallback }
        guard arguments.count > index + 1, let value = Int(arguments[index + 1]), value > 0 else { return nil }
        return value
    }

    /// The window server's per-window frame read, which the engine makes on its main thread
    /// (`windowServerInfo`) for a window that exists and for one that is gone, and the on-screen
    /// listing the raises make. The percentiles stand beside the median because the tail is what
    /// a synchronous read costs a busy main thread.
    static func runWindowQuery(_ arguments: [String]) -> Int32 {
        let iterations = BenchScan.iterations(arguments, default: 1000)
        let platform = DarwinPlatform()
        guard let everything = AXKernel.windowList(), !everything.isEmpty,
            let onScreen = platform.onScreenWindowList()
        else {
            print("window-query: the window server listed nothing")
            return 1
        }
        var owners = Set<pid_t>()
        let ids = onScreen.filter { snapshot in
            snapshot.layer == 0 && snapshot.pid > 0 && snapshot.pid != getpid()
                && owners.insert(snapshot.pid).inserted
        }.prefix(8).map(\.id)
        guard !ids.isEmpty else {
            print("window-query: no window of another application is on screen")
            return 1
        }
        let listed = Set(everything.map(\.id))
        var gone = WindowId(4_000_000_000)
        while listed.contains(gone) { gone += 1 }
        var present: [Double] = [], absent: [Double] = [], screen: [Double] = []
        var found = 0, nils = 0, lastCount = 0
        for _ in 0..<iterations {
            for id in ids {
                let start = BenchScan.now()
                let info = platform.windowServerInfo(id)
                present.append(BenchScan.micros(start))
                if info?.bounds != nil { found += 1 }
            }
            var start = BenchScan.now()
            if platform.windowServerInfo(gone) == nil { nils += 1 }
            absent.append(BenchScan.micros(start))
            start = BenchScan.now()
            let count = platform.onScreenWindowList()?.count ?? 0
            screen.append(BenchScan.micros(start))
            lastCount = count
        }
        print(
            String(
                format: "window-query ids=%d iterations=%d window-info p50=%.1fus p90=%.1fus p99=%.1fus max=%.1fus missing-window p50=%.1fus p99=%.1fus max=%.1fus on-screen-list windows=%d p50=%.1fus p90=%.1fus p99=%.1fus max=%.1fus found=%d nil=%d listings=%d",
                ids.count, iterations, BenchScan.median(present), percentile(present, 0.9), percentile(present, 0.99),
                present.max() ?? 0, BenchScan.median(absent), percentile(absent, 0.99), absent.max() ?? 0, lastCount,
                BenchScan.median(screen), percentile(screen, 0.9), percentile(screen, 0.99), screen.max() ?? 0,
                found, nils, screen.count
            )
        )
        return found == present.count && nils == absent.count && lastCount > 0 ? 0 : 1
    }

    /// The store's three location scans over the windows and workspaces given: the one that
    /// returns at its first match (`location`) and the two that keep the last match
    /// (`tiledLocation`, `floatingLocation`), each for a window of the first workspace, one of
    /// the last and one that is in none. Every workspace ends with one floating window. Each
    /// sample times a batch of calls and prints the share of one, because the clock it reads
    /// moves in steps of 41.7 ns.
    static func runLocation(_ arguments: [String]) -> Int32 {
        let iterations = BenchScan.iterations(arguments, default: 20000)
        guard let windows = count(arguments, "--windows", 30),
            let spaces = count(arguments, "--workspaces", 4), windows >= spaces
        else {
            print("location: --windows must be at least --workspaces, both above zero")
            return 1
        }
        let monitor = MonitorInfo(
            id: 1, workArea: Box(x: 0, y: 30, width: 1920, height: 1050),
            frame: Box(x: 0, y: 0, width: 1920, height: 1080))
        let store = WorkspaceStore(monitors: [monitor])
        var entries: [(id: Int, state: WorkspaceState, floating: [WindowId: Box], keptGrid: WorkspaceState?)] = []
        var next: WindowId = 1
        var first: WindowId?, lastTiled: WindowId?, lastFloating: WindowId?
        let perSpace = windows / spaces
        let remainder = windows % spaces
        for space in 1...spaces {
            var columns: [[WindowId]] = []
            for index in 0..<(perSpace + (space <= remainder ? 1 : 0)) {
                if index % 3 == 0 { columns.append([]) }
                columns[columns.count - 1].append(next)
                if first == nil { first = next }
                lastTiled = next
                next += 1
            }
            var state = WorkspaceState()
            state.columns = columns
            state.focused = columns.first?.first
            lastFloating = next
            entries.append(
                (
                    id: space, state: state,
                    floating: [next: Box(x: 100, y: 100, width: 400, height: 300)], keptGrid: nil
                ))
            next += 1
        }
        guard store.install(workspaces: entries, activeID: 1, for: monitor.id), let first, let lastTiled,
            let lastFloating
        else { return 1 }
        var firstTimes: [Double] = [], lastTimes: [Double] = [], floatingTimes: [Double] = []
        var absentTimes: [Double] = []
        let batch = 24
        var found = 0, stray = 0
        for _ in 0..<iterations {
            var start = BenchScan.now()
            for _ in 0..<batch where store.location(of: first) != nil { found += 1 }
            firstTimes.append(BenchScan.micros(start) / Double(batch))
            start = BenchScan.now()
            for _ in 0..<batch where store.tiledLocation(of: lastTiled)?.index == spaces - 1 { found += 1 }
            lastTimes.append(BenchScan.micros(start) / Double(batch))
            start = BenchScan.now()
            for _ in 0..<batch where store.floatingLocation(of: lastFloating)?.index == spaces - 1 { found += 1 }
            floatingTimes.append(BenchScan.micros(start) / Double(batch))
            start = BenchScan.now()
            for _ in 0..<batch where store.tiledLocation(of: 0) != nil { stray += 1 }
            absentTimes.append(BenchScan.micros(start) / Double(batch))
        }
        print(
            String(
                format: "location windows=%d floating=%d workspaces=%d iterations=%d batch=%d location-first=%.3fus tiled-last=%.3fus floating-last=%.3fus tiled-absent=%.3fus found=%d stray=%d",
                windows, spaces, spaces, iterations, batch, BenchScan.median(firstTimes),
                BenchScan.median(lastTimes), BenchScan.median(floatingTimes), BenchScan.median(absentTimes),
                found, stray
            )
        )
        return found == 3 * iterations * batch && stray == 0 ? 0 : 1
    }

    /// Forgetting one window: the element table is filtered whole and every application's set
    /// is asked, once per window the engine forgets. The elements are held before the observer
    /// is asked for them, so no lane walks an application that does not exist, and every lane is
    /// waited for before the timed loop starts, so none holds the table's lock inside it.
    static func runForget(_ arguments: [String]) -> Int32 {
        let iterations = BenchScan.iterations(arguments, default: 2000)
        guard let elements = count(arguments, "--elements", 300),
            let applications = count(arguments, "--applications", 40), elements >= applications
        else {
            print("forget: --elements must be at least --applications, both above zero")
            return 1
        }
        let observer = WindowObserver()
        let perApplication = elements / applications
        let remainder = elements % applications
        var held: [(id: WindowId, pid: pid_t)] = []
        var idsByApplication: [pid_t: [WindowId]] = [:]
        for application in 0..<applications {
            let pid = pid_t(900_000 + application)
            let size = perApplication + (application < remainder ? 1 : 0)
            let ids = (0..<size).map { WindowId(held.count + $0 + 1) }
            held += ids.map { ($0, pid) }
            idsByApplication[pid] = ids
        }
        func hold(_ id: WindowId, _ pid: pid_t) {
            WindowElements.shared.remember(AXUIElementCreateApplication(pid), windowID: id, pid: pid)
        }
        for (id, pid) in held { hold(id, pid) }
        for (pid, ids) in idsByApplication.sorted(by: { $0.key < $1.key }) {
            observer.observeApplication(pid, windowIDs: ids)
        }
        let settled = DispatchGroup()
        for pid in idsByApplication.keys.sorted() {
            settled.enter()
            ApplicationLane.of(pid: pid).async { settled.leave() }
        }
        settled.wait()
        var times: [Double] = []
        var forgotten = 0, stillHeld = 0
        for index in 0..<iterations {
            let window = held[index % held.count]
            let start = BenchScan.now()
            observer.forget(window: window.id)
            times.append(BenchScan.micros(start))
            if WindowElements.shared.cached(windowID: window.id, pid: window.pid) == nil { forgotten += 1 }
            hold(window.id, window.pid)
        }
        for window in held where WindowElements.shared.cached(windowID: window.id, pid: window.pid) != nil {
            stillHeld += 1
        }
        observer.stop()
        print(
            String(
                format: "forget elements=%d applications=%d iterations=%d forget-window p50=%.2fus p99=%.2fus max=%.2fus forgotten=%d held=%d",
                elements, applications, iterations, BenchScan.median(times), percentile(times, 0.99),
                times.max() ?? 0, forgotten, stillHeld
            )
        )
        return forgotten == iterations && stillHeld == elements ? 0 : 1
    }

    /// The messaging timeout a drain sets on a window's element before its frame write and
    /// gives back after: the set alone on the held element of a window of another application,
    /// and the writer's set and restore, which look the element up first. Each sample times a
    /// batch of calls and prints the share of one, beside the share of an empty batch, because
    /// the clock it reads moves in steps of 41.7 ns and the calls are close to one step.
    static func runTimeout(_ arguments: [String]) -> Int32 {
        let iterations = BenchScan.iterations(arguments, default: 20000)
        guard let listing = AXKernel.windowList() else {
            print("timeout: the window server listed nothing")
            return 1
        }
        func resolve(_ snapshot: CGWindowSnapshot) -> (record: WindowRecord, element: AXUIElement)? {
            guard snapshot.layer == 0, snapshot.pid > 0, snapshot.pid != getpid(), let bounds = snapshot.bounds,
                let element = WindowElements.shared.element(windowID: snapshot.id, pid: snapshot.pid)
            else { return nil }
            return (
                WindowRecord(
                    windowID: snapshot.id, pid: snapshot.pid, ownerName: snapshot.ownerName ?? "", title: "",
                    classification: .tiled, frame: bounds),
                element
            )
        }
        guard let (record, element) = listing.lazy.compactMap(resolve).first else {
            print("timeout: no window of another application gave an element")
            return 1
        }
        let writer = DarwinWindowWriter()
        let written = Double(InteractionLatencyPolicy.frameCallTimeout(callCount: 1))
        let restored = Double(InteractionLatencyPolicy.axMessagingTimeoutSeconds)
        let batch = 24
        var floors: [Double] = [], raw: [Double] = [], set: [Double] = [], back: [Double] = []
        for _ in 0..<iterations {
            var start = BenchScan.now()
            for _ in 0..<batch { _ = BenchScan.now() }
            floors.append(BenchScan.micros(start) / Double(batch))
            start = BenchScan.now()
            for _ in 0..<batch { _ = AXUIElementSetMessagingTimeout(element, Float(written)) }
            raw.append(BenchScan.micros(start) / Double(batch))
            start = BenchScan.now()
            for _ in 0..<batch { writer.setCallTimeout(record, seconds: written) }
            set.append(BenchScan.micros(start) / Double(batch))
            start = BenchScan.now()
            for _ in 0..<batch { writer.setCallTimeout(record, seconds: restored) }
            back.append(BenchScan.micros(start) / Double(batch))
        }
        let held = WindowElements.shared.cached(windowID: record.windowID, pid: record.pid) === element
        print(
            String(
                format: "timeout iterations=%d batch=%d timer-floor p50=%.4fus set-alone p50=%.4fus set-through-writer p50=%.4fus restore-through-writer p50=%.4fus sets=%d held=%d",
                iterations, batch, BenchScan.median(floors), BenchScan.median(raw), BenchScan.median(set),
                BenchScan.median(back), (raw.count + set.count + back.count) * batch, held ? 1 : 0
            )
        )
        return held ? 0 : 1
    }
}

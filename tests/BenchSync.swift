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
}

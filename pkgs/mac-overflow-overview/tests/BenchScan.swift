import CoreGraphics
import Foundation

@testable import OverflowKit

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
        for _ in 0..<iterations {
            let start = CFAbsoluteTimeGetCurrent()
            let raw = CGWindowListCopyWindowInfo([], kCGNullWindowID)
            let afterCopy = CFAbsoluteTimeGetCurrent()
            let windows = raw.map { AXKernel.parseWindowList($0) }
            let afterParse = CFAbsoluteTimeGetCurrent()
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
        return parsed > 0 ? 0 : 1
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
}

@testable import OverflowKit
import Foundation

extension SelfTest {
    mutating func selfTestTraceIsolationContract() {
        let token = "self-test-trace-\(UUID().uuidString)"
        let seam = Trace.destinationOverride
        check(seam != nil, "the self-test runner installs the trace seam")
        if seam != nil {
            Trace.log("\(token)")
        }
        let landed = seam.map {
            (try? String(contentsOfFile: $0.logPath, encoding: .utf8))?.contains(token) == true
        } ?? false
        check(landed, "a line logged by the suite lands in the seam's file")
    }

    mutating func traceRotationContracts() {
        let manager = FileManager.default
        let runner = Trace.destinationOverride
        defer { Trace.destinationOverride = runner }
        let liveDirectory =
            NSTemporaryDirectory() + "mac-overflow-trace-rotation-\(UUID().uuidString)"
        let restartDirectory =
            NSTemporaryDirectory() + "mac-overflow-trace-restart-\(UUID().uuidString)"
        defer {
            try? manager.removeItem(atPath: liveDirectory)
            try? manager.removeItem(atPath: restartDirectory)
        }
        let rotation = Trace.Destination(
            directory: liveDirectory, byteCap: 9600, generations: 3, isFixture: true
        )
        Trace.destinationOverride = rotation
        let padding = String(repeating: "x", count: 1024)
        for index in 0..<60 {
            Trace.log("trace rotation line \(index) \(padding)")
        }
        check(
            manager.fileExists(atPath: rotation.generationPath(1)),
            "a full trace.log rotates into trace.log.1"
        )
        let generations = (0..<rotation.generations).map {
            (try? String(contentsOfFile: rotation.generationPath($0), encoding: .utf8)) ?? ""
        }
        let attributes = try? manager.attributesOfItem(atPath: rotation.logPath)
        let size = (attributes?[.size] as? Int) ?? 0
        check(
            size <= rotation.byteCap + 1200,
            "a rotated trace.log stays within the cap plus one line and its rotation note"
        )
        check(
            generations[0].contains("trace rotation line 59 "),
            "the newest line lands in trace.log"
        )
        check(
            generations.allSatisfy { !$0.contains("trace rotation line 0 ") },
            "dropping the oldest generation drops its oldest lines"
        )
        Trace.log("trace rotation line 60 \(padding)")
        check(
            (try? String(contentsOfFile: rotation.logPath, encoding: .utf8))?
                .contains("trace rotation line 60 ") == true,
            "a rotated trace records the line after the rotation"
        )

        let restart = Trace.Destination(
            directory: restartDirectory, byteCap: 9600, generations: 3, isFixture: true
        )
        Trace.destinationOverride = restart
        try? manager.createDirectory(atPath: restartDirectory, withIntermediateDirectories: true)
        let full = String(repeating: "s", count: 9600)
        try? full.write(toFile: restart.logPath, atomically: false, encoding: .utf8)
        Trace.log("trace restart line")
        check(
            manager.fileExists(atPath: restart.generationPath(1)),
            "a full trace.log rotates on the first line after a restart"
        )
        check(
            (try? String(contentsOfFile: restart.generationPath(1), encoding: .utf8)) == full,
            "trace.log.1 holds the file the restart seeded from"
        )
        let restartLines = ((try? String(contentsOfFile: restart.logPath, encoding: .utf8)) ?? "")
            .split(separator: "\n")
        check(
            restartLines.count == 2
                && restartLines.contains { $0.contains("trace rotated") }
                && restartLines.contains { $0.contains("trace restart line") },
            "the fresh trace.log holds the new line and the rotation note"
        )
    }
}

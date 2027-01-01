import Foundation
import WmCore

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
        Trace.log("first\nsecond\rthird")
        let multiline = (try? String(contentsOfFile: rotation.logPath, encoding: .utf8)) ?? ""
        check(multiline.split(whereSeparator: \.isNewline).count == 1 && multiline.contains("third"),
              "one trace message cannot add unprefixed log lines")
        try? manager.removeItem(atPath: liveDirectory)
        Trace.destinationOverride = Trace.Destination(directory: liveDirectory)
        Trace.log("refresh the deleted path")
        Trace.destinationOverride = rotation
        Trace.log("after deletion")
        check((try? String(contentsOfFile: rotation.logPath, encoding: .utf8))?.contains("after deletion") == true,
              "trace recovers its deleted destination directory on reopen")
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

        func descriptors(on path: String) -> [Int32] {
            var target = stat()
            guard stat(path, &target) == 0 else { return [] }
            return (0..<1024).compactMap { descriptor in
                var open = stat()
                let fd = Int32(descriptor)
                guard fstat(fd, &open) == 0, open.st_ino == target.st_ino, open.st_dev == target.st_dev
                else { return nil }
                return fd
            }
        }
        let refusedDirectory = NSTemporaryDirectory() + "mac-overflow-trace-refused-\(UUID().uuidString)"
        let refused = Trace.Destination(
            directory: refusedDirectory, byteCap: 1, generations: 2, isFixture: true
        )
        defer { try? manager.removeItem(atPath: refusedDirectory) }
        Trace.destinationOverride = refused
        try? manager.createDirectory(atPath: refusedDirectory, withIntermediateDirectories: true)
        Trace.log("trace refused line one")
        let open = descriptors(on: refused.logPath)
        check(!open.isEmpty, "the trace holds its file open between lines")
        check(
            open.allSatisfy { fcntl($0, F_GETFD) & FD_CLOEXEC != 0 },
            "the trace descriptor does not survive an exec")
        try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: refusedDirectory)
        Trace.log("trace refused line two")
        try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: refusedDirectory)
        check(
            ((try? String(contentsOfFile: refused.logPath, encoding: .utf8)) ?? "")
                .contains("trace rotation failed"),
            "a refused rotation says so in the log")
        check(
            descriptors(on: refused.logPath).isEmpty,
            "a refused rotation leaves no descriptor on the trace file")
        check(
            !Trace.quickEnabled(),
            "a refused rotation reports tracing disabled through quickEnabled")

        let cacheDirectory = NSTemporaryDirectory() + "mac-overflow-trace-cache-\(UUID().uuidString)"
        let cached = Trace.Destination(
            directory: cacheDirectory, byteCap: 9600, generations: 2, isFixture: false
        )
        defer { try? manager.removeItem(atPath: cacheDirectory) }
        try? manager.createDirectory(atPath: cacheDirectory, withIntermediateDirectories: true)
        Trace.destinationOverride = cached
        let withoutMarker = Trace.quickEnabled()
        let markerCreated = manager.createFile(atPath: cacheDirectory + "/trace.enabled", contents: Data())
        Trace.destinationOverride = cached
        let withMarker = Trace.quickEnabled()
        try? manager.removeItem(atPath: cacheDirectory + "/trace.enabled")
        let cachedAfterRemoval = Trace.quickEnabled()
        check(
            markerCreated && !withoutMarker && withMarker && cachedAfterRemoval,
            "quickEnabled caches positive marker hits instead of calling access() on every call"
        )
    }

    mutating func traceRefusedWriteKeepsTheCap() {
        let runner = Trace.destinationOverride
        defer { Trace.destinationOverride = runner }
        let manager = FileManager.default
        let root = NSTemporaryDirectory() + "mac-overflow-trace-refused-write-\(UUID().uuidString)"
        defer { try? manager.removeItem(atPath: root) }
        func fixture(_ name: String, cap: Int) -> Trace.Destination {
            let destination = Trace.Destination(
                directory: root + "/" + name, byteCap: cap, generations: 2, isFixture: true
            )
            Trace.destinationOverride = destination
            return destination
        }
        func size(_ path: String) -> Int {
            ((try? manager.attributesOfItem(atPath: path))?[.size] as? Int) ?? -1
        }
        let line = "refused"
        let measured = fixture("measured", cap: 1 << 20)
        Trace.log(line)
        let width = size(measured.logPath)
        guard width > 0 else {
            check(false, "the trace wrote the line that measures a line's width")
            return
        }
        let destination = fixture("counted", cap: 2 * width)
        var limit = rlimit()
        getrlimit(RLIMIT_FSIZE, &limit)
        let soft = limit.rlim_cur
        let disposition = signal(SIGXFSZ, SIG_IGN)
        limit.rlim_cur = 0
        setrlimit(RLIMIT_FSIZE, &limit)
        for _ in 0..<3 { Trace.log(line) }
        limit.rlim_cur = soft
        setrlimit(RLIMIT_FSIZE, &limit)
        signal(SIGXFSZ, disposition)
        let onDisk = size(destination.logPath)
        var lines = 0
        while !manager.fileExists(atPath: destination.generationPath(1)), lines < 8 {
            Trace.log(line)
            lines += 1
        }
        let rotated = size(destination.generationPath(1))
        check(onDisk == 0, "three refused lines left \(onDisk) bytes in trace.log")
        check(
            rotated == 2 * width,
            "a refused line leaves the byte count alone: trace.log.1 held \(rotated) bytes when it rotated, the cap is \(2 * width), one line is \(width)"
        )
    }
}

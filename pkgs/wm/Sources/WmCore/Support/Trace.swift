import Foundation

enum Trace {
    struct Destination {
        var directory: String
        var byteCap: Int = 8 << 20
        var generations: Int = 3
        var isFixture: Bool = false
        var markerPath: String { directory + "/trace.enabled" }
        var logPath: String { directory + "/trace.log" }
        func generationPath(_ index: Int) -> String {
            index == 0 ? logPath : "\(logPath).\(index)"
        }
    }

    private static let live = Destination(
        directory: NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview"
    )
    static var destinationOverride: Destination?
    private static var destination: Destination { destinationOverride ?? live }

    private static let ioLock = NSLock()
    private static var bytesWritten = 0
    private static var seededPath: String?
    private static var rotationBlocked = false

    private static let envTraceEnabled =
        ProcessInfo.processInfo.environment["MAC_OVERFLOW_TRACE"] != nil

    private static var cachedEnabled = envTraceEnabled
    private static var lastStatAt = CFAbsoluteTime(0)

    private static func enabled(in destination: Destination) -> Bool {
        if destination.isFixture { return !rotationBlocked }
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastStatAt > 0.5 {
            lastStatAt = now
            cachedEnabled = FileManager.default.fileExists(atPath: destination.markerPath) || envTraceEnabled
        }
        return cachedEnabled && !rotationBlocked
    }

    static func log(_ message: @autoclosure () -> String) {
        ioLock.lock()
        defer { ioLock.unlock() }
        let destination = Self.destination
        guard enabled(in: destination) else { return }
        var line = "[moo-trace] \(String(format: "%.3f", CFAbsoluteTimeGetCurrent())) \(message())\n"
        line.withUTF8 { buffer in
            try? FileManager.default.createDirectory(
                atPath: destination.directory, withIntermediateDirectories: true
            )
            if seededPath != destination.logPath {
                seededPath = destination.logPath
                let attrs = try? FileManager.default.attributesOfItem(atPath: destination.logPath)
                bytesWritten = (attrs?[.size] as? Int) ?? 0
            }
            let rotated = bytesWritten >= destination.byteCap
            if rotated, !rotate(destination) { return }
            let fd = open(destination.logPath, O_WRONLY | O_CREAT | O_APPEND, 0o644)
            guard fd >= 0 else { return }
            defer { close(fd) }
            if rotated {
                var note = "[moo-trace] trace rotated; previous lines are in trace.log.1\n"
                note.withUTF8 { bytesWritten += write(fd, $0.baseAddress, $0.count) }
            }
            bytesWritten += write(fd, buffer.baseAddress, buffer.count)
        }
    }

    private static func rotate(_ destination: Destination) -> Bool {
        let manager = FileManager.default
        try? manager.removeItem(atPath: destination.generationPath(destination.generations - 1))
        for index in stride(from: destination.generations - 1, through: 1, by: -1) {
            let source = destination.generationPath(index - 1)
            guard manager.fileExists(atPath: source) else { continue }
            do {
                try manager.moveItem(atPath: source, toPath: destination.generationPath(index))
            } catch {
                rotationBlocked = true
                let fd = open(destination.logPath, O_WRONLY | O_CREAT | O_APPEND, 0o644)
                guard fd >= 0 else { return false }
                defer { close(fd) }
                var note = "[moo-trace] trace rotation failed; stopping\n"
                note.withUTF8 { _ = write(fd, $0.baseAddress, $0.count) }
                return false
            }
        }
        bytesWritten = 0
        return true
    }

    static func ms(_ from: CFAbsoluteTime, _ to: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> String {
        String(format: "%.1fms", (to - from) * 1000)
    }
}

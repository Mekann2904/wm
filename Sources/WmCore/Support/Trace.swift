import Foundation

public enum Trace {
    package struct Destination {
        var directory: String
        package var byteCap: Int = 8 << 20
        package var generations: Int = 3
        var isFixture: Bool = false
        var markerPath: String { directory + "/trace.enabled" }
        package var logPath: String { directory + "/trace.log" }

        package init(directory: String, byteCap: Int = 8 << 20, generations: Int = 3, isFixture: Bool = false) {
            self.directory = directory
            self.byteCap = byteCap
            self.generations = generations
            self.isFixture = isFixture
        }

        package func generationPath(_ index: Int) -> String {
            index == 0 ? logPath : "\(logPath).\(index)"
        }
    }

    private static let live = Destination(
        directory: NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview"
    )
    package static var destinationOverride: Destination? {
        didSet { rotationBlocked = false }
    }
    private static var destination: Destination { destinationOverride ?? live }

    private static let ioLock = NSLock()
    private static var bytesWritten = 0
    private static var seededPath: String?
    private static var rotationBlocked = false
    private static var logFD: Int32 = -1
    private static var logFDPath: String?

    private static let envTraceEnabled =
        ProcessInfo.processInfo.environment["WM_TRACE"] != nil

    private static var cachedEnabled = envTraceEnabled
    private static var lastStatAt = CFAbsoluteTime(0)

    private static func enabled(in destination: Destination) -> Bool {
        if destination.isFixture { return !rotationBlocked }
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastStatAt > 0.5 {
            lastStatAt = now
            cachedEnabled = FileManager.default.fileExists(atPath: destination.markerPath) || envTraceEnabled
            reopenIfReplaced(destination)
        }
        return cachedEnabled && !rotationBlocked
    }

    /// A deleted or replaced trace.log is written again under its new inode, as it
    /// was when every line reopened the file.
    private static func reopenIfReplaced(_ destination: Destination) {
        guard logFD >= 0 else { return }
        var pathStat = stat()
        var fdStat = stat()
        if stat(destination.logPath, &pathStat) != 0
            || fstat(logFD, &fdStat) != 0
            || pathStat.st_ino != fdStat.st_ino
            || pathStat.st_dev != fdStat.st_dev
        {
            closeLog()
        }
    }

    private static func closeLog() {
        if logFD >= 0 { close(logFD) }
        logFD = -1
        logFDPath = nil
    }

    private static func openLog(_ destination: Destination) -> Bool {
        closeLog()
        let fd = open(destination.logPath, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return false }
        logFD = fd
        logFDPath = destination.logPath
        return true
    }

    /// The file stays open across lines: opening it per line cost two syscalls a
    /// line, and a pointer event traces one line.
    public static func log(_ message: @autoclosure () -> String) {
        ioLock.lock()
        defer { ioLock.unlock() }
        let destination = Self.destination
        guard enabled(in: destination) else { return }
        var line = "[wm-trace] \(String(format: "%.3f", CFAbsoluteTimeGetCurrent())) \(message())\n"
        line.withUTF8 { buffer in
            if seededPath != destination.logPath {
                try? FileManager.default.createDirectory(
                    atPath: destination.directory, withIntermediateDirectories: true
                )
                seededPath = destination.logPath
                let attrs = try? FileManager.default.attributesOfItem(atPath: destination.logPath)
                bytesWritten = (attrs?[.size] as? Int) ?? 0
                if logFDPath != destination.logPath { closeLog() }
            }
            if logFD < 0, !openLog(destination) { return }
            if bytesWritten >= destination.byteCap {
                guard rotate(destination), openLog(destination) else { return }
                var note = "[wm-trace] trace rotated; previous lines are in trace.log.1\n"
                note.withUTF8 { bytesWritten += write(logFD, $0.baseAddress, $0.count) }
            }
            bytesWritten += write(logFD, buffer.baseAddress, buffer.count)
        }
    }

    private static func rotate(_ destination: Destination) -> Bool {
        closeLog()
        let manager = FileManager.default
        try? manager.removeItem(atPath: destination.generationPath(destination.generations - 1))
        for index in stride(from: destination.generations - 1, through: 1, by: -1) {
            let source = destination.generationPath(index - 1)
            guard manager.fileExists(atPath: source) else { continue }
            do {
                try manager.moveItem(atPath: source, toPath: destination.generationPath(index))
            } catch {
                rotationBlocked = true
                if openLog(destination) {
                    var note = "[wm-trace] trace rotation failed; stopping\n"
                    note.withUTF8 { _ = write(logFD, $0.baseAddress, $0.count) }
                    closeLog()
                }
                return false
            }
        }
        bytesWritten = 0
        return true
    }

    package static func ms(_ from: CFAbsoluteTime, _ to: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> String {
        String(format: "%.1fms", (to - from) * 1000)
    }
}

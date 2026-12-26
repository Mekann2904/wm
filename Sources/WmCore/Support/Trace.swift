import Foundation
import os.lock

/// Pointer-stable `os_unfair_lock` wrapper stored inline inside a single `ManagedBuffer`
/// allocation for Apple Silicon low-overhead synchronization across Xcode and Nix toolchains.
package final class UnfairLock: @unchecked Sendable {
    private final class Storage: ManagedBuffer<Void, os_unfair_lock> {
        deinit {
            _ = withUnsafeMutablePointerToElements { $0.deinitialize(count: 1) }
        }
    }

    private let storage: Storage

    package init() {
        let buffer = Storage.create(minimumCapacity: 1) { _ in () }
        buffer.withUnsafeMutablePointerToElements { $0.initialize(to: os_unfair_lock()) }
        // Storage.create returns ManagedBuffer<Void, os_unfair_lock>, dynamically typed as Storage.
        storage = unsafeDowncast(buffer, to: Storage.self)
    }

    @inline(__always)
    package func lock() {
        storage.withUnsafeMutablePointerToElements { os_unfair_lock_lock($0) }
    }

    @inline(__always)
    package func unlock() {
        storage.withUnsafeMutablePointerToElements { os_unfair_lock_unlock($0) }
    }

    @inline(__always)
    package func withLock<R>(_ body: () throws -> R) rethrows -> R {
        storage.withUnsafeMutablePointerToElements { os_unfair_lock_lock($0) }
        defer { storage.withUnsafeMutablePointerToElements { os_unfair_lock_unlock($0) } }
        return try body()
    }
}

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
        get { stateLock.withLock { _destinationOverride } }
        set {
            stateLock.withLock {
                _destinationOverride = newValue
                isFixtureOverride = newValue?.isFixture ?? false
                rotationBlocked = false
            }
        }
    }
    private static var _destinationOverride: Destination?
    private static var isFixtureOverride = false
    private static var destination: Destination { _destinationOverride ?? live }

    private static let stateLock = UnfairLock()
    private static let ioLock = NSRecursiveLock()
    private static var bytesWritten = 0
    private static var seededPath: String?
    private static var rotationBlocked = false
    private static var logFD: Int32 = -1
    private static var logFDPath: String?

    private static let envTraceEnabled =
        ProcessInfo.processInfo.environment["WM_TRACE"] != nil

    private static var cachedEnabled = envTraceEnabled
    private static var lastStatAt = CFAbsoluteTime(0)

    package static func quickEnabled() -> Bool {
        stateLock.lock()
        if isFixtureOverride {
            let active = !rotationBlocked
            stateLock.unlock()
            return active
        }
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastStatAt <= 0.5 {
            let active = cachedEnabled && !rotationBlocked
            stateLock.unlock()
            return active
        }
        stateLock.unlock()
        return true
    }

    private static func enabled(in destination: Destination) -> Bool {
        if destination.isFixture {
            return stateLock.withLock { !rotationBlocked }
        }
        let now = CFAbsoluteTimeGetCurrent()
        stateLock.lock()
        let needsRefresh = now - lastStatAt > 0.5
        if !needsRefresh {
            let active = cachedEnabled && !rotationBlocked
            stateLock.unlock()
            return active
        }
        lastStatAt = now
        stateLock.unlock()
        let exists = envTraceEnabled || access(destination.markerPath, F_OK) == 0
        reopenIfReplaced(destination)
        return stateLock.withLock {
            cachedEnabled = exists
            return cachedEnabled && !rotationBlocked
        }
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
        bytesWritten = Int(lseek(fd, 0, SEEK_END))
        return true
    }

    private static func formatTimestamp(_ seconds: CFAbsoluteTime) -> String {
        let totalMillis = Int64((seconds * 1000.0).rounded())
        let negative = totalMillis < 0
        let absMillis = negative ? -totalMillis : totalMillis
        let whole = absMillis / 1000
        let frac = absMillis % 1000
        let fracPrefix: String
        if frac < 10 {
            fracPrefix = ".00"
        } else if frac < 100 {
            fracPrefix = ".0"
        } else {
            fracPrefix = "."
        }
        return negative ? "-\(whole)\(fracPrefix)\(frac)" : "\(whole)\(fracPrefix)\(frac)"
    }

    /// The file stays open across lines: opening it per line cost two syscalls a
    /// line, and a pointer event traces one line.
    public static func log(_ message: @autoclosure () -> String) {
        guard quickEnabled() else { return }
        ioLock.lock()
        defer { ioLock.unlock() }
        let destination = stateLock.withLock { _destinationOverride ?? live }
        guard enabled(in: destination) else { return }
        let now = CFAbsoluteTimeGetCurrent()
        let text = message()
        var line = "[wm-trace] "
        line.reserveCapacity(32 + text.utf8.count)
        line.append(formatTimestamp(now))
        line.append(" ")
        line.append(text)
        line.append("\n")
        line.withUTF8 { buffer in
            if seededPath != destination.logPath {
                try? FileManager.default.createDirectory(
                    atPath: destination.directory, withIntermediateDirectories: true
                )
                seededPath = destination.logPath
                if logFDPath != destination.logPath { closeLog() }
            }
            if logFD < 0, !openLog(destination) { return }
            if bytesWritten >= destination.byteCap {
                guard rotate(destination), openLog(destination) else { return }
                var note = "[wm-trace] trace rotated; previous lines are in trace.log.1\n"
                note.withUTF8 { bytesWritten += max(0, write(logFD, $0.baseAddress, $0.count)) }
            }
            bytesWritten += max(0, write(logFD, buffer.baseAddress, buffer.count))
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
                stateLock.withLock { rotationBlocked = true }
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
        let tenths = Int64(((to - from) * 10_000.0).rounded())
        let negative = tenths < 0
        let absTenths = negative ? -tenths : tenths
        let whole = absTenths / 10
        let frac = absTenths % 10
        return negative ? "-\(whole).\(frac)ms" : "\(whole).\(frac)ms"
    }
}

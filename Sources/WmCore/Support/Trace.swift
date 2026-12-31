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
                lastStatNs = 0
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
    private static var lastStatNs: UInt64 = 0
    private static let statIntervalNs: UInt64 = 500_000_000

    package static func quickEnabled() -> Bool {
        stateLock.lock()
        if isFixtureOverride {
            let active = !rotationBlocked
            stateLock.unlock()
            return active
        }
        let nowNs = DispatchTime.now().uptimeNanoseconds
        if lastStatNs != 0 && nowNs &- lastStatNs <= statIntervalNs {
            let active = cachedEnabled && !rotationBlocked
            stateLock.unlock()
            return active
        }
        let markerPath = (_destinationOverride ?? live).markerPath
        stateLock.unlock()
        let exists = envTraceEnabled || access(markerPath, F_OK) == 0
        stateLock.lock()
        cachedEnabled = exists
        lastStatNs = nowNs
        let active = exists && !rotationBlocked
        stateLock.unlock()
        return active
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

    private static func writeTimestamp(_ seconds: CFAbsoluteTime, into buffer: UnsafeMutablePointer<UInt8>) -> Int {
        let totalMillis = Int64((seconds * 1000.0).rounded())
        var pos = 0
        let absMillis: UInt64
        if totalMillis < 0 {
            buffer[pos] = UInt8(ascii: "-")
            pos += 1
            absMillis = UInt64(bitPattern: -totalMillis)
        } else {
            absMillis = UInt64(bitPattern: totalMillis)
        }
        var whole = absMillis / 1000
        let frac = Int(absMillis % 1000)
        // Write whole digits in reverse into scratch area, then flip into buffer.
        let digitStart = pos
        if whole == 0 {
            buffer[pos] = UInt8(ascii: "0")
            pos += 1
        } else {
            while whole > 0 {
                buffer[pos] = UInt8(ascii: "0") &+ UInt8(whole % 10)
                pos += 1
                whole /= 10
            }
            var lo = digitStart
            var hi = pos - 1
            while lo < hi {
                let tmp = buffer[lo]
                buffer[lo] = buffer[hi]
                buffer[hi] = tmp
                lo += 1
                hi -= 1
            }
        }
        buffer[pos] = UInt8(ascii: ".")
        buffer[pos + 1] = UInt8(ascii: "0") &+ UInt8(frac / 100)
        buffer[pos + 2] = UInt8(ascii: "0") &+ UInt8((frac / 10) % 10)
        buffer[pos + 3] = UInt8(ascii: "0") &+ UInt8(frac % 10)
        return pos + 4
    }

    private static func writeBytesLocked(_ pointer: UnsafeRawPointer, count: Int, to destination: Destination) {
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
        bytesWritten += max(0, write(logFD, pointer, count))
    }

    /// The file stays open across lines: opening it per line cost two syscalls a
    /// line, and a pointer event traces one line.
    public static func log(_ message: @autoclosure () -> String) {
        let destination: Destination
        let needsRefresh: Bool
        stateLock.lock()
        if isFixtureOverride {
            if rotationBlocked {
                stateLock.unlock()
                return
            }
            destination = _destinationOverride ?? live
            stateLock.unlock()
            needsRefresh = false
        } else {
            let nowNs = DispatchTime.now().uptimeNanoseconds
            if lastStatNs != 0 && nowNs &- lastStatNs <= statIntervalNs {
                if !cachedEnabled || rotationBlocked {
                    stateLock.unlock()
                    return
                }
                destination = _destinationOverride ?? live
                stateLock.unlock()
                needsRefresh = false
            } else {
                lastStatNs = nowNs
                destination = _destinationOverride ?? live
                stateLock.unlock()
                needsRefresh = true
            }
        }
        ioLock.lock()
        defer { ioLock.unlock() }
        if needsRefresh {
            let exists = envTraceEnabled || access(destination.markerPath, F_OK) == 0
            reopenIfReplaced(destination)
            let active: Bool = stateLock.withLock {
                cachedEnabled = exists
                return cachedEnabled && !rotationBlocked
            }
            guard active else { return }
        }
        let now = CFAbsoluteTimeGetCurrent()
        let text = message()
        let textCount = text.utf8.count
        let prefixCount = 11 // "[wm-trace] "
        let maxHeader = prefixCount + 32 + 1 // prefix + timestamp + space
        let totalCapacity = maxHeader + textCount + 1
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: totalCapacity) { buffer in
            guard let base = buffer.baseAddress else { return }
            // "[wm-trace] "
            base[0] = 0x5B; base[1] = 0x77; base[2] = 0x6D; base[3] = 0x2D
            base[4] = 0x74; base[5] = 0x72; base[6] = 0x61; base[7] = 0x63
            base[8] = 0x65; base[9] = 0x5D; base[10] = 0x20
            var len = prefixCount + writeTimestamp(now, into: base.advanced(by: prefixCount))
            base[len] = 0x20
            len += 1
            var mutableText = text
            mutableText.withUTF8 { utf8 in
                if let src = utf8.baseAddress, utf8.count > 0 {
                    base.advanced(by: len).initialize(from: src, count: utf8.count)
                    len += utf8.count
                }
            }
            base[len] = 0x0A
            len += 1
            writeBytesLocked(base, count: len, to: destination)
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

    /// A plugin's one counter: Metrics is package, which a plugin cannot name.
    public static func recordRingQuery() {
        Metrics.record(.ringQueries)
    }

    /// A plugin's animator reports one settled animation: ms is package, which a plugin cannot name.
    public static func animatorSettled(
        kind: String, monitor: MonitorId, ticks: Int, maxGap: CFTimeInterval,
        startedAt: CFAbsoluteTime, now: CFAbsoluteTime
    ) {
        log(
            "animator settle kind=\(kind) monitor=\(monitor)"
                + " ticks=\(ticks)"
                + " maxGap=\(ms(0, maxGap))"
                + " total=\(ms(startedAt, now))"
        )
    }

    /// Low-overhead IPC, write-amplification, and main-thread stall counters flushed periodically
    /// when tracing is enabled so `trace.log` records totals without per-call formatting overhead.
    package enum Metrics {
        package enum Counter: Int, CaseIterable {
            case axRaise
            case axSetPosition
            case axSetSize
            case axSetFocus
            case axGetFocus
            case axSetMain
            case axSkipRaise
            case axSkipFocusRead
            case wsWindowList
            case wsWindowListCacheHit
            case wsWindowInfo
            case wsWindowFrames
            case wsWindowImage
            case wsDisplayCapture
            case frameWrites
            case frameSkippedPos
            case frameRetries
            case frameVerifies
            case mainStalls
            case ringQueries
        }

        private static let lock = UnfairLock()
        private static var counts = [Int](repeating: 0, count: Counter.allCases.count)
        private static var lastFlushAt: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
        package static let flushInterval: CFTimeInterval = 30.0

        @inline(__always)
        package static func record(_ counter: Counter, _ delta: Int = 1) {
            lock.lock()
            counts[counter.rawValue] &+= delta
            lock.unlock()
        }

        package static func snapshot() -> [Counter: Int] {
            lock.lock()
            let current = counts
            lock.unlock()
            var result: [Counter: Int] = [:]
            for c in Counter.allCases {
                let v = current[c.rawValue]
                if v != 0 { result[c] = v }
            }
            return result
        }

        package static func reset() {
            lock.lock()
            counts = [Int](repeating: 0, count: Counter.allCases.count)
            lastFlushAt = CFAbsoluteTimeGetCurrent()
            lock.unlock()
        }

        package static func flushIfDue(now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
            guard Trace.quickEnabled() else { return }
            lock.lock()
            guard now - lastFlushAt >= flushInterval else {
                lock.unlock()
                return
            }
            let elapsed = now - lastFlushAt
            let current = counts
            counts = [Int](repeating: 0, count: Counter.allCases.count)
            lastFlushAt = now
            lock.unlock()
            var total = 0
            for v in current { total &+= v }
            guard total > 0 else { return }
            func c(_ k: Counter) -> Int { current[k.rawValue] }
            Trace.log(
                "metrics window=\(Int(elapsed.rounded()))s"
                    + " ax(raise=\(c(.axRaise)) skipRaise=\(c(.axSkipRaise)) focus=\(c(.axSetFocus))"
                    + " read=\(c(.axGetFocus)) skipRead=\(c(.axSkipFocusRead)) main=\(c(.axSetMain))"
                    + " pos=\(c(.axSetPosition)) size=\(c(.axSetSize)))"
                    + " ws(list=\(c(.wsWindowList)) hit=\(c(.wsWindowListCacheHit)) info=\(c(.wsWindowInfo))"
                    + " frames=\(c(.wsWindowFrames)) img=\(c(.wsWindowImage)) disp=\(c(.wsDisplayCapture)))"
                    + " write(ok=\(c(.frameWrites)) skipPos=\(c(.frameSkippedPos)) retry=\(c(.frameRetries)) verify=\(c(.frameVerifies)))"
                    + " ring=\(c(.ringQueries)) mainStalls=\(c(.mainStalls))"
            )
        }
    }
}

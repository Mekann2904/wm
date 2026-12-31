import Foundation
import WmCore
import WmKernel

/// The machine as a suite writes to it: every call `WindowWriter` asks for is a table here. The
/// defaults refuse every write and list no frame back, as no application owns a fixture window; the
/// lanes are the registry's own, so a suite drains a write where it always did. A lane reads a table
/// as it writes while a suite swaps it, so each table lives under one lock.
package final class ScriptedWriter: WindowWriter {
    private let lock = NSLock()
    private var storedWrite: (WriteAttribute, WindowRecord, Box) -> Bool = { _, _, _ in false }
    private var storedFrames: (Set<WindowId>) -> [WindowId: Box] = { _ in [:] }
    private var storedCallTimeouts: [(WindowId, Double)]? = []
    private var timeoutCount = 0

    package func countTimeoutsOnly() {
        lock.lock()
        storedCallTimeouts = nil
        lock.unlock()
    }

    package var callTimeoutCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return timeoutCount
    }
    private var storedFocus: ((WindowRecord, Bool) -> Void)?
    private var storedFocuses: [(window: WindowId, raise: Bool)] = []
    private var storedRaises: [(window: WindowId, pid: pid_t, byRecord: Bool)] = []
    private var storedPressClose: (WindowId, pid_t) -> Bool = { _, _ in false }
    private var storedCloses: [(window: WindowId, pid: pid_t)] = []
    private var storedTerminate: (pid_t) -> Bool = { _ in false }
    private var storedTerminates: [pid_t] = []

    /// Whether the application took the write.
    package var write: (WriteAttribute, WindowRecord, Box) -> Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedWrite
        }
        set {
            lock.lock()
            storedWrite = newValue
            lock.unlock()
        }
    }

    /// What a read-back finds: the frames the window server lists, by window.
    package var frames: (Set<WindowId>) -> [WindowId: Box] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedFrames
        }
        set {
            lock.lock()
            storedFrames = newValue
            lock.unlock()
        }
    }

    /// The timeouts set around the writes so far, oldest first: the window and the seconds.
    package var callTimeouts: [(WindowId, Double)] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedCallTimeouts ?? []
        }
    }

    /// What a focus does; nil only notes the ask in `focuses`.
    package var focus: ((WindowRecord, Bool) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedFocus
        }
        set {
            lock.lock()
            storedFocus = newValue
            lock.unlock()
        }
    }

    /// The focuses asked so far, oldest first: the window and whether a raise was asked with it.
    package var focuses: [(window: WindowId, raise: Bool)] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedFocuses
        }
    }

    /// Every raise asked, oldest first, with whether the kernel named a record for it. Nothing is
    /// raised and no answer is read: the kernel decides nothing on one.
    package var raises: [(window: WindowId, pid: pid_t, byRecord: Bool)] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedRaises
        }
    }

    /// Whether the close button was pressed; every ask is noted in `closes`, oldest first.
    package var pressClose: (WindowId, pid_t) -> Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedPressClose
        }
        set {
            lock.lock()
            storedPressClose = newValue
            lock.unlock()
        }
    }

    package var closes: [(window: WindowId, pid: pid_t)] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedCloses
        }
    }

    /// Whether the application accepted a terminate request; every ask is noted in `terminates`.
    package var terminate: (pid_t) -> Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedTerminate
        }
        set {
            lock.lock()
            storedTerminate = newValue
            lock.unlock()
        }
    }

    package var terminates: [pid_t] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedTerminates
        }
    }

    package init() {}

    package func setAttribute(_ attribute: WriteAttribute, of record: WindowRecord, to frame: Box) -> Bool {
        write(attribute, record, frame)
    }

    package func setCallTimeout(_ record: WindowRecord, seconds: Double) {
        lock.lock()
        timeoutCount += 1
        storedCallTimeouts?.append((record.windowID, seconds))
        lock.unlock()
    }

    package func probeFrames(_ ids: Set<WindowId>) -> [WindowId: Box] {
        frames(ids)
    }

    package func lane(for pid: pid_t) -> ApplicationLane {
        ApplicationLane.of(pid: pid)
    }

    package func raise(_ record: WindowRecord) -> Bool {
        notedRaise(record.windowID, record.pid, byRecord: true)
        return true
    }

    package func raise(windowID: WindowId, pid: pid_t) -> Bool {
        notedRaise(windowID, pid, byRecord: false)
        return true
    }

    private func notedRaise(_ windowID: WindowId, _ pid: pid_t, byRecord: Bool) {
        lock.lock()
        storedRaises.append((windowID, pid, byRecord))
        lock.unlock()
    }

    package func focus(_ record: WindowRecord, raise: Bool) {
        lock.lock()
        let table = storedFocus
        storedFocuses.append((record.windowID, raise))
        lock.unlock()
        table?(record, raise)
    }

    package func pressClose(windowID: WindowId, of pid: pid_t) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storedCloses.append((windowID, pid))
        return storedPressClose(windowID, pid)
    }

    package func terminate(pid: pid_t) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storedTerminates.append(pid)
        return storedTerminate(pid)
    }
}

extension SelfTest {
    /// The tables a kit-built engine's frame writes go through. Every engine the kit builds writes
    /// through a `ScriptedWriter`; asking for those of the real machine's engine is a trap.
    package static func scriptedWriter(of engine: Engine) -> ScriptedWriter {
        guard let writer = engine.applier.windowWriter as? ScriptedWriter else {
            preconditionFailure("only a kit-built engine writes through tables")
        }
        return writer
    }
}

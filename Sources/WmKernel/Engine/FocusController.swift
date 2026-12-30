import Foundation
import WmCore

/// The focus hop of one engine: the latest ask wins, a hop waits for the application's lane, and an
/// application that is not running is not asked. The focus itself is the writer's answer.
package final class FocusController {
    private let lock = UnfairLock()
    private let ports: KernelPorts
    private let afterFocus: (WindowRecord) -> Void
    /// The queue a hop is scheduled on. A suite holds it to order an ask against its hop, as it held
    /// the application's lane.
    package let hopQueue = DispatchQueue(label: "wm.focus", qos: .userInteractive)
    private var latestFocus: (record: WindowRecord, raise: Bool, generation: UInt64, enqueuedAt: CFAbsoluteTime)?
    private var focusGeneration: UInt64 = 0
    private var focusTarget: (id: WindowId, pid: pid_t)?
    private var lastRequestedFocus: (id: WindowId, pid: pid_t, at: CFAbsoluteTime)?
    private var focusHopScheduled = false

    /// `afterFocus` runs on the application's lane once the writer has answered a focus that was still
    /// the one asked for.
    package init(ports: KernelPorts, afterFocus: @escaping (WindowRecord) -> Void = { _ in }) {
        self.ports = ports
        self.afterFocus = afterFocus
    }

    /// True while a focus request for `id` is still queued/in-flight or was issued within `window`
    /// seconds, preventing follow-mouse from re-sending duplicate focus IPC while async activation
    /// is still settling.
    package func isFocusPendingOrRecent(
        for id: WindowId,
        within window: CFTimeInterval = 0.15,
        now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if focusTarget?.id == id { return true }
        if let last = lastRequestedFocus, last.id == id, now - last.at < window { return true }
        return false
    }

    /// Asks for `record` to be focused. An ask that arrives before the hop runs replaces the one before it.
    package func focusAsync(_ record: WindowRecord, raise: Bool) {
        let enqueuedAt = CFAbsoluteTimeGetCurrent()
        lock.lock()
        focusGeneration &+= 1
        latestFocus = (record, raise, focusGeneration, enqueuedAt)
        focusTarget = (record.windowID, record.pid)
        lastRequestedFocus = (record.windowID, record.pid, enqueuedAt)
        let shouldHop = !focusHopScheduled
        focusHopScheduled = true
        lock.unlock()
        guard shouldHop else { return }
        hopQueue.async { [self] in
            let hopStartedAt = CFAbsoluteTimeGetCurrent()
            lock.lock()
            let pending = latestFocus
            latestFocus = nil
            focusHopScheduled = false
            lock.unlock()
            guard let pending else { return }
            guard ports.platform.isApplicationRunning(pending.record.pid) else {
                lock.lock()
                if focusGeneration == pending.generation {
                    focusTarget = nil
                    if lastRequestedFocus?.id == pending.record.windowID { lastRequestedFocus = nil }
                }
                lock.unlock()
                return
            }
            ports.writer.lane(for: pending.record.pid).async { [self] in
                let laneStartedAt = CFAbsoluteTimeGetCurrent()
                lock.lock()
                let current = focusGeneration == pending.generation
                lock.unlock()
                guard current else { return }
                ports.writer.focus(pending.record, raise: pending.raise)
                let finishedAt = CFAbsoluteTimeGetCurrent()
                lock.lock()
                let stillCurrent = focusGeneration == pending.generation
                if stillCurrent { focusTarget = nil }
                lock.unlock()
                Trace.log(
                    "focus queue id=\(pending.record.windowID) pid=\(pending.record.pid)"
                        + " hop=\(Trace.ms(pending.enqueuedAt, hopStartedAt))"
                        + " lane=\(Trace.ms(hopStartedAt, laneStartedAt))"
                        + " total=\(Trace.ms(pending.enqueuedAt, finishedAt))"
                )
                if stillCurrent { afterFocus(pending.record) }
            }
        }
    }

    /// Forgets the focus asked for: every pending ask, or the one that names a window in `windowIDs`.
    package func cancelPendingFocus(windowIDs: Set<WindowId>? = nil) {
        lock.lock()
        if let windowIDs {
            if let last = lastRequestedFocus, windowIDs.contains(last.id) {
                lastRequestedFocus = nil
            }
            guard focusTarget.map({ windowIDs.contains($0.id) }) == true else {
                lock.unlock()
                return
            }
        } else {
            lastRequestedFocus = nil
        }
        focusGeneration &+= 1
        focusTarget = nil
        latestFocus = nil
        lock.unlock()
    }

    package func forget(pid: pid_t) {
        lock.lock()
        if lastRequestedFocus?.pid == pid {
            lastRequestedFocus = nil
        }
        if focusTarget?.pid == pid {
            focusGeneration &+= 1
            focusTarget = nil
            latestFocus = nil
        }
        lock.unlock()
    }
}

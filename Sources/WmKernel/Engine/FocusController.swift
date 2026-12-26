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
    private var latestFocus: (record: WindowRecord, raise: Bool, generation: UInt64)?
    private var focusGeneration: UInt64 = 0
    private var focusTarget: (id: WindowId, pid: pid_t)?
    private var focusHopScheduled = false

    /// `afterFocus` runs on the application's lane once the writer has answered a focus that was still
    /// the one asked for.
    package init(ports: KernelPorts, afterFocus: @escaping (WindowRecord) -> Void = { _ in }) {
        self.ports = ports
        self.afterFocus = afterFocus
    }

    /// Asks for `record` to be focused. An ask that arrives before the hop runs replaces the one before it.
    package func focusAsync(_ record: WindowRecord, raise: Bool) {
        lock.lock()
        focusGeneration &+= 1
        latestFocus = (record, raise, focusGeneration)
        focusTarget = (record.windowID, record.pid)
        let shouldHop = !focusHopScheduled
        focusHopScheduled = true
        lock.unlock()
        guard shouldHop else { return }
        hopQueue.async { [self] in
            lock.lock()
            let pending = latestFocus
            latestFocus = nil
            focusHopScheduled = false
            lock.unlock()
            guard let pending else { return }
            guard ports.platform.isApplicationRunning(pending.record.pid) else {
                lock.lock()
                if focusGeneration == pending.generation { focusTarget = nil }
                lock.unlock()
                return
            }
            ports.writer.lane(for: pending.record.pid).async { [self] in
                lock.lock()
                let current = focusGeneration == pending.generation
                if current { focusTarget = nil }
                lock.unlock()
                guard current else { return }
                ports.writer.focus(pending.record, raise: pending.raise)
                afterFocus(pending.record)
            }
        }
    }

    /// Forgets the focus asked for: every pending ask, or the one that names a window in `windowIDs`.
    package func cancelPendingFocus(windowIDs: Set<WindowId>? = nil) {
        lock.lock()
        if let windowIDs, !(focusTarget.map { windowIDs.contains($0.id) } ?? false) {
            lock.unlock()
            return
        }
        focusGeneration &+= 1
        focusTarget = nil
        latestFocus = nil
        lock.unlock()
    }

    func forget(pid: pid_t) {
        lock.lock()
        if focusTarget?.pid == pid {
            focusGeneration &+= 1
            focusTarget = nil
            latestFocus = nil
        }
        lock.unlock()
    }
}

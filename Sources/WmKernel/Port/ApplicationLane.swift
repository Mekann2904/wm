import Dispatch
import Foundation
import WmCore

/// One application's serial lane: the machine calls made on it run one at a time, in the order they
/// were queued. A lane that was closed takes no more work; what it queued still runs. An application
/// has one lane at a time, kept here until it is retired.
package final class ApplicationLane {
    private static let registryLock = UnfairLock()
    private static var live: [pid_t: ApplicationLane] = [:]

    /// The application's lane, made the first time it is asked for.
    package static func of(pid: pid_t) -> ApplicationLane {
        registryLock.lock()
        defer { registryLock.unlock() }
        if let existing = live[pid] { return existing }
        let created = ApplicationLane(pid: pid)
        live[pid] = created
        return created
    }

    /// Closes the application's lane and lets what it queued finish; the next ask makes a new one.
    /// The caller does not wait for that work.
    package static func retire(pid: pid_t) {
        registryLock.lock()
        defer { registryLock.unlock() }
        live[pid]?.close()
        live[pid] = nil
    }

    #if DEBUG
    package static func isLive(pid: pid_t) -> Bool {
        registryLock.lock()
        defer { registryLock.unlock() }
        return live[pid] != nil
    }
    #endif

    let pid: pid_t
    private let dispatchQueue: DispatchQueue
    private let lifecycleLock = UnfairLock()
    private var acceptingWork = true

    init(pid: pid_t) {
        self.pid = pid
        dispatchQueue = DispatchQueue(
            label: "wm.ax.pid-\(pid)",
            qos: .userInteractive
        )
    }

    static let emptyFlags = DispatchWorkItemFlags()

    package func async(_ work: @escaping () -> Void) {
        lifecycleLock.lock()
        if acceptingWork { dispatchQueue.async(flags: Self.emptyFlags, execute: work) }
        lifecycleLock.unlock()
    }

    package func asyncAfter(deadline: DispatchTime, execute workItem: DispatchWorkItem) {
        lifecycleLock.lock()
        if acceptingWork {
            dispatchQueue.asyncAfter(deadline: deadline, execute: workItem)
        } else {
            workItem.cancel()
        }
        lifecycleLock.unlock()
    }

    package func sync(_ work: () -> Void) {
        dispatchQueue.sync(execute: work)
    }

    func close() {
        lifecycleLock.lock()
        acceptingWork = false
        lifecycleLock.unlock()
    }
}

/// Monotonic seconds on a write lane and its one-shot wakes, together: a wake is due when the clock
/// reaches the time it was armed for. The daemon reads the system's uptime and arms the lane itself;
/// a suite moves the first by hand and fires the second itself, so a ladder of retries or a
/// read-back's wait takes no real time.
package struct LaneClock {
    package var now: () -> TimeInterval
    package var schedule: (ApplicationLane, TimeInterval, @escaping () -> Void) -> AnyObject
    package var cancel: (AnyObject) -> Void

    package init(
        now: @escaping () -> TimeInterval,
        schedule: @escaping (ApplicationLane, TimeInterval, @escaping () -> Void) -> AnyObject,
        cancel: @escaping (AnyObject) -> Void
    ) {
        self.now = now
        self.schedule = schedule
        self.cancel = cancel
    }

    /// The system's uptime, each wake armed on its lane.
    package static let lane = LaneClock(
        now: { Double(DispatchTime.now().uptimeNanoseconds) * 1e-9 },
        schedule: { lane, delay, fire in
            let work = DispatchWorkItem(qos: .unspecified, flags: ApplicationLane.emptyFlags, block: fire)
            lane.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        },
        cancel: { ($0 as? DispatchWorkItem)?.cancel() }
    )
}

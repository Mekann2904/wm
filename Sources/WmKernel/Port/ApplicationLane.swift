import Dispatch
import Foundation

/// One application's serial lane: the machine calls made on it run one at a time, in the order they
/// were queued. A lane that was closed takes no more work; what it queued still runs. An application
/// has one lane at a time, kept here until it is retired.
package final class ApplicationLane {
    private static let registryLock = NSLock()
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
    package static func retire(pid: pid_t) {
        registryLock.lock()
        let lane = live[pid]
        registryLock.unlock()
        guard let lane else { return }

        lane.closeAndWait()
        registryLock.lock()
        if live[pid] === lane {
            live[pid] = nil
        }
        registryLock.unlock()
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
    private let lifecycleLock = NSLock()
    private var acceptingWork = true

    init(pid: pid_t) {
        self.pid = pid
        dispatchQueue = DispatchQueue(
            label: "wm.ax.pid-\(pid)",
            qos: .userInteractive
        )
    }

    package func async(_ work: @escaping () -> Void) {
        lifecycleLock.lock()
        if acceptingWork { dispatchQueue.async(execute: work) }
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

    func closeAndWait() {
        lifecycleLock.lock()
        acceptingWork = false
        lifecycleLock.unlock()
        dispatchQueue.sync {}
    }
}

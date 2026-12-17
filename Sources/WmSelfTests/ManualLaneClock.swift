import Foundation
import WmKernel

/// The lane clock of a fixture, moved by hand: a wake the applier arms is noted with the time it is
/// due and fires on its lane when the clock is moved to it. Nothing fires by itself, and a wake armed
/// with a time already past waits for the next move, as it would wait for its time on the daemon.
public final class ManualLaneClock {
    private struct Wake {
        let due: TimeInterval
        let delay: TimeInterval
        let token: NSObject
        let lane: ApplicationLane
        let fire: () -> Void
    }

    private let lock = NSLock()
    private var time: TimeInterval = 0
    private var wakes: [Wake] = []
    private var cancelled: Set<ObjectIdentifier> = []
    private var fired: Set<ObjectIdentifier> = []
    private var notedDelays: [TimeInterval] = []

    public init() {}

    /// The clock a fixture engine or applier is built with.
    package var clock: LaneClock {
        LaneClock(
            now: { [self] in
                lock.lock()
                defer { lock.unlock() }
                return time
            },
            schedule: { [self] lane, delay, fire in
                let token = NSObject()
                lock.lock()
                wakes.append(Wake(due: time + delay, delay: delay, token: token, lane: lane, fire: fire))
                lock.unlock()
                return token
            },
            cancel: { [self] token in
                lock.lock()
                cancelled.insert(ObjectIdentifier(token))
                lock.unlock()
            }
        )
    }

    /// The time the clock stands at, from zero.
    public var now: TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return time
    }

    /// The delays of the wakes fired so far, in the order they fired: a retry ladder's own delays.
    public var firedDelays: [TimeInterval] {
        lock.lock()
        defer { lock.unlock() }
        return notedDelays
    }

    /// How many wakes are armed and neither cancelled nor fired.
    public var armed: Int {
        lock.lock()
        defer { lock.unlock() }
        return wakes.filter { isLive($0) }.count
    }

    private func isLive(_ wake: Wake) -> Bool {
        !cancelled.contains(ObjectIdentifier(wake.token)) && !fired.contains(ObjectIdentifier(wake.token))
    }

    /// Moves the clock on to the earliest wake armed, fires it on its lane, and answers whether
    /// there was one.
    @discardableResult
    public func fireNext() -> Bool {
        lock.lock()
        guard let next = wakes.filter({ isLive($0) }).min(by: { $0.due < $1.due }) else {
            lock.unlock()
            return false
        }
        fired.insert(ObjectIdentifier(next.token))
        notedDelays.append(next.delay)
        time = max(time, next.due)
        lock.unlock()
        next.lane.async(next.fire)
        return true
    }

    /// Moves the clock by `seconds` and fires every wake due by then, earliest first. A wake a fired
    /// wake arms stays armed for the next move, as a later tick of the lane would fire it.
    public func advance(by seconds: TimeInterval) {
        lock.lock()
        time += seconds
        let due = wakes.filter { isLive($0) && $0.due <= time }.sorted { $0.due < $1.due }
        for wake in due {
            fired.insert(ObjectIdentifier(wake.token))
            notedDelays.append(wake.delay)
        }
        lock.unlock()
        for wake in due { wake.lane.async(wake.fire) }
    }

    /// Moves the clock on from wake to wake and fires each of them, until none is armed.
    public func fireAll() {
        while fireNext() {}
    }
}

extension SelfTest {
    /// Lets the lanes of `pids` run what was queued on each, then the main queue what they and the
    /// engine queued there.
    public static func drain(pids: [pid_t]) {
        for pid in pids { ApplicationLane.of(pid: pid).sync {} }
        drainMainQueue()
    }
}

import Foundation
import WmKernel

/// The lane clock of a fixture, moved by hand: a wake the applier arms is noted with the time it is
/// due and fires on its lane when the clock is moved to it. Nothing fires by itself, and a wake armed
/// with a time already past waits for the next move, as it would wait for its time on the daemon.
public final class ManualLaneClock {
    private struct Wake {
        let due: TimeInterval
        let token: NSObject
        let lane: ApplicationLane
        let fire: () -> Void
    }

    private let lock = NSLock()
    private var time: TimeInterval = 0
    private var wakes: [Wake] = []
    private var cancelled: Set<ObjectIdentifier> = []
    private var fired: Set<ObjectIdentifier> = []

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
                wakes.append(Wake(due: time + delay, token: token, lane: lane, fire: fire))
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
        for wake in due { fired.insert(ObjectIdentifier(wake.token)) }
        lock.unlock()
        for wake in due { wake.lane.async(wake.fire) }
    }
}

extension SelfTest {
    /// Lets the lanes of `pids` run what was queued on each, and the main queue what they and the
    /// engine queued there in return, two rounds deep. Each wait ends as soon as the work ran, and
    /// nothing else is in flight in a fixture the test steps itself.
    public static func drain(pids: [pid_t]) {
        for _ in 0..<2 {
            for pid in pids { ApplicationLane.of(pid: pid).sync {} }
            var drained = false
            DispatchQueue.main.async { drained = true }
            while !drained {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
            }
        }
    }

    /// Moves `clock` on to its next wake, fires it on its lane, and lets the lanes of `pids` and the
    /// main queue run what it queued. Answers whether a wake was armed.
    @discardableResult
    public static func step(_ clock: ManualLaneClock, pids: [pid_t]) -> Bool {
        guard clock.fireNext() else { return false }
        drain(pids: pids)
        return true
    }

    /// Lets the lanes of `pids` and the main queue finish, then moves `clock` from wake to wake
    /// until none is armed: a ladder of retries or a read-back runs to its end in no real time. A
    /// fixture that arms a wake at every wake stops the settle after a thousand, and the test's
    /// check fails on the state it reads.
    public static func settle(_ clock: ManualLaneClock, pids: [pid_t]) {
        drain(pids: pids)
        var steps = 0
        while steps < 1_000, step(clock, pids: pids) { steps += 1 }
    }
}

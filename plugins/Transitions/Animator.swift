import AppKit
import Foundation
import QuartzCore
import WmCore

final class TransitionTicker {
    final class Target: NSObject {
        var handler: (() -> Void)?
        @objc func fire() {
            handler?()
        }
    }

    private let target = Target()
    private var link: CADisplayLink?
    private var timer: Timer?
    private var boundDisplayID: MonitorId?

    init() {}

    func setHandler(_ handler: @escaping () -> Void) {
        target.handler = handler
    }

    /// Synchronizes glide ticks to the animating display's refresh cycle (`CADisplayLink`) rather
    /// than polling on a 1,000 Hz main-thread timer, falling back to 60 Hz when headless.
    func start(on monitor: MonitorId? = nil) {
        let wanted = monitor
        if link != nil || timer != nil {
            guard wanted != nil, wanted != boundDisplayID else { return }
            stop()
        }
        boundDisplayID = wanted
        let screen = wanted.flatMap { id in
            NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
            }
        } ?? NSScreen.main
        if let screen {
            let link = screen.displayLink(target: target, selector: #selector(Target.fire))
            link.add(to: RunLoop.main, forMode: RunLoop.Mode.common)
            self.link = link
        } else {
            let timer = Timer(
                timeInterval: 1.0 / 60.0,
                target: target,
                selector: #selector(Target.fire),
                userInfo: nil,
                repeats: true
            )
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    func stop() {
        link?.invalidate()
        link = nil
        timer?.invalidate()
        timer = nil
        boundDisplayID = nil
    }
}

final class Animator {
    /// One window's motion: the camera's frames run `from` to `glideTo`; `to` is
    /// the landing, the parked frame for an exit through a shared edge. `written`
    /// maps a camera frame to the frame the window server sees, nil once the
    /// window is hidden and the landing applies at once.
    struct Entry {
        let id: WindowId
        let from: Box
        let to: Box
        let glideTo: Box
        let written: ((Box) -> Box?)?
        let needsSize: ((Box) -> Bool)?
        let landsAtPark: Bool
        var consecutiveFailures = 0
        var velocity: Double = 0
        let draw: ((Box) -> Void)?

        init(_ entry: TransitionEntry) {
            self.init(entry, draw: nil)
        }

        init(_ entry: TransitionEntry, draw: ((Box) -> Void)?) {
            id = entry.id
            from = entry.from
            to = entry.to
            glideTo = entry.to
            written = nil
            needsSize = nil
            landsAtPark = false
            self.draw = draw
        }

        init(_ step: PanSlidePlan.Step) {
            id = step.id
            from = step.from
            to = step.landing
            glideTo = step.glideTo
            written = step.written(_:)
            needsSize = step.needsSize(_:)
            landsAtPark = step.parks
            draw = nil
        }

        var signedTravel: Double {
            let dx = glideTo.x - from.x
            let dy = glideTo.y - from.y
            return abs(dx) >= abs(dy) ? dx : dy
        }

        var travel: Double {
            max(
                abs(glideTo.x - from.x),
                abs(glideTo.y - from.y),
                abs(glideTo.width - from.width),
                abs(glideTo.height - from.height)
            )
        }
    }

    enum Kind {
        case glide
        case workspaceSlide
    }

    enum Timing {
        case curve
        case spring
    }

    // Mass 1, critical damping, stiffness 800: the spring Rift and niri move a pan with.
    // Motion under a pixel a frame reads as rest, so the pan settles there instead of at
    // Rift's quarter pixel and the column waiting to land arrives with the others.
    enum Spring {
        static let stiffness: Double = 800
        static let tolerance: Double = 2
        static let omega: Double = stiffness.squareRoot()

        static func progress(elapsed: Double, velocity: Double) -> Double {
            let t = max(elapsed, 0)
            return 1 - exp(-omega * t) * (1 + (omega - velocity) * t)
        }

        static func velocity(elapsed: Double, velocity: Double) -> Double {
            let t = max(elapsed, 0)
            return exp(-omega * t) * (velocity + omega * (omega - velocity) * t)
        }

        static func settled(progress: Double, velocity: Double, travel: Double) -> Bool {
            guard travel != 0 else { return true }
            return abs(1 - progress) * travel <= tolerance
                && abs(velocity) * travel / omega <= tolerance
        }

        static func carriedVelocity(_ velocity: Double, from oldTravel: Double, to newTravel: Double) -> Double {
            guard abs(newTravel) >= 1 else { return 0 }
            return velocity * oldTravel / newTravel
        }
    }

    final class Animation {
        let startedAt: CFAbsoluteTime
        let duration: Double
        let easing: BezierCurve
        let kind: Kind
        let timing: Timing
        let monitor: MonitorId
        var entries: [Entry]
        let settled: (Bool) -> Void
        var cancelled = false
        var tickCount = 0
        var lastStepAt: CFAbsoluteTime?
        var maxStepGap: CFTimeInterval = 0

        init(
            duration: Double,
            easing: BezierCurve,
            entries: [Entry],
            kind: Kind,
            timing: Timing = .curve,
            monitor: MonitorId,
            startedAt: CFAbsoluteTime,
            settled: @escaping (Bool) -> Void
        ) {
            self.startedAt = startedAt
            self.duration = duration
            self.easing = easing
            self.kind = kind
            self.timing = timing
            self.monitor = monitor
            self.entries = entries
            self.settled = settled
        }
    }

    enum FailurePolicy {
        static let consecutiveFailureLimit = 3
    }

    private var current: [MonitorId: Animation] = [:]
    private let ticker: TransitionTicker
    private let bezier: BezierCurve
    private let now: () -> CFAbsoluteTime
    let duration: Double
    var instant: Bool { duration <= 0 }
    private let write: (Entry, Box, MonitorId) -> Bool
    private var running = false

    init(
        duration: Double,
        easing: BezierCurve,
        now: @escaping () -> CFAbsoluteTime = CFAbsoluteTimeGetCurrent,
        apply: @escaping (Entry, Box, MonitorId) -> Bool
    ) {
        self.duration = max(duration, 0)
        bezier = easing
        self.now = now
        write = apply
        ticker = TransitionTicker()
        ticker.setHandler { [weak self] in
            self?.tick()
        }
    }

    deinit {
        ticker.stop()
    }

    func inFlight(on monitor: MonitorId?) -> Bool {
        monitor.map { current[$0] != nil } ?? !current.isEmpty
    }

    func animate(
        entries: [Entry],
        kind: Kind,
        on monitor: MonitorId,
        timing: Timing = .curve,
        settled: @escaping (Bool) -> Void = { _ in }
    ) {
        precondition(Thread.isMainThread)
        let previous = current[monitor]
        let carried = previous?.kind == kind ? Set(entries.map(\.id)) : []
        var entries = entries
        if timing == .spring, let previous, previous.kind == kind, previous.timing == .spring {
            let elapsed = now() - previous.startedAt
            for index in entries.indices {
                guard let old = previous.entries.first(where: { $0.id == entries[index].id }) else { continue }
                entries[index].velocity = Spring.carriedVelocity(
                    Spring.velocity(elapsed: elapsed, velocity: old.velocity),
                    from: old.signedTravel,
                    to: entries[index].signedTravel
                )
            }
        }
        finish(on: monitor, except: carried)
        guard !entries.isEmpty, duration > 0 else {
            stopTickerIfIdle()
            for entry in entries {
                _ = apply(entry, entry.to, monitor)
            }
            scheduleCompletion(Animation(
                duration: 0, easing: bezier, entries: entries, kind: kind, timing: timing, monitor: monitor,
                startedAt: now(), settled: settled))
            return
        }

        current[monitor] = Animation(
            duration: duration,
            easing: bezier,
            entries: entries,
            kind: kind,
            timing: timing,
            monitor: monitor,
            startedAt: now(),
            settled: settled
        )
        if !running {
            running = true
            ticker.start(on: monitor)
        } else {
            ticker.start(on: monitor)
        }
    }

    private func finish(on monitor: MonitorId, except carried: Set<WindowId> = []) {
        guard let animation = current.removeValue(forKey: monitor) else { return }
        animation.cancelled = true
        for entry in animation.entries where !carried.contains(entry.id) {
            _ = apply(entry, entry.to, monitor)
        }
        scheduleCompletion(animation)
    }

    func finishAllNow(on monitor: MonitorId? = nil, except windowIDs: Set<WindowId> = []) {
        precondition(Thread.isMainThread)
        for id in Array(current.keys) where monitor == nil || monitor == id {
            finish(on: id, except: windowIDs)
        }
        stopTickerIfIdle()
    }

    func finishOtherKinds(than kind: Kind, on monitor: MonitorId? = nil) {
        precondition(Thread.isMainThread)
        for (id, animation) in Array(current) where (monitor == nil || monitor == id) && animation.kind != kind {
            finish(on: id)
        }
        stopTickerIfIdle()
    }

    private func stopTickerIfIdle() {
        if current.isEmpty, running {
            running = false
            ticker.stop()
        }
    }

    var isTickerRunning: Bool { running }

    private func scheduleCompletion(_ animation: Animation) {
        DispatchQueue.main.async {
            animation.settled(animation.cancelled)
        }
    }

    static let stepInterval: CFTimeInterval = 0.001

    static func tickAllowed(now: CFTimeInterval, lastTickAt: CFTimeInterval?) -> Bool {
        guard let lastTickAt else { return true }
        return now - lastTickAt >= stepInterval
    }

    var lastTickAt: CFTimeInterval?

    private func apply(_ entry: Entry, _ frame: Box, _ monitor: MonitorId) -> Bool {
        if let draw = entry.draw {
            draw(frame)
            return true
        }
        return write(entry, frame, monitor)
    }

    private func advance(_ entry: inout Entry, to frame: Box, on monitor: MonitorId) -> Bool {
        if apply(entry, frame, monitor) {
            entry.consecutiveFailures = 0
            return true
        }
        entry.consecutiveFailures += 1
        guard entry.consecutiveFailures >= FailurePolicy.consecutiveFailureLimit else { return true }
        _ = apply(entry, entry.to, monitor)
        return false
    }

    func tick() {
        precondition(Thread.isMainThread)

        let now = self.now()
        guard Animator.tickAllowed(now: now, lastTickAt: lastTickAt) else { return }
        lastTickAt = now
        // The dictionary is read in place: the animations that end are removed after the pass,
        // so a tick copies nothing. Each entry's written frame is asked once a tick. (Dec 18)
        var ended: [(MonitorId, Animation)] = []
        for (monitor, animation) in current {
            guard current[monitor] === animation else { continue }
            animation.tickCount += 1
            if let prev = animation.lastStepAt {
                animation.maxStepGap = max(animation.maxStepGap, now - prev)
            }
            animation.lastStepAt = now
            switch animation.timing {
            case .curve:
                let progress = animation.duration > 0 ? (now - animation.startedAt) / animation.duration : 1
                let eased = animation.easing.value(min(max(progress, 0), 1))
                var writeIndex = 0
                for readIndex in 0..<animation.entries.count {
                    var entry = animation.entries[readIndex]
                    let camera = Interpolation.box(entry.from, entry.glideTo, eased)
                    let written = entry.written?(camera)
                    if progress >= 1 || written == nil && entry.written != nil {
                        _ = apply(entry, entry.to, animation.monitor)
                        continue
                    }
                    if advance(&entry, to: written ?? camera, on: animation.monitor) {
                        animation.entries[writeIndex] = entry
                        writeIndex += 1
                    }
                }
                if writeIndex < animation.entries.count {
                    animation.entries.removeLast(animation.entries.count - writeIndex)
                }
                if progress >= 1 {
                    ended.append((monitor, animation))
                }
            case .spring:
                let t = max(now - animation.startedAt, 0)
                let decay = exp(-Spring.omega * t)
                var writeIndex = 0
                for readIndex in 0..<animation.entries.count {
                    var entry = animation.entries[readIndex]
                    let omegaMinusV = Spring.omega - entry.velocity
                    let progress = 1 - decay * (1 + omegaMinusV * t)
                    let velocity = decay * (entry.velocity + Spring.omega * omegaMinusV * t)
                    if Spring.settled(progress: progress, velocity: velocity, travel: entry.travel) {
                        _ = apply(entry, entry.to, animation.monitor)
                        continue
                    }
                    let camera = Interpolation.box(entry.from, entry.glideTo, progress)
                    let written = entry.written?(camera)
                    if written == nil && entry.written != nil {
                        _ = apply(entry, entry.to, animation.monitor)
                        continue
                    }
                    if advance(&entry, to: written ?? camera, on: animation.monitor) {
                        animation.entries[writeIndex] = entry
                        writeIndex += 1
                    }
                }
                if writeIndex < animation.entries.count {
                    animation.entries.removeLast(animation.entries.count - writeIndex)
                }
                if animation.entries.isEmpty {
                    ended.append((monitor, animation))
                }
            }
        }
        for (monitor, animation) in ended where current[monitor] === animation {
            current[monitor] = nil
            if animation.tickCount > 0 {
                Trace.animatorSettled(
                    kind: "\(animation.kind)", monitor: monitor, ticks: animation.tickCount,
                    maxGap: animation.maxStepGap, startedAt: animation.startedAt, now: now
                )
            }
            scheduleCompletion(animation)
        }
        if current.isEmpty, running {
            running = false
            ticker.stop()
        }
    }
}

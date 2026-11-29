import AppKit
import Foundation
import OverflowKit
import QuartzCore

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

    init() {}

    func setHandler(_ handler: @escaping () -> Void) {
        target.handler = handler
    }

    func start() {
        guard link == nil, timer == nil else { return }
        if let screen = NSScreen.main {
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
    }
}

final class Animator {
    struct Entry {
        let id: WindowId
        let from: Box
        let to: Box
        var consecutiveFailures = 0

        init(_ entry: TransitionEntry) {
            id = entry.id
            from = entry.from
            to = entry.to
        }
    }

    enum Kind {
        case glide
        case workspaceSlide
    }

    final class Animation {
        let startedAt: CFAbsoluteTime
        let duration: Double
        let easing: BezierCurve
        let kind: Kind
        let monitor: MonitorId
        var entries: [Entry]
        let settled: (Bool) -> Void
        var cancelled = false

        init(
            duration: Double,
            easing: BezierCurve,
            entries: [Entry],
            kind: Kind,
            monitor: MonitorId,
            settled: @escaping (Bool) -> Void
        ) {
            startedAt = CFAbsoluteTimeGetCurrent()
            self.duration = duration
            self.easing = easing
            self.kind = kind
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
    let duration: Double
    var instant: Bool { duration <= 0 }
    private let apply: (Entry, Box, MonitorId) -> Bool
    private var running = false

    init(
        duration: Double,
        easing: BezierCurve,
        apply: @escaping (Entry, Box, MonitorId) -> Bool
    ) {
        self.duration = max(duration, 0)
        bezier = easing
        self.apply = apply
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
        settled: @escaping (Bool) -> Void = { _ in }
    ) {
        precondition(Thread.isMainThread)
        let carried = current[monitor]?.kind == kind ? Set(entries.map(\.id)) : []
        finish(on: monitor, except: carried)
        guard !entries.isEmpty, duration > 0 else {
            for entry in entries {
                _ = apply(entry, entry.to, monitor)
            }
            scheduleCompletion(Animation(
                duration: 0, easing: bezier, entries: entries, kind: kind, monitor: monitor, settled: settled))
            return
        }

        current[monitor] = Animation(
            duration: duration,
            easing: bezier,
            entries: entries,
            kind: kind,
            monitor: monitor,
            settled: settled
        )
        if !running {
            running = true
            ticker.start()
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
    }

    func finishOtherKinds(than kind: Kind, on monitor: MonitorId? = nil) {
        precondition(Thread.isMainThread)
        for (id, animation) in Array(current) where (monitor == nil || monitor == id) && animation.kind != kind {
            finish(on: id)
        }
    }

    private func scheduleCompletion(_ animation: Animation) {
        DispatchQueue.main.async {
            animation.settled(animation.cancelled)
        }
    }

    static let frameRateFloor: CFTimeInterval = 1.0 / 60.0

    static func tickAllowed(now: CFTimeInterval, lastTickAt: CFTimeInterval?) -> Bool {
        guard let lastTickAt else { return true }
        return now - lastTickAt >= frameRateFloor
    }

    var lastTickAt: CFTimeInterval?

    func tick() {
        precondition(Thread.isMainThread)

        let now = CFAbsoluteTimeGetCurrent()
        guard Animator.tickAllowed(now: now, lastTickAt: lastTickAt) else { return }
        lastTickAt = now
        for (monitor, animation) in Array(current) {
            guard current[monitor] === animation else { continue }
            let progress = animation.duration > 0 ? (now - animation.startedAt) / animation.duration : 1
            let finished = progress >= 1
            let eased = animation.easing.value(min(max(progress, 0), 1))
            var surviving: [Entry] = []
            for var entry in animation.entries {
                let frame = finished ? entry.to : Interpolation.box(entry.from, entry.to, eased)
                let ok = apply(entry, frame, animation.monitor)
                if finished { continue }
                if ok {
                    entry.consecutiveFailures = 0
                } else {
                    entry.consecutiveFailures += 1
                    if entry.consecutiveFailures >= FailurePolicy.consecutiveFailureLimit {
                        _ = apply(entry, entry.to, animation.monitor)
                        continue
                    }
                }
                surviving.append(entry)
            }
            animation.entries = surviving
            if finished, current[monitor] === animation {
                current[monitor] = nil
                scheduleCompletion(animation)
            }
        }
        if current.isEmpty, running {
            running = false
            ticker.stop()
        }
    }
}

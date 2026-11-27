import AppKit
import Foundation
import QuartzCore

final class DisplayTicker {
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

public final class Animator {
    public struct Entry {
        public let id: WindowId
        public let element: AXUIElement
        public let from: Box
        public let to: Box
        public let monitor: MonitorId?
        public var consecutiveFailures = 0

        public init(id: WindowId, element: AXUIElement, from: Box, to: Box, monitor: MonitorId? = nil) {
            self.id = id
            self.element = element
            self.from = from
            self.to = to
            self.monitor = monitor
        }
    }

    public enum Kind {
        case glide
        case workspaceSlide
    }

    public final class Animation {
        let startedAt: CFAbsoluteTime
        let duration: Double
        let easing: BezierCurve
        let kind: Kind
        let monitor: MonitorId
        let generation: PublicationGeneration?
        var entries: [Entry]
        var completion: (() -> Void)?
        var finished = false
        var cancelled = false

        init(
            duration: Double,
            easing: BezierCurve,
            entries: [Entry],
            kind: Kind,
            monitor: MonitorId = 0,
            generation: PublicationGeneration? = nil,
            completion: (() -> Void)? = nil
        ) {
            startedAt = CFAbsoluteTimeGetCurrent()
            self.duration = duration
            self.easing = easing
            self.kind = kind
            self.monitor = monitor
            self.entries = entries
            self.generation = generation
            self.completion = completion
        }
    }

    public enum FailurePolicy {
        public static let consecutiveFailureLimit = 3
    }

    private var current: [MonitorId: Animation] = [:]
    private let ticker: DisplayTicker
    private let bezier: BezierCurve
    private let duration: Double
    public var instant: Bool { duration <= 0 }
    private let apply: (Entry, Box) -> Bool
    private let onComplete: (Animation) -> Void
    private var running = false

    public init(
        duration: Double,
        easing: BezierCurve,
        apply: @escaping (Entry, Box) -> Bool,
        onComplete: @escaping (Animation) -> Void
    ) {
        self.duration = max(duration, 0)
        bezier = easing
        self.apply = apply
        self.onComplete = onComplete
        self.ticker = DisplayTicker()
        ticker.setHandler { [weak self] in
            self?.tick()
        }
    }

    deinit {
        ticker.stop()
    }

    private func startTicker() {
        ticker.start()
    }

    private func stopTicker() {
        ticker.stop()
    }

    public var hasActiveAnimations: Bool { !current.isEmpty }

    public func hasActiveAnimations(on monitor: MonitorId) -> Bool {
        current[monitor] != nil
    }

    public func animate(
        entries: [Entry],
        kind: Kind = .glide,
        generation: PublicationGeneration? = nil,
        on requestedMonitor: MonitorId? = nil,
        completion: (() -> Void)? = nil
    ) {
        precondition(Thread.isMainThread)
        let monitor = requestedMonitor ?? entries.first?.monitor ?? 0
        precondition(entries.allSatisfy { ($0.monitor ?? monitor) == monitor })
        let carried = current[monitor]?.kind == kind ? Set(entries.map(\.id)) : []
        finish(on: monitor, except: carried)
        guard !entries.isEmpty, duration > 0 else {
            for entry in entries {
                _ = apply(entry, entry.to)
            }
            completion?()
            if let generation {
                let settled = Animation(
                    duration: 0,
                    easing: bezier,
                    entries: entries,
                    kind: kind,
                    monitor: monitor,
                    generation: generation,
                    completion: nil
                )
                scheduleCompletion(settled)
            }
            return
        }

        current[monitor] = Animation(
            duration: duration,
            easing: bezier,
            entries: entries,
            kind: kind,
            monitor: monitor,
            generation: generation,
            completion: completion
        )
        if !running {
            running = true
            startTicker()
        }
    }

    private func finish(on monitor: MonitorId, except carried: Set<WindowId> = []) {
        guard let animation = current.removeValue(forKey: monitor) else { return }
        animation.cancelled = true
        for entry in animation.entries where !carried.contains(entry.id) {
            _ = apply(entry, entry.to)
        }
        scheduleCompletion(animation)
    }

    public func finishAllNow(on monitor: MonitorId? = nil, except windowIDs: Set<WindowId> = []) {
        precondition(Thread.isMainThread)
        for id in Array(current.keys) where monitor == nil || monitor == id {
            finish(on: id, except: windowIDs)
        }
    }

    public func finishForeignAnimations(kind: Kind, on monitor: MonitorId? = nil) {
        precondition(Thread.isMainThread)
        for (id, animation) in Array(current) where (monitor == nil || monitor == id) && animation.kind != kind {
            finish(on: id)
        }
    }

    private func scheduleCompletion(_ animation: Animation) {
        let handler = onComplete
        DispatchQueue.main.async {
            handler(animation)
        }
    }

    static let frameRateFloor: CFTimeInterval = 1.0 / 60.0

    static func tickAllowed(now: CFTimeInterval, lastTickAt: CFTimeInterval?) -> Bool {
        guard let lastTickAt else { return true }
        return now - lastTickAt >= frameRateFloor
    }

    internal var lastTickAt: CFTimeInterval?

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
                let ok = apply(entry, frame)
                if finished { continue }
                if ok {
                    entry.consecutiveFailures = 0
                } else {
                    entry.consecutiveFailures += 1
                    if entry.consecutiveFailures >= FailurePolicy.consecutiveFailureLimit {
                        _ = apply(entry, entry.to)
                        continue
                    }
                }
                surviving.append(entry)
            }
            animation.entries = surviving
            if finished, current[monitor] === animation {
                animation.finished = true
                current[monitor] = nil
                scheduleCompletion(animation)
            }
        }
        if current.isEmpty, running {
            running = false
            stopTicker()
        }
    }
}

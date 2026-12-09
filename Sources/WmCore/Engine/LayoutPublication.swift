import Foundation

typealias PublicationGeneration = UInt64

enum CompletionAction: Equatable {
    case ignore
    case commit
    case fallback
}

final class LayoutGenerationSequence {
    private var nextGeneration: PublicationGeneration = 1

    public init() {}

    public func issue() -> PublicationGeneration {
        let generation = nextGeneration
        nextGeneration += 1
        return generation
    }
}

enum TransitionKind: String {
    case glide
    case slide
    case cover
}

/// Why a transition operation ended. The reason decides the kernel's handling after the
/// terminal step: an expired operation lands its layout because nobody else will, a
/// superseded one has no handling at all because its successor owns the frames, a stopped or
/// cancelled one lands the layout where the provider would have left it.
enum TransitionTermination {
    case completed
    case cancelled
    case superseded
    case expired
}

/// A transition the kernel holds: what the provider gets as its `TransitionOperation`. The
/// kernel ends it with `end()`; from then on the kernel refuses every frame asked of it.
final class HeldTransition: TransitionOperation {
    let id: UInt64
    let monitor: MonitorId
    private let lock = NSLock()
    private var live = true
    private let writes: Writes

    /// What the kernel writes for the provider. Each call checks `isLive` itself: the
    /// lanes ask again when a queued motion frame is about to be written.
    struct Writes {
        let apply: (HeldTransition, WindowId, Box, Bool) -> Void
        let dispatch: (HeldTransition, WindowId, Box, Bool) -> Bool
        let raise: (HeldTransition, [WindowId]) -> Void
    }

    init(id: UInt64, monitor: MonitorId, writes: Writes) {
        self.id = id
        self.monitor = monitor
        self.writes = writes
    }

    var isLive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return live
    }

    func applyFrame(_ window: WindowId, _ frame: Box, forceSize: Bool) {
        writes.apply(self, window, frame, forceSize)
    }

    func dispatchFrame(_ window: WindowId, _ frame: Box, forceSize: Bool) -> Bool {
        writes.dispatch(self, window, frame, forceSize)
    }

    func raise(_ windows: [WindowId]) {
        writes.raise(self, windows)
    }

    /// The kernel's terminal step: no frame of the transition is written after it.
    func end() {
        lock.lock()
        live = false
        lock.unlock()
    }
}

/// The registry of the transition operations: one live per monitor, each named by a
/// generation that is issued once and never reused.
final class LayoutPublicationCoordinator {
    /// The deadline of every operation. The longest supported motion settles in well under a
    /// second: a critically damped spring of stiffness 800 rests in about 0.4 s over a 5K
    /// travel, and a slide or a cover takes its configured duration, at most 100 ms, twice.
    /// Two seconds therefore means the provider stopped cooperating. The deadline is
    /// logical: it holds while the executor runs and says nothing about a main thread that
    /// does not.
    static let transitionDeadline: TimeInterval = 2.0

    /// What the kernel keeps about a live operation. The provider only sees `operation`.
    struct Registration {
        let operation: HeldTransition
        let kind: TransitionKind
        let startedAt: TimeInterval
        let expiresAt: TimeInterval
        /// The kernel's handling of the operation's end, by reason.
        let onEnd: (TransitionTermination) -> Void
    }

    private let sequence: LayoutGenerationSequence
    private var registrations: [PublicationGeneration: Registration] = [:]

    init(sequence: LayoutGenerationSequence) {
        self.sequence = sequence
    }

    /// Registers an operation on `monitor`, due at `now + deadline`, and ends the monitor's
    /// live one as superseded, which it returns, or nil when there was none.
    func begin(
        kind: TransitionKind,
        on monitor: MonitorId,
        now: TimeInterval,
        deadline: TimeInterval = LayoutPublicationCoordinator.transitionDeadline,
        writes: HeldTransition.Writes,
        onEnd: @escaping (TransitionTermination) -> Void
    ) -> (registration: Registration, superseded: Registration?) {
        let superseded = live(on: monitor).first
        if let superseded { _ = terminate(superseded.operation, .superseded) }
        let id = sequence.issue()
        let registration = Registration(
            operation: HeldTransition(id: id, monitor: monitor, writes: writes),
            kind: kind,
            startedAt: now,
            expiresAt: now + deadline,
            onEnd: onEnd
        )
        registrations[id] = registration
        return (registration, superseded)
    }

    /// Steps one to three of the terminal sequence for `operation` with `termination`, in
    /// one serialization boundary: an operation that is not live is left alone (one); the
    /// registry lets go of it (two); its side effects are revoked, so no frame of it is
    /// written from here on (three). Returns its registration, whose kernel handling is
    /// still due, or nil when the operation was not live.
    func terminate(_ operation: any TransitionOperation, _ termination: TransitionTermination) -> Registration? {
        guard let registration = registrations[operation.id], registration.operation === operation else { return nil }
        registrations[operation.id] = nil
        registration.operation.end()
        return registration
    }

    /// The live registrations of a monitor (nil: every monitor), oldest first.
    func live(on monitor: MonitorId?) -> [Registration] {
        registrations.values
            .filter { monitor == nil || $0.operation.monitor == monitor }
            .sorted { $0.operation.id < $1.operation.id }
    }

    func registration(for operation: any TransitionOperation) -> Registration? {
        registrations[operation.id].flatMap { $0.operation === operation ? $0 : nil }
    }

    /// The live operation that expires first.
    func nextDeadline() -> Registration? {
        registrations.values.min { $0.expiresAt < $1.expiresAt }
    }
}

/// One-shot timers for the engine's deadlines. The daemon arms them on the main run loop; a
/// test records them and fires them by hand, so no test waits for time to pass.
struct DeadlineScheduler {
    var schedule: (TimeInterval, @escaping () -> Void) -> AnyObject
    var cancel: (AnyObject) -> Void

    init(schedule: @escaping (TimeInterval, @escaping () -> Void) -> AnyObject, cancel: @escaping (AnyObject) -> Void) {
        self.schedule = schedule
        self.cancel = cancel
    }

    static let mainLoop = DeadlineScheduler(
        schedule: { delay, fire in Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in fire() } },
        cancel: { ($0 as? Timer)?.invalidate() }
    )

    /// Arms nothing: for a test that ends every operation itself.
    static let never = DeadlineScheduler(schedule: { _, _ in NSNull() }, cancel: { _ in })
}

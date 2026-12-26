import Foundation
import WmCore

package typealias PublicationGeneration = UInt64

package enum CompletionAction: Equatable {
    case ignore
    case commit
    case fallback
}

package final class LayoutGenerationSequence {
    private var nextGeneration: PublicationGeneration = 1

    public init() {}

    public func issue() -> PublicationGeneration {
        let generation = nextGeneration
        nextGeneration += 1
        return generation
    }
}

package enum TransitionKind: String {
    case glide
    case slide
    case cover
}

/// Why a transition operation ended. The reason decides the kernel's handling after the
/// terminal step: an expired operation lands its layout because nobody else will, a
/// superseded one has no handling at all because its successor owns the frames, a stopped or
/// cancelled one lands the layout where the provider would have left it.
package enum TransitionTermination {
    case completed
    case cancelled
    case superseded
    case expired
}

/// A transition the kernel holds: what the provider gets as its `TransitionOperation`. The
/// kernel ends it with `end()`; from then on the kernel refuses every frame asked of it.
package final class HeldTransition: TransitionOperation {
    package let id: UInt64
    package let monitor: MonitorId
    private let lock = UnfairLock()
    private var live = true
    private let writes: Writes

    /// What the kernel writes for the provider. Each call checks `isLive` itself: the
    /// lanes ask again when a queued motion frame is about to be written.
    package struct Writes {
        let apply: (HeldTransition, WindowId, Box, Bool) -> Void
        let dispatch: (HeldTransition, WindowId, Box, Bool) -> Bool
        let raise: (HeldTransition, [WindowId]) -> Void

        package init(
            apply: @escaping (HeldTransition, WindowId, Box, Bool) -> Void,
            dispatch: @escaping (HeldTransition, WindowId, Box, Bool) -> Bool,
            raise: @escaping (HeldTransition, [WindowId]) -> Void
        ) {
            self.apply = apply
            self.dispatch = dispatch
            self.raise = raise
        }

    }

    init(id: UInt64, monitor: MonitorId, writes: Writes) {
        self.id = id
        self.monitor = monitor
        self.writes = writes
    }

    package var isLive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return live
    }

    package func applyFrame(_ window: WindowId, _ frame: Box, forceSize: Bool) {
        writes.apply(self, window, frame, forceSize)
    }

    package func dispatchFrame(_ window: WindowId, _ frame: Box, forceSize: Bool) -> Bool {
        writes.dispatch(self, window, frame, forceSize)
    }

    package func raise(_ windows: [WindowId]) {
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
package final class LayoutPublicationCoordinator {
    /// The deadline of every operation. The longest supported motion settles in well under a
    /// second: a critically damped spring of stiffness 800 rests in about 0.4 s over a 5K
    /// travel, and a slide or a cover takes its configured duration, at most 100 ms, twice.
    /// Two seconds therefore means the provider stopped cooperating. The deadline is
    /// logical: it holds while the executor runs and says nothing about a main thread that
    /// does not.
    package static let transitionDeadline: TimeInterval = 2.0

    /// What the kernel keeps about a live operation. The provider only sees `operation`.
    package struct Registration {
        package let operation: HeldTransition
        let kind: TransitionKind
        let startedAt: TimeInterval
        package let expiresAt: TimeInterval
        /// The kernel's handling of the operation's end, by reason.
        package let onEnd: (TransitionTermination) -> Void
    }

    private let sequence: LayoutGenerationSequence
    private var registrations: [PublicationGeneration: Registration] = [:]

    package init(sequence: LayoutGenerationSequence) {
        self.sequence = sequence
    }

    /// Registers an operation on `monitor`, due at `now + deadline`, and ends the monitor's
    /// live one as superseded, which it returns, or nil when there was none.
    package func begin(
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
    package func terminate(_ operation: any TransitionOperation, _ termination: TransitionTermination) -> Registration? {
        guard let registration = registrations[operation.id], registration.operation === operation else { return nil }
        registrations[operation.id] = nil
        registration.operation.end()
        return registration
    }

    /// Whether any operation is live on `monitor` (nil: every monitor), without allocating.
    package func hasLive(on monitor: MonitorId?) -> Bool {
        guard !registrations.isEmpty else { return false }
        guard let monitor else { return true }
        return registrations.values.contains { $0.operation.monitor == monitor }
    }

    /// The live registrations of a monitor (nil: every monitor), oldest first.
    package func live(on monitor: MonitorId?) -> [Registration] {
        guard !registrations.isEmpty else { return [] }
        return registrations.values
            .filter { monitor == nil || $0.operation.monitor == monitor }
            .sorted { $0.operation.id < $1.operation.id }
    }

    func registration(for operation: any TransitionOperation) -> Registration? {
        registrations[operation.id].flatMap { $0.operation === operation ? $0 : nil }
    }

    /// The live operation that expires first.
    package func nextDeadline() -> Registration? {
        registrations.values.min { $0.expiresAt < $1.expiresAt }
    }
}

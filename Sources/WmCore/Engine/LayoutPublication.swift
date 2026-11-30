import Foundation

typealias PublicationGeneration = UInt64

enum PublicationOutcome {
    case committed
    case cancelled
    case rejected
}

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

final class LayoutPublicationCoordinator {
    private let sequence: LayoutGenerationSequence
    private var latestGeneration: [MonitorId: PublicationGeneration] = [:]
    private var pending: [PublicationGeneration: MonitorId] = [:]

    public init(sequence: LayoutGenerationSequence) {
        self.sequence = sequence
    }

    public func begin(on monitor: MonitorId = 0) -> PublicationGeneration {
        let generation = sequence.issue()
        pending[generation] = monitor
        latestGeneration[monitor] = generation
        return generation
    }

    public func complete(
        _ generation: PublicationGeneration,
        _ outcome: PublicationOutcome
    ) -> CompletionAction {
        guard let monitor = pending.removeValue(forKey: generation),
            latestGeneration[monitor] == generation
        else { return .ignore }
        latestGeneration[monitor] = nil
        return outcome == .committed ? .commit : .fallback
    }

    public func reset(on monitor: MonitorId? = nil) {
        if let monitor {
            latestGeneration[monitor] = nil
            pending = pending.filter { $0.value != monitor }
        } else {
            latestGeneration.removeAll()
            pending.removeAll()
        }
    }

    public func latest(on monitor: MonitorId = 0) -> PublicationGeneration? {
        latestGeneration[monitor]
    }
}

import WmCore

extension Engine {
    public enum MutationOutcome: Equatable {
        case applied
        case unchanged
        case refusedSuspended(MonitorId)

        public var didApply: Bool { self == .applied }
    }

    func commandOutcome(_ refusal: PublicationRefusal) -> MutationOutcome {
        switch refusal {
        case .displaySuspended(let monitor): return .refusedSuspended(monitor)
        case .foreignSpace, .hibernated, .notInContextSpace: return .unchanged
        }
    }
}

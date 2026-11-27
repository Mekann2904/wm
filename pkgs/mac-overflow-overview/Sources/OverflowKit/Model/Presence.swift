import Foundation

public enum PresencePolicy {
    public struct Verdict: Equatable {
        public let allowsRemoval: Bool
        public let streak: Int

        public init(allowsRemoval: Bool, streak: Int) {
            self.allowsRemoval = allowsRemoval
            self.streak = streak
        }
    }

    public static func verdict(
        missing: Int,
        total: Int,
        sessionUnavailable: Bool,
        streak: Int
    ) -> Verdict {
        if missing <= 0 { return Verdict(allowsRemoval: true, streak: 0) }
        if sessionUnavailable { return Verdict(allowsRemoval: false, streak: streak) }
        let massVanishing = missing > total / 2 && total >= 2
        if !massVanishing { return Verdict(allowsRemoval: true, streak: 0) }
        let next = streak + 1
        return next > 3
            ? Verdict(allowsRemoval: true, streak: 0)
            : Verdict(allowsRemoval: false, streak: next)
    }
}

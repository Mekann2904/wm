import Foundation

package enum InteractionLatencyPolicy {
    package static let endToEndSeconds: CFTimeInterval = 0.1

    package static let schedulerSlackSeconds: CFTimeInterval = 0.01
    package static let inputBatchInterval: CFTimeInterval = 0.02

    package static let axMessagingTimeoutSeconds: Float = 0.02
    package static let axCallTimeoutFloorSeconds: Float = 0.008
    package static let framePublicationBudgetSeconds: CFTimeInterval = 0.025

    package static let panTrailingDelay: CFTimeInterval =
        endToEndSeconds - inputBatchInterval
        - framePublicationBudgetSeconds - schedulerSlackSeconds
    package static let panProgressInterval = panTrailingDelay
    package static let maximumAnimationDurationMs: Double = 100
    static let interactionRetryDelay: CFTimeInterval = 0.02
    static let recoveryRetryDelay: CFTimeInterval = 0.1
    static let interactionRetryLimit = 3
    static let hardRetryLimit = 9

    static let launchProbeInterval: CFTimeInterval = 0.02
    package static let launchProbeLimit = 38
    private static let launchRearmAttempts: Set<Int> = [0, 7, 17, 27]

    package static let frameVerificationDelay: CFTimeInterval = 0.05
    package static let frameVerificationRewrites = 2
    package static let frameSettleLimit: CFTimeInterval = 0.6
    static let externalReassertDelay: CFTimeInterval = 0.15

    package static func launchProbeDelay(afterAttempt attempt: Int) -> CFTimeInterval? {
        attempt < launchProbeLimit ? launchProbeInterval : nil
    }

    package static func shouldRearmLaunchObserver(attempt: Int) -> Bool {
        launchRearmAttempts.contains(attempt)
    }

    package static func warmupRetryDelay(afterAttempt attempt: Int) -> CFTimeInterval? {
        switch attempt {
        case 0: return 0.02
        case 1: return 0.04
        case 2: return 0.05
        default: return nil
        }
    }

    package static func destroyRecheckDelay(afterAttempt attempt: Int) -> CFTimeInterval? {
        switch attempt {
        case 0: return 0.008
        case 1: return 0.016
        case 2: return 0.032
        case 3: return 0.064
        case 4: return 0.128
        default: return nil
        }
    }

    package static func frameCallTimeout(callCount: Int) -> Float {
        guard callCount > 0 else { return axMessagingTimeoutSeconds }
        return min(
            axMessagingTimeoutSeconds,
            max(
                axCallTimeoutFloorSeconds,
                Float(framePublicationBudgetSeconds) / Float(callCount)
            )
        )
    }

    package static func frameRetryDelay(count: Int) -> CFTimeInterval? {
        if count <= interactionRetryLimit { return interactionRetryDelay }
        if count <= hardRetryLimit { return recoveryRetryDelay }
        return nil
    }
}

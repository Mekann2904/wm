import Foundation

/// One-shot timers for the engine's deadlines. The daemon arms them on the main run loop; a
/// test records them and fires them by hand, so no test waits for time to pass.
public struct DeadlineScheduler {
    public var schedule: (TimeInterval, @escaping () -> Void) -> AnyObject
    public var cancel: (AnyObject) -> Void

    public init(schedule: @escaping (TimeInterval, @escaping () -> Void) -> AnyObject, cancel: @escaping (AnyObject) -> Void) {
        self.schedule = schedule
        self.cancel = cancel
    }

    /// Arms on the main run loop.
    public static let mainLoop = DeadlineScheduler(
        schedule: { delay, fire in Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { _ in fire() } },
        cancel: { ($0 as? Timer)?.invalidate() }
    )

    /// Arms nothing: for a test that ends every operation itself.
    public static let never = DeadlineScheduler(schedule: { _, _ in NSNull() }, cancel: { _ in })
}

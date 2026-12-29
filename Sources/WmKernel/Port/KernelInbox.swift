import Foundation
import WmCore

/// What the machine tells the kernel: a window notification, a confirmed window close, an
/// application's start or end, a session transition, or a change of Space or display. Delivered
/// on the main queue through `KernelInbox.tell(_:)`.
package enum PlatformEvent {
    case created(WindowId, draft: NewWindowDraft?)
    /// The destroy probe confirmed that the window left the window server (not a raw notification).
    case windowGone(WindowId)
    /// Confirmed by `probeDestroy` on a background queue with the window server's observed owner
    /// pid (nil when absent), avoiding a redundant synchronous window-server query on main.
    case windowGoneVerified(WindowId, listedOwnerPID: pid_t?)
    case focused(WindowId, pid_t)
    case moved(WindowId)
    case resized(WindowId)
    case focusedAppChanged(pid_t)
    case minimized(WindowId)
    case deminiaturized(WindowId)
    case titleChanged(WindowId)
    case mainChanged(WindowId, pid_t)
    case appActivated(pid_t)
    case appDeactivated(pid_t)
    case appHidden(pid_t)
    case appShown(pid_t)
    case applicationLaunched(pid_t)
    case applicationTerminated(pid_t)
    case willSleep
    case didWake
    case screensDidSleep
    case screensDidWake
    case willPowerOff
    case sessionDidBecomeActive
    case sessionDidResignActive
    case activeSpaceDidChange
    case screensDidChange
}

/// The kernel's intake: what the machine tells it, and the one synchronous question the machine
/// asks while translating a frame notification. `Engine` is the inbox.
package protocol KernelInbox: AnyObject {
    /// Deliver one event on the main queue.
    func tell(_ event: PlatformEvent)

    /// Whether a frame change on `id` is the kernel's own recent write. Called synchronously on
    /// the machine's notification thread; implementations guard shared echo state.
    func isWriteEcho(_ id: WindowId) -> Bool
}

/// What the kernel asks of the machine's window and session observer.
package protocol WindowWatch: AnyObject {
    /// The kernel that hears every event this watch emits. Weak on the machine side.
    var inbox: (any KernelInbox)? { get set }

    /// Attach system-wide, launch, session, Space and display observation.
    func start()

    /// Detach observation, cancel pending destroy probes and release the inbox.
    func stop()

    /// Ensure notifications are registered for `pid` and its `windowIDs`.
    func observeApplication(_ pid: pid_t, windowIDs: [WindowId])

    /// Re-register application notifications for `pid` during launch probing.
    func rearmApp(pid: pid_t)

    /// Drop registration and pending probe state for `id`.
    func forget(window id: WindowId)

    /// What the watch has registered with the machine at this read: its system-wide observer, one
    /// observer per application, the launch, session and application notifications and the pending
    /// destroy probes. The count rises as applications are observed and reads zero after `stop`.
    var registrationCount: Int { get }

    /// Whether a periodic reconcile sweep still has unsettled notification registrations or dead
    /// application reaping due at `now`. Defaults to `true` for test doubles.
    func needsObservationSweep(at now: CFAbsoluteTime) -> Bool
}

extension WindowWatch {
    package func needsObservationSweep(at now: CFAbsoluteTime) -> Bool { true }
}

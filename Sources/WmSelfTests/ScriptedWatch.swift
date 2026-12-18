import Foundation
import WmCore
import WmKernel

/// The machine's event observer as a suite writes it: every ask `WindowWatch` takes is recorded,
/// and events reach the kernel synchronously through `deliver(_:)`.
package final class ScriptedWatch: WindowWatch {
    package weak var inbox: (any KernelInbox)?
    package private(set) var starts = 0
    package private(set) var stops = 0
    package private(set) var observed: [(pid: pid_t, windowIDs: [WindowId])] = []
    package private(set) var rearms: [pid_t] = []
    package private(set) var forgotten: [WindowId] = []
    package private(set) var echoesAsked = 0
    package private(set) var observedPids: Set<pid_t> = []
    package private(set) var prunes = 0

    /// The union of window ids asked per application: state, not a call count.
    package var observedWindows: [pid_t: Set<WindowId>] {
        observed.reduce(into: [:]) { $0[$1.pid, default: []].formUnion($1.windowIDs) }
    }

    package init() {}

    package func start() { starts += 1 }

    package func stop() {
        stops += 1
        inbox = nil
    }

    package func observeApplication(_ pid: pid_t, windowIDs: [WindowId]) {
        observed.append((pid: pid, windowIDs: windowIDs))
        observedPids.insert(pid)
    }

    /// While started: the system-wide observer and one per application asked so far.
    package var registrationCount: Int { starts > stops ? 1 + observedPids.count : 0 }

    package func pruneDeadApplications() { prunes += 1 }

    package func rearmApp(pid: pid_t) { rearms.append(pid) }

    package func forget(window id: WindowId) { forgotten.append(id) }

    /// Feed one event into the kernel's inbox immediately.
    package func deliver(_ event: PlatformEvent) {
        inbox?.tell(event)
    }

    /// Ask the kernel whether a frame change on `id` is its own echo, and count the ask.
    package func askEcho(_ id: WindowId) -> Bool {
        echoesAsked += 1
        return inbox?.isWriteEcho(id) ?? false
    }
}

extension SelfTest {
    /// The scripted watch of a kit-built engine; asking on a machine-backed engine is a trap.
    package static func scriptedWatch(of engine: Engine) -> ScriptedWatch {
        guard let watch = engine.ports.watch as? ScriptedWatch else {
            preconditionFailure("only a kit-built engine's watch answers from tables")
        }
        return watch
    }
}

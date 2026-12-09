import Foundation
import WmCore

/// A second user of the kernel's drop reports, on the public API alone: it keeps what the
/// kernel reports and draws nothing.
public final class FixtureDropFeedback {
    public private(set) var reports: [DropTarget?] = []

    public init() {}

    /// Asks the host for the reports, the way a plugin does in `start`.
    public func observe(_ host: any PluginHost) {
        host.observeDropTargets { [weak self] target in self?.reports.append(target) }
    }

    /// The targets reported so far, without the clears.
    public var targets: [DropTarget] { reports.compactMap { $0 } }

    /// The last report, nil when it cleared the target or nothing was reported.
    public var last: DropTarget? { reports.last ?? nil }
}

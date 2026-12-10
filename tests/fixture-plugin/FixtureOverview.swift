import Foundation
import WmCore

/// A replacement overview on the public API alone: it claims the role, records every ask the
/// kernel makes, answers `isOpen` from its own state and draws nothing. What it reads of the
/// kernel it reads through the source the claim answered.
public final class FixtureOverview: OverviewPresenting {
    public struct Asks: Equatable {
        public var refreshes = 0
        public var closes: [Bool] = []
        public var contextChanges: [MonitorId] = []
        public var workspaceChanges: [MonitorId] = []
        public var frames: [WindowId] = []
        public var refusals = 0

        public init() {}
    }

    public private(set) var asks = Asks()
    public private(set) var isOpen = false
    public private(set) var openedAt: CFAbsoluteTime?
    public let lastReveal: OverviewReveal? = nil
    public private(set) var source: (any OverviewSource)?

    public init() {}

    /// Claims the role through the host a plugin gets; false when another feature holds the
    /// overview, and then there is no source to read.
    @discardableResult public func claim(_ host: any PluginHost) -> Bool {
        guard let source = host.claim(overview: self) else { return false }
        self.source = source
        return true
    }

    /// Asks the kernel to open its overview state for the monitor and remembers the time; the
    /// kernel's `setOverview` is the only thing an open does here.
    public func open() {
        guard let source, !isOpen else { return }
        source.setOverview(open: true, monitorID: nil)
        isOpen = true
        openedAt = CFAbsoluteTimeGetCurrent()
    }

    /// The cards of the monitor's workspaces and the area they are laid out in, as the
    /// kernel's snapshot gives them; nil without a source.
    public func cards(on monitor: MonitorId) -> (workspaces: Int, active: Int, area: Box)? {
        guard let source, let snapshot = source.overviewWorkspaces(monitorID: monitor) else { return nil }
        return (snapshot.workspaces.count, snapshot.workspaces.firstIndex { $0.active } ?? -1, source.tilingArea(for: snapshot.monitor))
    }

    public struct OverviewReads: Equatable {
        public var activeID: Int
        public var floats: [WindowId]
        public var first: [[WindowId]]
        public var second: [[WindowId]]

        public init(activeID: Int, floats: [WindowId], first: [[WindowId]], second: [[WindowId]]) {
            self.activeID = activeID
            self.floats = floats
            self.first = first
            self.second = second
        }
    }

    /// What the source says of the display: the active workspace's id and floats, and the
    /// columns of its first two workspaces; nil without a source.
    public func reads(_ monitor: MonitorId) -> OverviewReads? {
        guard let source, let active = source.activeWorkspace(on: monitor),
              let first = source.workspaceState(monitor: monitor, index: 0),
              let second = source.workspaceState(monitor: monitor, index: 1)
        else { return nil }
        return OverviewReads(
            activeID: active.id, floats: active.floating.keys.sorted(),
            first: first.columns, second: second.columns
        )
    }

    public func close(immediate: Bool) {
        asks.closes.append(immediate)
        guard isOpen else { return }
        isOpen = false
        source?.setOverview(open: false, monitorID: nil)
    }

    public func refresh() {
        asks.refreshes += 1
    }

    public func contextWillChange(on monitor: MonitorId) {
        asks.contextChanges.append(monitor)
    }

    public func workspaceChanged(monitorID: MonitorId) {
        asks.workspaceChanges.append(monitorID)
    }

    public func captureFrameArrived(id: WindowId) {
        asks.frames.append(id)
    }

    public func captureImageRefused() {
        asks.refusals += 1
    }
}

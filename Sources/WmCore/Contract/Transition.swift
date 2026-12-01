import CoreGraphics
import Foundation

public struct TransitionEntry {
    public let id: WindowId
    public let from: Box
    public let to: Box

    public init(id: WindowId, from: Box, to: Box) {
        self.id = id
        self.from = from
        self.to = to
    }
}

/// An entering window the plugin wants landed beneath the windows that still
/// cover its target: `approach` is written first (the target position at the
/// parked size, anchored on the edge that faces the neighbour), then `target`.
public struct RevealRequest: Equatable {
    public let id: WindowId
    public let approach: Box
    public let target: Box
    public let covers: [WindowId]
    public init(id: WindowId, approach: Box, target: Box, covers: [WindowId]) {
        self.id = id
        self.approach = approach
        self.target = target
        self.covers = covers
    }
}

/// One relayout of a monitor's active workspace, as the engine resolved it.
/// `targets` are the tiled frames, `snap` the windows that must land at once
/// before the rest glide, `direction` the way the content moves (+1 to the
/// left, -1 to the right, from the viewport's change; 0 when unknown),
/// `area` the tiling area and `dockOnRight` whether the side panel reserves
/// the right edge. `settled` runs once, with `true` when the motion was cut
/// short.
public struct TransitionPublication {
    public let monitor: MonitorInfo
    public let targets: [WindowId: Box]
    public let snap: Set<WindowId>
    public let direction: Int
    public let area: Box
    public let dockOnRight: Bool
    public let otherMonitors: [Box]
    public let settled: (_ cancelled: Bool) -> Void

    public init(
        monitor: MonitorInfo,
        targets: [WindowId: Box],
        snap: Set<WindowId>,
        direction: Int,
        area: Box,
        dockOnRight: Bool,
        otherMonitors: [Box] = [],
        settled: @escaping (_ cancelled: Bool) -> Void
    ) {
        self.monitor = monitor
        self.targets = targets
        self.snap = snap
        self.direction = direction
        self.area = area
        self.dockOnRight = dockOnRight
        self.otherMonitors = otherMonitors
        self.settled = settled
    }
}

/// The port a transition plugin claims: it moves the frames the engine
/// publishes and covers a workspace switch, while the engine owns the
/// publication generations, the settle and the parking that follow. Without
/// a claim every publication is instant and nothing is ever in flight.
public protocol TransitionExtension: AnyObject {
    /// Whether every motion lands at once.
    var instant: Bool { get }

    /// Whether a glide or a slide is moving; nil asks for every monitor.
    func inFlight(on monitor: MonitorId?) -> Bool
    /// Whether a cover of snapshots stands on a monitor; nil asks for every monitor.
    func coverActive(on monitor: MonitorId?) -> Bool

    /// Presents a relayout: the windows in `snap` land at once, the others
    /// glide from their last applied frame to their target.
    func publish(_ publication: TransitionPublication)
    /// Moves `entries` as one workspace slide on `monitor`; `settled` runs
    /// once the slide lands or is cut short.
    func slide(_ entries: [TransitionEntry], on monitor: MonitorId, settled: @escaping (_ cancelled: Bool) -> Void)
    /// Covers `monitor` with snapshots of `entries` moving from `from` to
    /// `to` over `viewport`; false when there is no cover and the switch
    /// proceeds on the real frames alone. `reveal` writes the real frames
    /// under the cover, `settled` runs once the cover is gone.
    func cover(
        monitor: MonitorInfo,
        viewport: Box,
        entries: [TransitionEntry],
        reveal: @escaping () -> Void,
        settled: @escaping () -> Void
    ) -> Bool
    /// Lands every glide on `monitor` now, before a slide begins from the
    /// frames they land on.
    func finishGlides(on monitor: MonitorId)
    /// Lands the cover on `monitor` now.
    func landCover(on monitor: MonitorId)
    /// Ends everything in flight on `monitor` (nil: every monitor), cut short;
    /// the windows in `except` are left where they are.
    func cancel(on monitor: MonitorId?, except windows: Set<WindowId>)
    /// The display set changed: the monitors in `keeping` remain, the
    /// monitors in `prewarm` are new or moved and want their cover ready.
    func displaysChanged(keeping monitors: Set<MonitorId>, prewarm monitors: [MonitorInfo])
    /// Captures `windows` ahead of the switch that will need them.
    func prewarmSnapshots(of windows: [WindowId])
    /// The snapshot the port holds for `window`, if any.
    func snapshot(of window: WindowId) -> CGImage?
}

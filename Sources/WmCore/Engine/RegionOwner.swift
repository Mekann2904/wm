import Foundation

/// What the layout needs to know about the reserved region: a value the owner answers, never
/// state the kernel keeps. The side panel's dock is the build's reserved region.
struct RegionReservation: Equatable {
    /// The display the region is docked on.
    let monitor: MonitorId
    /// The docked width, before the gap the layout leaves beside it.
    let width: Double
    /// The dock stands open, with or without a window in it.
    let open: Bool
    /// The tiling area gives the region its width now: open, not maximized, and holding a window
    /// or waiting for one.
    let reserves: Bool
    /// Maximized covers the tiling area instead of reserving it.
    let maximized: Bool
    /// The slot's window, docked or parked.
    let selected: WindowId?
    /// The window shown in the region: the selected one while the dock is open.
    var shown: WindowId? { open ? selected : nil }
}

/// What `status` reports of the region; nil when the build configures none.
struct RegionStatus {
    var open: Bool
    var selected: WindowId?
    var width: Double
    var reservedWidth: Double
    var maximized: Bool
}

/// What a fill of the region asks: the cover of the tiling area, set or toggled.
enum RegionFill {
    case on
    case off
    case toggle
}

/// The region's owner. Answers are pure and synchronous values; the kernel asks during its own
/// passes and keeps nothing of the region but the value it was handed. The two writes are the
/// routes other plugins use through the host.
protocol RegionOwner: AnyObject {
    /// The display the region is docked on or will be; nil when the owner has none.
    var regionMonitor: MonitorId? { get }
    /// The region as the layout composes it; nil while the owner keeps no state.
    var regionReservation: RegionReservation? { get }
    /// The region's own windows, docked or parked.
    var regionWindows: Set<WindowId> { get }
    /// The windows the owner is still deciding on.
    var regionHeldWindows: Set<WindowId> { get }

    /// What `status` reports; nil when the build configures no region.
    var regionStatus: RegionStatus? { get }
    /// Changes whenever a hover over the region could resolve to another window.
    var regionFocusKey: AnyHashable { get }
    /// Whether `id` is one of the region's own windows.
    func regionWindow(_ id: WindowId) -> Bool
    /// Whether `id` belongs to the region or to a plugin's floating claim: the windows the
    /// kernel's placement, recovery and adoption leave alone.
    func regionOwned(_ id: WindowId) -> Bool
    /// Whether the owner is still deciding on `id`; the kernel holds it out of the layout until
    /// the answer comes.
    func regionHolds(_ id: WindowId) -> Bool
    /// Whether `point` lies over the shown window or its frame.
    func regionContains(_ point: Point) -> Bool
    /// The window a hover over the region resolves to, when there is one.
    func regionHoverTarget(at point: Point) -> WindowId?
    /// Fills the region on `monitor`, when the region is docked there.
    func setRegionFill(_ fill: RegionFill, on monitor: MonitorId)
    /// Closes the region on `monitor`, when the region is docked there.
    func dismissRegion(on monitor: MonitorId)
}

extension Engine {
    /// The region's owner: the kernel's own panel until a plugin's claim replaces it.
    var region: any RegionOwner { self }
}

extension Engine: RegionOwner {
    var regionMonitor: MonitorId? { panelMonitor()?.id }

    var regionReservation: RegionReservation? {
        guard let panel, let monitor = panelMonitor() else { return nil }
        return RegionReservation(
            monitor: monitor.id,
            width: panelWidth(for: monitor),
            open: panel.open,
            reserves: panelReservesWidth(on: monitor),
            maximized: panelMaximized,
            selected: panel.windows[panel.selected]
        )
    }

    var regionStatus: RegionStatus? {
        guard panelEnabled, let monitor = panelMonitor() else { return nil }
        return RegionStatus(
            open: panel?.open ?? false,
            selected: panelSelectedWindow(),
            width: panelWidth(for: monitor),
            reservedWidth: panelReservedWidth(for: monitor),
            maximized: panelMaximized
        )
    }

    var regionFocusKey: AnyHashable {
        PanelFocusKey(
            open: panel?.open ?? false,
            selected: panelSelectedWindow(),
            maximized: panelMaximized,
            launchPending: panelLaunchPending,
            recoveryInFlight: panelContentSince != nil
        )
    }

    private struct PanelFocusKey: Hashable {
        var open: Bool
        var selected: WindowId?
        var maximized: Bool
        var launchPending: Bool
        var recoveryInFlight: Bool
    }

    var regionWindows: Set<WindowId> { Set(panel?.windows.values ?? [:].values) }

    var regionHeldWindows: Set<WindowId> { pendingPanelDecision }

    func regionWindow(_ id: WindowId) -> Bool {
        isPanelWindow(id)
    }

    func regionOwned(_ id: WindowId) -> Bool {
        isPanelWindow(id) || catalog.floatingWindowIDs.contains(id)
    }

    func regionHolds(_ id: WindowId) -> Bool {
        pendingPanelDecision.contains(id)
    }

    func regionContains(_ point: Point) -> Bool {
        panelContains(point)
    }

    func regionHoverTarget(at point: Point) -> WindowId? {
        panelContains(point) ? panelSelectedWindow() : nil
    }

    func setRegionFill(_ fill: RegionFill, on monitor: MonitorId) {
        guard reservedRegionMonitor(on: monitor) != nil else { return }
        switch fill {
        case .on: setPanelMaximize(on: true)
        case .off: setPanelMaximize(on: false)
        case .toggle: togglePanelMaximize()
        }
    }

    func dismissRegion(on monitor: MonitorId) {
        guard reservedRegionMonitor(on: monitor) != nil else { return }
        _ = setPanel(.off)
    }
}

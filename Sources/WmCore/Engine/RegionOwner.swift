import Foundation

/// What the layout needs to know about the reserved region: a value it composes, never state the
/// kernel keeps. The plan's U07 replaces the kernel's side panel with a plugin; this seam is the
/// first step, and the kernel's own panel answers it until the plugin takes the claim.
struct RegionReservation: Equatable {
    /// The display the region is docked on.
    let monitor: MonitorId
    /// The docked width, before the gap the layout leaves beside it.
    let width: Double
    /// Whether the tiling area gives the region its width now: open, not maximized, and holding a
    /// window or waiting for one.
    let reserves: Bool
    /// Maximized covers the tiling area instead of reserving it.
    let maximized: Bool
    /// The window shown in the region, when it is open and has one.
    let shown: WindowId?
}

/// The region's owner. Answers are pure and synchronous values; the kernel asks during its own
/// passes and applies the effects at the end of them.
protocol RegionOwner: AnyObject {
    /// The region on `monitor`, or nil when the monitor holds none.
    func reservation(on monitor: MonitorInfo) -> RegionReservation?
    /// Whether `id` is the region's window.
    func regionWindow(_ id: WindowId) -> Bool
    /// Whether `id` belongs to the region (its windows and every floating claim): the windows the
    /// kernel's placement, recovery and adoption leave alone.
    func regionOwned(_ id: WindowId) -> Bool
    /// The window shown in the region, when it is open and has one.
    func regionShownWindow() -> WindowId?
}

extension Engine {
    /// The region's owner: the kernel's own panel until a claim replaces it.
    var region: any RegionOwner { self }
}

extension Engine: RegionOwner {
    func reservation(on monitor: MonitorInfo) -> RegionReservation? {
        guard let panel else { return nil }
        return RegionReservation(
            monitor: monitor.id,
            width: panelWidth(for: monitor),
            reserves: panelReservesWidth(on: monitor),
            maximized: panelMaximized,
            shown: panel.open ? panel.windows[panel.selected] : nil
        )
    }

    func regionWindow(_ id: WindowId) -> Bool {
        panel?.windows.values.contains(id) ?? false
    }

    func regionOwned(_ id: WindowId) -> Bool {
        regionWindow(id) || catalog.floatingWindowIDs.contains(id)
    }

    func regionShownWindow() -> WindowId? {
        guard let panel else { return nil }
        return panel.windows[panel.selected]
    }
}

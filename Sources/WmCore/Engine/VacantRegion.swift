import Foundation

/// The owner of a region nobody claimed: docked on no display, owning no window, answering
/// every question with nothing and every hook with silence.
final class VacantRegion: RegionExtension {
    var regionMonitor: MonitorId? {
        nil
    }
    var regionReservation: RegionReservation? {
        nil
    }
    var regionWindows: Set<WindowId> {
        []
    }
    var regionStatus: RegionStatus? {
        nil
    }
    var regionFocusKey: AnyHashable {
        "vacant"
    }
    func regionWindow(_ id: WindowId) -> Bool {
        false
    }
    func regionContains(_ point: Point) -> Bool {
        false
    }
    func regionHoverTarget(at point: Point) -> WindowId? {
        nil
    }
    func disposition(of record: WindowRecord, titleKnown: Bool) -> RegionDisposition {
        .unowned
    }
    func claim(_ record: WindowRecord) -> Bool {
        false
    }
    func claimVacant(explicit: Bool, locations: WindowLocations?) -> Bool {
        false
    }
    func settle(now: CFAbsoluteTime, changed: Bool, locations: WindowLocations?) {}
    func layoutPublished(on monitor: MonitorInfo) {}
    func settingsChanged() {}
    func resizeBegan(_ id: WindowId) -> (() -> Void)? {
        nil
    }
    func resizePreviewed(_ id: WindowId) {}
    func resizeEnded(_ id: WindowId) {}
    func gestureCancelled(_ id: WindowId) {}
    func boundaryResized(on monitor: MonitorInfo, delta: Double, live: Bool) {}
    func contextWillArchive(on monitor: MonitorId) -> RegionContextState? {
        nil
    }
    func contextWithoutWindows(on display: DisplayIdentity?) -> RegionContextState? {
        nil
    }
    func contextInstalled(_ state: RegionContextState?, on monitor: MonitorId, surviving: (WindowId) -> Bool) {}
    func archivedWidth(in state: RegionContextState?) -> Double? {
        nil
    }
    func archivedWindows(in state: RegionContextState?) -> [WindowId] {
        []
    }
    var widthsByDisplay: [DisplayIdentity: Double] {
        [:]
    }
    func restoreWidths(_ widths: [DisplayIdentity: Double]) {}
    func restoreWidth(_ width: Double, for display: DisplayIdentity) {}
    func shutdownRestore(on monitor: MonitorInfo) -> (frame: Box, windows: [WindowId])? {
        nil
    }
    func displaysWillChange(from old: [MonitorInfo], to new: [MonitorInfo], affected: inout Set<MonitorId>, retired: inout Set<MonitorId>) {}
    func regionMonitor(window: WindowId?, at point: Point?) -> MonitorId? {
        nil
    }
    func setOpen(_ open: RegionOpen) {}
    func cycle(_ delta: Int) {}
    func windowForgotten(_ id: WindowId) {}
    func windowDestroyed(_ id: WindowId) {}
    func cover(of workArea: Box, on monitor: MonitorInfo) -> Box? {
        nil
    }
    func setRegionFill(_ fill: RegionFill, on monitor: MonitorId) {}
    func dismissRegion(on monitor: MonitorId) {}
}

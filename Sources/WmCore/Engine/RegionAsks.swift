import Foundation

/// The kernel's door to the owner of its region. Every question passes `ask`, so an effect the
/// owner asks of the kernel from inside an answer is queued to the end of that answer, and an
/// answer never re-enters a pass of the kernel. `owner` is the vacant region until a plugin's
/// claim installs an owner, and again after the claim ends.
final class RegionAsks: RegionExtension {
    private unowned let engine: Engine
    private(set) var owner: any RegionExtension

    init(engine: Engine, owner: any RegionExtension) {
        self.engine = engine
        self.owner = owner
    }

    func install(_ owner: any RegionExtension) {
        self.owner = owner
    }

    private func ask<T>(_ body: (any RegionExtension) -> T) -> T {
        let outermost = engine.askingRegion == 0
        if outermost { engine.regionSource.answerBegins(held: owner.regionWindows) }
        engine.askingRegion += 1
        defer {
            engine.askingRegion -= 1
            if engine.askingRegion == 0 {
                engine.runQueuedRegionEffects()
                engine.regionSource.answerEnded()
            }
        }
        return body(owner)
    }

    var regionMonitor: MonitorId? {
        ask { $0.regionMonitor }
    }
    /// The owner's reservation; once the owner resigned, the one of the plan the daemon captured.
    var regionReservation: RegionReservation? {
        if owner is VacantRegion, let captured = engine.regionRestoration?.reservation {
            return captured
        }
        return ask { $0.regionReservation }
    }
    var regionWindows: Set<WindowId> {
        ask { $0.regionWindows }
    }
    var regionStatus: RegionStatus? {
        ask { $0.regionStatus }
    }
    var regionFocusKey: AnyHashable {
        ask { $0.regionFocusKey }
    }
    func regionWindow(_ id: WindowId) -> Bool {
        ask { $0.regionWindow(_: id) }
    }
    func regionContains(_ point: Point) -> Bool {
        ask { $0.regionContains(_: point) }
    }
    func regionHoverTarget(at point: Point) -> WindowId? {
        ask { $0.regionHoverTarget(at: point) }
    }
    func disposition(of record: WindowRecord, titleKnown: Bool) -> RegionDisposition {
        ask { $0.disposition(of: record, titleKnown: titleKnown) }
    }
    @discardableResult func claim(_ record: WindowRecord) -> Bool {
        ask { $0.claim(_: record) }
    }
    @discardableResult func claimVacant(explicit: Bool, locations: WindowLocations?) -> Bool {
        ask { $0.claimVacant(explicit: explicit, locations: locations) }
    }
    func settle(now: CFAbsoluteTime, changed: Bool, locations: WindowLocations?) {
        ask { $0.settle(now: now, changed: changed, locations: locations) }
    }
    func layoutPublished(on monitor: MonitorInfo) {
        ask { $0.layoutPublished(on: monitor) }
    }
    func settingsChanged() {
        ask { $0.settingsChanged() }
    }
    func resizeBegan(_ id: WindowId) -> (() -> Void)? {
        ask { $0.resizeBegan(_: id) }
    }
    func resizePreviewed(_ id: WindowId) {
        ask { $0.resizePreviewed(_: id) }
    }
    func resizeEnded(_ id: WindowId) {
        ask { $0.resizeEnded(_: id) }
    }
    func gestureCancelled(_ id: WindowId) {
        ask { $0.gestureCancelled(_: id) }
    }
    func boundaryResized(on monitor: MonitorInfo, delta: Double, live: Bool) {
        ask { $0.boundaryResized(on: monitor, delta: delta, live: live) }
    }
    func contextWillArchive(on monitor: MonitorId) -> RegionContextState? {
        ask { $0.contextWillArchive(on: monitor) }
    }
    func contextWithoutWindows(on display: DisplayIdentity?) -> RegionContextState? {
        ask { $0.contextWithoutWindows(on: display) }
    }
    func contextInstalled(_ state: RegionContextState?, on monitor: MonitorId, surviving: (WindowId) -> Bool) {
        ask { $0.contextInstalled(_: state, on: monitor, surviving: surviving) }
    }
    func archivedWidth(in state: RegionContextState?) -> Double? {
        ask { $0.archivedWidth(in: state) }
    }
    func archivedWindows(in state: RegionContextState?) -> [WindowId] {
        ask { $0.archivedWindows(in: state) }
    }
    var widthsByDisplay: [DisplayIdentity: Double] {
        ask { $0.widthsByDisplay }
    }
    func restoreWidths(_ widths: [DisplayIdentity: Double]) {
        ask { $0.restoreWidths(_: widths) }
    }
    func restoreWidth(_ width: Double, for display: DisplayIdentity) {
        ask { $0.restoreWidth(_: width, for: display) }
    }
    func shutdownRestore(on monitor: MonitorInfo) -> (frame: Box, windows: [WindowId])? {
        ask { $0.shutdownRestore(on: monitor) }
    }
    func displaysWillChange(from old: [MonitorInfo], to new: [MonitorInfo], affected: inout Set<MonitorId>, retired: inout Set<MonitorId>) {
        ask { $0.displaysWillChange(from: old, to: new, affected: &affected, retired: &retired) }
    }
    func regionMonitor(window: WindowId?, at point: Point?) -> MonitorId? {
        ask { $0.regionMonitor(window: window, at: point) }
    }
    func setOpen(_ open: RegionOpen) {
        ask { $0.setOpen(_: open) }
    }
    func cycle(_ delta: Int) {
        ask { $0.cycle(_: delta) }
    }
    func windowForgotten(_ id: WindowId) {
        ask { $0.windowForgotten(_: id) }
    }
    func windowDestroyed(_ id: WindowId) {
        ask { $0.windowDestroyed(_: id) }
    }
    func cover(of workArea: Box, on monitor: MonitorInfo) -> Box? {
        ask { $0.cover(of: workArea, on: monitor) }
    }
    func setRegionFill(_ fill: RegionFill, on monitor: MonitorId) {
        ask { $0.setRegionFill(_: fill, on: monitor) }
    }
    func dismissRegion(on monitor: MonitorId) {
        ask { $0.dismissRegion(on: monitor) }
    }
}

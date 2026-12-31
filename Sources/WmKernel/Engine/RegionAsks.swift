import Foundation
import WmCore

/// The kernel's door to the owner of its region. Every question passes `ask`, so an effect the
/// owner asks of the kernel from inside an answer is queued to the end of that answer, and an
/// answer never re-enters a pass of the kernel. `owner` is the vacant region until a plugin's
/// claim installs an owner, and again after the claim ends.
package final class RegionAsks: RegionExtension {
    private unowned var engine: Engine!
    package private(set) var owner: any RegionExtension
    private var isVacant: Bool
    package var vacantReservation: RegionReservation?

    init(owner: any RegionExtension) {
        self.owner = owner
        self.isVacant = owner is VacantRegion
    }

    func attach(engine: Engine) {
        self.engine = engine
    }

    func install(_ owner: any RegionExtension) {
        self.owner = owner
        self.isVacant = owner is VacantRegion
    }

    private func ask<T>(_ body: (any RegionExtension) -> T) -> T {
        if isVacant { return body(owner) }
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

    private static let vacantFocusKey = AnyHashable("vacant")

    package var isRegionVacant: Bool { isVacant }

    package var regionMonitor: MonitorId? {
        if isVacant { return nil }
        return ask { $0.regionMonitor }
    }
    /// The owner's reservation; once the owner resigned, the one of the plan the daemon captured.
    package var regionReservation: RegionReservation? {
        if isVacant {
            return vacantReservation
        }
        return ask { $0.regionReservation }
    }
    package var regionWindows: Set<WindowId> {
        if isVacant { return [] }
        return ask { $0.regionWindows }
    }
    package var regionStatus: RegionStatus? {
        if isVacant { return nil }
        return ask { $0.regionStatus }
    }
    package var regionFocusKey: AnyHashable {
        if isVacant { return Self.vacantFocusKey }
        return ask { $0.regionFocusKey }
    }
    package func regionWindow(_ id: WindowId) -> Bool {
        if isVacant { return false }
        return ask { $0.regionWindow(_: id) }
    }
    package func regionContains(_ point: Point) -> Bool {
        if isVacant { return false }
        return ask { $0.regionContains(_: point) }
    }
    package func regionHoverTarget(at point: Point) -> WindowId? {
        if isVacant { return nil }
        return ask { $0.regionHoverTarget(at: point) }
    }
    package func disposition(of record: WindowRecord, titleKnown: Bool) -> RegionDisposition {
        ask { $0.disposition(of: record, titleKnown: titleKnown) }
    }
    @discardableResult package func claim(_ record: WindowRecord) -> Bool {
        ask { $0.claim(_: record) }
    }
    @discardableResult package func claimVacant(explicit: Bool, locations: WindowLocations?) -> Bool {
        ask { $0.claimVacant(explicit: explicit, locations: locations) }
    }
    package func settle(now: CFAbsoluteTime, changed: Bool, locations: WindowLocations?) {
        ask { $0.settle(now: now, changed: changed, locations: locations) }
    }
    package func layoutPublished(on monitor: MonitorInfo) {
        if isVacant { return }
        ask { $0.layoutPublished(on: monitor) }
    }
    package func settingsChanged() {
        ask { $0.settingsChanged() }
    }
    package func resizeBegan(_ id: WindowId) -> (() -> Void)? {
        ask { $0.resizeBegan(_: id) }
    }
    package func resizePreviewed(_ id: WindowId) {
        ask { $0.resizePreviewed(_: id) }
    }
    package func resizeEnded(_ id: WindowId) {
        ask { $0.resizeEnded(_: id) }
    }
    package func gestureCancelled(_ id: WindowId) {
        ask { $0.gestureCancelled(_: id) }
    }
    package func boundaryResized(on monitor: MonitorInfo, delta: Double, live: Bool) {
        ask { $0.boundaryResized(on: monitor, delta: delta, live: live) }
    }
    package func contextWillArchive(on monitor: MonitorId) -> RegionContextState? {
        ask { $0.contextWillArchive(on: monitor) }
    }
    package func contextWithoutWindows(on display: DisplayIdentity?) -> RegionContextState? {
        ask { $0.contextWithoutWindows(on: display) }
    }
    package func contextInstalled(_ state: RegionContextState?, on monitor: MonitorId, surviving: (WindowId) -> Bool) {
        ask { $0.contextInstalled(_: state, on: monitor, surviving: surviving) }
    }
    package func archivedWindows(in state: RegionContextState?) -> [WindowId] {
        ask { $0.archivedWindows(in: state) }
    }
    package func shutdownRestore(on monitor: MonitorInfo) -> (frame: Box, windows: [WindowId])? {
        ask { $0.shutdownRestore(on: monitor) }
    }
    package func displaysWillChange(from old: [MonitorInfo], to new: [MonitorInfo], affected: inout Set<MonitorId>, retired: inout Set<MonitorId>) {
        ask { $0.displaysWillChange(from: old, to: new, affected: &affected, retired: &retired) }
    }
    package func regionMonitor(window: WindowId?, at point: Point?) -> MonitorId? {
        ask { $0.regionMonitor(window: window, at: point) }
    }
    package func windowForgotten(_ id: WindowId) {
        ask { $0.windowForgotten(_: id) }
    }
    package func windowDestroyed(_ id: WindowId) {
        ask { $0.windowDestroyed(_: id) }
    }
    package func cover(of workArea: Box, on monitor: MonitorInfo) -> Box? {
        ask { $0.cover(of: workArea, on: monitor) }
    }
    package func setRegionFill(_ fill: RegionFill, on monitor: MonitorId) {
        ask { $0.setRegionFill(_: fill, on: monitor) }
    }
    package func dismissRegion(on monitor: MonitorId) {
        ask { $0.dismissRegion(on: monitor) }
    }
}

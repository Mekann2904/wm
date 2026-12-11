import Foundation

/// The kernel's answers to the owner of its region. The built-in panel holds one, and a plugin's
/// claim answers one until it ends.
final class KernelRegionSource: RegionSource {
    private unowned let engine: Engine

    init(engine: Engine) {
        self.engine = engine
    }

    func monitor(with id: MonitorId) -> MonitorInfo? {
        engine.store.monitor(with: id)
    }

    func monitor(at point: Point) -> MonitorInfo? {
        engine.store.monitor(at: point)
    }

    var monitors: [MonitorInfo] { engine.store.monitors }

    func spaceID(for monitor: MonitorId) -> Int? {
        engine.spaceOfDisplay[monitor]
    }

    var records: [WindowId: WindowRecord] { engine.catalog.records }

    var floatingWindowIDs: Set<WindowId> { engine.catalog.floatingWindowIDs }

    func owns(_ id: WindowId) -> Bool {
        engine.isOwned(id)
    }

    var focusedWindowID: WindowId? { engine.focusedWindowID }

    func pointerLocation() -> Point? {
        engine.pointerLocation()
    }

    func lastAppliedFrame(of id: WindowId) -> Box? {
        engine.lastApplied[id]
    }

    func tiledAssignment(of id: WindowId) -> (monitor: MonitorId, index: Int)? {
        engine.tiledAssignment(of: id)
    }

    func assignment(of id: WindowId, in locations: WindowLocations?) -> (monitor: MonitorId, index: Int)? {
        engine.assignment(of: id, in: locations)
    }

    func placement() -> WindowLocations {
        engine.placementSnapshot()
    }

    func isParked(_ frame: Box) -> Bool {
        engine.parker.isParked(frame, monitors: engine.store.monitors)
    }

    private func target(for record: WindowRecord, on monitor: MonitorInfo?,
                        locations: WindowLocations?) -> Engine.AdmissionTarget? {
        engine.admissionTarget(for: record, to: monitor, locations: locations)
    }

    func admits(_ record: WindowRecord, on monitor: MonitorInfo?, locations: WindowLocations?) -> Bool {
        target(for: record, on: monitor, locations: locations) != nil
    }

    func stampAdmission(_ record: WindowRecord, on monitor: MonitorInfo?, locations: WindowLocations?) {
        guard let target = target(for: record, on: monitor, locations: locations) else { return }
        engine.stampAdmission(record, target: target)
    }

    func contextEpoch(on monitor: MonitorId) -> RegionEpoch {
        let epoch = engine.contextEpoch(on: monitor)
        return RegionEpoch(monitor: epoch.monitor, generation: epoch.generation)
    }

    func isCurrent(_ epoch: RegionEpoch) -> Bool {
        engine.isCurrent(Engine.ContextEpoch(monitor: epoch.monitor, generation: epoch.generation))
    }

    var clock: () -> CFAbsoluteTime { engine.clock }

    var deadlines: DeadlineScheduler { engine.deadlines }

    var transitionsAnimate: Bool { engine.transitionsAnimate }

    func windowServerFrames(of ids: Set<WindowId>) -> [WindowId: Box] {
        engine.readWindowServerFrames(ids)
    }

    func applyFrame(_ id: WindowId, _ frame: Box, on monitor: MonitorId? = nil, forceSize: Bool = false) {
        engine.applyFrame(id, frame, on: monitor, forceSize: forceSize)
    }

    func parkFrame(for record: WindowRecord, on monitor: MonitorInfo) -> Box {
        engine.parkFrame(for: record, monitor: monitor, corner: .bottomRight)
    }

    func forget(_ id: WindowId) {
        engine.forgetWindow(id)
    }

    func forgetRecord(of id: WindowId) {
        engine.forgetWindowRecord(id)
        engine.applier.forget(window: id)
        engine.changes.windowRemoved(id)
    }

    func relayoutAll(animated: Bool) {
        engine.relayoutAll(animated: animated)
    }

    func relayout(monitor: MonitorId) {
        guard let monitor = engine.store.monitor(with: monitor) else { return }
        engine.relayout(monitor: monitor, animated: false)
    }

    func raiseShownWindow() {
        engine.raiseReservedRegionAboveSolitaryPin()
    }

    func hideDecorations() {
        engine.noteDecoration(.hide)
    }

    func regionChanged() {
        engine.regionChanged.send()
    }

    func persist() {
        engine.persistState()
    }

    func commit() {
        engine.commit(at: .command)
    }
}

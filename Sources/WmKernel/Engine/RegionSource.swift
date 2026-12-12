import Foundation
import WmCore

/// An effect the owner of a region asks of the kernel: what changes the layout or a frame.
enum RegionEffect {
    case relayoutAll(animated: Bool)
    case relayout(MonitorId)
    case frame(WindowId, Box, MonitorId?, Bool)
    case regionChanged
    case persist
    case commit

    /// Whether the kernel keeps this effect once per answer however often it is asked.
    fileprivate var isKeptOnce: Bool {
        switch self {
        case .regionChanged, .persist, .commit: true
        default: false
        }
    }

    fileprivate func sameCase(as other: RegionEffect) -> Bool {
        switch (self, other) {
        case (.regionChanged, .regionChanged), (.persist, .persist), (.commit, .commit): true
        default: false
        }
    }

    /// Lays nothing out when a relayout of every monitor comes first.
    fileprivate func run(on engine: Engine, after relayoutAll: Bool) {
        switch self {
        case .relayoutAll(let animated): engine.relayoutAll(animated: animated)
        case .relayout(let monitor):
            if !relayoutAll, let monitor = engine.store.monitor(with: monitor) {
                engine.relayout(monitor: monitor, animated: false)
            }
        case .frame(let id, let frame, let monitor, let forceSize):
            engine.applyFrame(id, frame, on: monitor, forceSize: forceSize)
        case .regionChanged: engine.regionChanged.send()
        case .persist: engine.persistState()
        case .commit: engine.commit(at: .command)
        }
    }
}

/// The effects queued during one answer, in the order they were asked; a notice, a save and a
/// commit are kept once each.
struct QueuedRegionEffects {
    private(set) var order: [RegionEffect] = []

    mutating func add(_ effect: RegionEffect) {
        if effect.isKeptOnce, order.contains(where: { $0.sameCase(as: effect) }) { return }
        order.append(effect)
    }

    /// Whether a relayout of every monitor comes before `index`.
    func relayoutAll(before index: Int) -> Bool {
        order[..<index].contains { if case .relayoutAll = $0 { true } else { false } }
    }

    func run(on engine: Engine) {
        for (index, effect) in order.enumerated() {
            effect.run(on: engine, after: relayoutAll(before: index))
        }
    }
}

/// The kernel's answers to the owner of its region: the source a plugin's claim answers
/// while it stands. An ask made after `end()` is dropped. An effect the
/// owner asks for from inside an answer the kernel waits for is queued to that answer's end,
/// so an owner's answer never relayouts under a pass half done.
final class KernelRegionSource: RegionSource {
    private unowned let engine: Engine
    private var live = true
    /// The windows the owner held when the answer it is giving began: the ones it may write
    /// while it gives it, also once it has let them go (a closed panel parks its window).
    private var heldAtAnswerStart: Set<WindowId> = []

    init(engine: Engine) {
        self.engine = engine
    }

    var regionChanges: Observers {
        engine.regionChanged
    }

    var configuration: Config {
        engine.config
    }

    func answerBegins(held: Set<WindowId>) {
        heldAtAnswerStart = held
    }

    func answerEnded() {
        heldAtAnswerStart = []
    }

    /// A new owner took the region.
    func begin() {
        live = true
    }

    /// The owner's claim ended: no ask goes through from now on.
    func end() {
        live = false
    }

    private func drop(_ ask: String) {
        Trace.log("region ask dropped (\(ask)): the claim has ended")
    }

    private func queue(_ effect: RegionEffect) {
        if engine.askingRegion > 0 {
            engine.queuedRegionEffects.add(effect)
        } else {
            var effects = QueuedRegionEffects()
            effects.add(effect)
            effects.run(on: engine)
        }
    }

    func applyFrame(_ id: WindowId, _ frame: Box, on monitor: MonitorId?, forceSize: Bool) {
        guard live else { return drop("applyFrame") }
        guard engine.regionAsks.owner.regionWindow(id) || heldAtAnswerStart.contains(id) else {
            Trace.log("region frame refused id=\(id): the owner does not hold the window")
            return
        }
        queue(.frame(id, frame, monitor, forceSize))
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
        guard live else { return drop("stampAdmission") }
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


    func parkFrame(for record: WindowRecord, on monitor: MonitorInfo) -> Box {
        engine.parkFrame(for: record, monitor: monitor, corner: .bottomRight)
    }

    func forget(_ id: WindowId) {
        guard live else { return drop("forget") }
        engine.forgetWindow(id)
    }

    func forgetRecord(of id: WindowId) {
        guard live else { return drop("forgetRecord") }
        engine.forgetWindowRecord(id)
        engine.applier.forget(window: id)
        engine.changes.windowRemoved(id)
    }

    func relayoutAll(animated: Bool) {
        guard live else { return drop("relayoutAll") }
        queue(.relayoutAll(animated: animated))
    }

    func relayout(monitor: MonitorId) {
        guard live else { return drop("relayout") }
        queue(.relayout(monitor))
    }

    func raiseShownWindow() {
        guard live else { return drop("raiseShownWindow") }
        engine.raiseReservedRegionAboveSolitaryPin()
    }

    func hideDecorations() {
        guard live else { return drop("hideDecorations") }
        engine.noteDecoration(.hide)
    }

    func regionChanged() {
        guard live else { return drop("regionChanged") }
        queue(.regionChanged)
    }

    func persist() {
        guard live else { return drop("persist") }
        queue(.persist)
    }

    func commit() {
        guard live else { return drop("commit") }
        queue(.commit)
    }

    func regionWidth(on display: DisplayIdentity) -> Double? {
        engine.regionWidthsByDisplay[display]
    }

    func setRegionWidth(_ width: Double?, on display: DisplayIdentity) {
        guard live else { return drop("setRegionWidth") }
        engine.regionWidthsByDisplay[display] = width
    }
}

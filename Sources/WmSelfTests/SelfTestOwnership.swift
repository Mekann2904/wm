import Foundation
@testable import WmCore

/// A region owner a test writes: its fields answer the kernel, its hooks record what the
/// kernel asked and let a test act from inside an answer.
final class ScriptedRegion: RegionExtension {
    /// The source the claim answered; the hooks act through it.
    weak var source: (any RegionSource)?
    var reservation: RegionReservation?
    var windows: Set<WindowId> = []
    /// Runs from inside `settle`.
    var onSettle: ((any RegionSource) -> Void)?
    /// How many restores a resize of a region window armed and how many ran.
    var restoresArmed = 0
    var restoresRun = 0

    var regionMonitor: MonitorId? {
        reservation?.monitor
    }
    var regionReservation: RegionReservation? {
        reservation
    }
    var regionWindows: Set<WindowId> {
        windows
    }
    var regionStatus: RegionStatus? {
        nil
    }
    var regionFocusKey: AnyHashable {
        "scripted"
    }
    func regionWindow(_ id: WindowId) -> Bool {
        windows.contains(id)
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
    func settle(now: CFAbsoluteTime, changed: Bool, locations: WindowLocations?) {
        if let source { onSettle?(source) }
    }
    func layoutPublished(on monitor: MonitorInfo) {}
    func settingsChanged() {}
    func resizeBegan(_ id: WindowId) -> (() -> Void)? {
        restoresArmed += 1
        return { [self] in restoresRun += 1 }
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
/// Window ownership: a window an owner holds out of the kernel's placement stays out of it,
/// whether the owner is the panel or a plugin's claim, and the audit sees a claim inside a layout.
extension SelfTest {
    mutating func ownershipRules() {
        let monitor = Self.isolatedDisplay(907, x: 106_000)
        var config = Config()
        let app = Config.PanelAppConfig(ownerName: "Display fixture")
        config.panel.apps = [app, app]
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        engine.applier.onWrite = { _, _, _ in true }
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]

        let claimed = Self.isolatedRecord(994_701, on: monitor, space: 7)
        engine.catalog.register(claimed)
        engine.claimFloatingWindow(claimed.windowID, owner: "caps-overlay")
        check(engine.isOwned(claimed.windowID), "a claim holds the window")
        check(engine.userPlacementTarget(for: claimed, to: monitor) == nil,
              "a claimed window is no target for a user's drag")
        check(!engine.canAdoptPanel(claimed), "the panel does not adopt a claimed window")
        _ = engine.recoverUnassignedWindows()
        check(engine.tiledAssignment(of: claimed.windowID) == nil
            && engine.floatingAssignment(of: claimed.windowID) == nil,
            "recovery leaves a claimed window where it is")
        engine.releaseFloatingWindow(claimed.windowID, owner: "caps-overlay")
        check(!engine.isOwned(claimed.windowID)
            && engine.userPlacementTarget(for: claimed, to: monitor) != nil,
            "released, the window is a target again")
        _ = engine.recoverUnassignedWindows()
        check(engine.tiledAssignment(of: claimed.windowID) != nil,
              "released, recovery places the window")

        let docked = Self.isolatedRecord(994_702, on: monitor, space: 7)
        engine.catalog.register(docked)
        engine.panel = Engine.PanelState(windows: [0: docked.windowID], selected: 0, open: true)
        check(engine.isOwned(docked.windowID), "the panel holds its window")
        check(engine.userPlacementTarget(for: docked, to: monitor) == nil,
              "a docked window is no target for a user's drag")
        check(!engine.canAdoptPanel(docked),
              "the panel does not adopt a window it already holds, though a slot is free")
        engine.adoptCreatedWindow(docked)
        check(engine.tiledAssignment(of: docked.windowID) == nil
            && engine.floatingAssignment(of: docked.windowID) == nil,
            "a docked window is not placed as a created window")
        docked.tilingMode = .userFloating
        engine.anchorFloatingWindow(docked)
        check(engine.floatingAssignment(of: docked.windowID) == nil,
              "a docked window that turned floating is not anchored")
        _ = engine.recoverUnassignedWindows()
        check(engine.tiledAssignment(of: docked.windowID) == nil
            && engine.floatingAssignment(of: docked.windowID) == nil,
            "recovery leaves a docked window where it is")
        engine.panel = nil
        engine.anchorFloatingWindow(docked)
        check(engine.floatingAssignment(of: docked.windowID) != nil,
              "undocked, the float is anchored")

        let stray = Self.isolatedRecord(994_703, on: monitor, space: 7)
        engine.catalog.register(stray)
        engine.store.activeWorkspace(for: monitor.id)!.state.columns = [[stray.windowID]]
        check(engine.audit().isEmpty, "a tiled window nobody claimed breaks no invariant")
        engine.claimFloatingWindow(stray.windowID, owner: "caps-overlay")
        check(engine.audit().map(\.invariant) == [.claimedOverlapsTiled],
              "a claimed window inside a layout is the one finding claimedOverlapsTiled")
        engine.releaseFloatingWindow(stray.windowID, owner: "caps-overlay")
        engine.claimFloatingWindow(WindowId(994_704), owner: "caps-overlay")
        check(engine.audit().isEmpty, "a claim on a window outside every layout is no finding")
    }
    mutating func regionOwnerRules() {
        let monitor = Self.isolatedDisplay(907, x: 106_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        engine.applier.onWrite = { _, _, _ in true }
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let tiled = Self.isolatedRecord(994_801, on: monitor, space: 7)
        engine.catalog.register(tiled)
        _ = engine.recoverUnassignedWindows()
        let full = engine.tilingArea(for: monitor).width
        check(full > 0, "fixture: the display has a tiling area")

        let owner = ScriptedRegion()
        owner.reservation = RegionReservation(
            monitor: monitor.id, width: 150, open: true, reserves: true, maximized: false, selected: nil
        )
        guard let source = engine.serving("scripted", { engine.claim(region: owner) }) else {
            check(false, "a plugin's claim answers the region source")
            return
        }
        owner.source = source
        check(engine.region.regionReservation == owner.reservation, "a claim replaces the kernel's own panel")
        check(engine.serving("second") { engine.claim(region: ScriptedRegion()) } == nil,
              "a second owner is refused")
        source.relayoutAll(animated: false)
        let reserved = engine.tilingArea(for: monitor).width
        check(reserved < full, "the layout composes the owner's reservation")

        var inside: (asking: Int, queued: Int)?
        var notices = 0
        engine.regionChanged.add { notices += 1 }
        owner.onSettle = { source in
            for _ in 0..<3 { source.relayoutAll(animated: false) }
            source.regionChanged()
            inside = (engine.askingRegion, engine.queuedRegionEffects.order.count)
        }
        _ = engine.region.settle(now: 0, changed: true, locations: nil)
        check(inside?.asking == 1 && inside?.queued == 4,
              "an effect asked from inside an answer waits: three relayouts and one notice")
        check(engine.askingRegion == 0 && engine.queuedRegionEffects.order.isEmpty,
              "the end of the outermost answer runs them")
        check(notices == 1, "the notice is sent once")

        let stranger = Self.isolatedRecord(994_802, on: monitor, space: 7)
        engine.catalog.register(stranger)
        _ = engine.recoverUnassignedWindows()
        let box = Box(x: 1, y: 1, width: 50, height: 50)
        var queued: [Int] = []
        owner.onSettle = { source in
            source.applyFrame(stranger.windowID, box)
            queued.append(engine.queuedRegionEffects.order.count)
        }
        _ = engine.region.settle(now: 0, changed: true, locations: nil)
        check(queued == [0], "the owner cannot write the frame of a window it does not hold")
        owner.windows = [stranger.windowID]
        _ = engine.region.settle(now: 0, changed: true, locations: nil)
        check(queued == [0, 1] && engine.queuedRegionEffects.order.isEmpty,
              "a window it holds, it writes: queued in order, run at the answer's end")
        owner.windows = []
        owner.onSettle = nil

        engine.changes.beginResize(stranger.windowID)
        check(owner.restoresArmed == 1, "fixture: a resize of the owner's window arms its restore")
        engine.release(region: ScriptedRegion())
        check(engine.region.regionReservation == owner.reservation, "a stranger's release changes nothing")
        engine.release(region: owner)
        check(engine.region.regionReservation == nil && !engine.region.regionWindow(tiled.windowID),
              "released, the region is vacant")
        check(engine.tilingArea(for: monitor).width == full, "released, the layout composes no reservation")
        source.relayoutAll(animated: false)
        source.forget(stranger.windowID)
        check(engine.catalog.records[stranger.windowID] != nil, "an ask through an ended claim is dropped")
        engine.changes.cancelContext(on: monitor.id, windowIDs: [stranger.windowID])
        check(owner.restoresRun == 0, "the restore the ended owner armed no longer runs")
        _ = engine.serving("scripted") { engine.claim(region: owner) }
        check(engine.region.regionReservation == owner.reservation, "the vacant region can be claimed again")
    }
}

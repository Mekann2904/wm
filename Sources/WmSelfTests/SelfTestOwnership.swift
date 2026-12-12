import Foundation
@testable import WmCore

/// A region extension that overrides nothing: the answers of a region nobody owns.
final class BareRegion: RegionExtension {}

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
        let fixture = RegionKernelFixture(monitors: [monitor])
        fixture.activeSpaceID = 7
        fixture.spaceOfDisplay = [monitor.id: 7]
        let tiled = Self.isolatedRecord(994_801, on: monitor, space: 7)
        fixture.register(tiled)
        _ = fixture.recoverUnassignedWindows()
        let full = fixture.tilingArea(for: monitor).width
        check(full > 0, "fixture: the display has a tiling area")

        let owner = ScriptedRegion()
        owner.reservation = RegionReservation(
            monitor: monitor.id, width: 150, open: true, reserves: true, maximized: false, selected: nil
        )
        guard let source = fixture.claim(owner) else {
            check(false, "a plugin's claim answers the region source")
            return
        }
        owner.source = source
        check(fixture.regionReservation == owner.reservation, "a claim replaces the kernel's own panel")
        var built = 0
        check(fixture.construct({ fixture.claim { _ in
            built += 1
            return ScriptedRegion()
        } }) == nil && built == 0, "a second owner is refused and not built")
        source.relayoutAll(animated: false)
        let reserved = fixture.tilingArea(for: monitor).width
        check(reserved < full, "the layout composes the owner's reservation")

        var inside: (asking: Int, queued: Int)?
        var notices = 0
        fixture.regionChanged.add { notices += 1 }
        owner.onSettle = { source in
            for _ in 0..<3 { source.relayoutAll(animated: false) }
            source.regionChanged()
            inside = (fixture.askingRegion, fixture.queuedRegionEffects)
        }
        _ = fixture.settle()
        check(inside?.asking == 1 && inside?.queued == 4,
              "an effect asked from inside an answer waits: three relayouts and one notice")
        check(fixture.askingRegion == 0 && fixture.queuedRegionEffects == 0,
              "the end of the outermost answer runs them")
        check(notices == 1, "the notice is sent once")

        let stranger = Self.isolatedRecord(994_802, on: monitor, space: 7)
        fixture.register(stranger)
        _ = fixture.recoverUnassignedWindows()
        let box = Box(x: 1, y: 1, width: 50, height: 50)
        var queued: [Int] = []
        owner.onSettle = { source in
            source.applyFrame(stranger.windowID, box)
            queued.append(fixture.queuedRegionEffects)
        }
        _ = fixture.settle()
        check(queued == [0], "the owner cannot write the frame of a window it does not hold")
        owner.windows = [stranger.windowID]
        _ = fixture.settle()
        check(queued == [0, 1] && fixture.queuedRegionEffects == 0,
              "a window it holds, it writes: queued in order, run at the answer's end")
        owner.windows = []
        owner.onSettle = nil

        fixture.beginResize(stranger.windowID)
        check(owner.restoresArmed == 1, "fixture: a resize of the owner's window arms its restore")
        fixture.resign(ScriptedRegion())
        check(fixture.regionReservation == owner.reservation, "a stranger's release changes nothing")
        fixture.resign(owner)
        check(fixture.regionReservation == nil && !fixture.regionWindow(tiled.windowID),
              "released, the region is vacant")
        check(fixture.tilingArea(for: monitor).width == full, "released, the layout composes no reservation")
        source.relayoutAll(animated: false)
        source.forget(stranger.windowID)
        check(fixture.record(stranger.windowID) != nil, "an ask through an ended claim is dropped")
        fixture.cancelContext(on: monitor.id, windowIDs: [stranger.windowID])
        check(owner.restoresRun == 0, "the restore the ended owner armed no longer runs")

        guard fixture.claim({ _ in BareRegion() }) != nil else {
            check(false, "the vacant region can be claimed again")
            return
        }
        let bare = fixture.claimedSource
        check(fixture.regionReservation == nil && !fixture.regionWindow(tiled.windowID),
              "an extension that overrides nothing reserves nothing and owns no window")
        bare.relayoutAll(animated: false)
        check(fixture.tilingArea(for: monitor).width == full, "its asks still reach the kernel")
    }
}

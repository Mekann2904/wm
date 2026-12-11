import Foundation
@testable import WmCore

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
        check(engine.region.regionOwned(claimed.windowID), "a claim holds the window")
        check(engine.userPlacementTarget(for: claimed, to: monitor) == nil,
              "a claimed window is no target for a user's drag")
        check(!engine.canAdoptPanel(claimed), "the panel does not adopt a claimed window")
        _ = engine.recoverUnassignedWindows()
        check(engine.tiledAssignment(of: claimed.windowID) == nil
            && engine.floatingAssignment(of: claimed.windowID) == nil,
            "recovery leaves a claimed window where it is")
        engine.releaseFloatingWindow(claimed.windowID, owner: "caps-overlay")
        check(!engine.region.regionOwned(claimed.windowID)
            && engine.userPlacementTarget(for: claimed, to: monitor) != nil,
            "released, the window is a target again")
        _ = engine.recoverUnassignedWindows()
        check(engine.tiledAssignment(of: claimed.windowID) != nil,
              "released, recovery places the window")

        let docked = Self.isolatedRecord(994_702, on: monitor, space: 7)
        engine.catalog.register(docked)
        engine.panel = Engine.PanelState(windows: [0: docked.windowID], selected: 0, open: true)
        check(engine.region.regionOwned(docked.windowID), "the panel holds its window")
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
}

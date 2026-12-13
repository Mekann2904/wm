import ApplicationServices
import Foundation
import WmCore
import WmKernel

extension SelfTest {
    mutating func spaceSightMembershipRules() {
        check(
            SpaceSight.membership(recordSpace: nil, activeSpace: 5) == .unknown,
            "nil record membership is unknown even with an active Space"
        )
        check(
            SpaceSight.membership(recordSpace: 3, activeSpace: nil) == .unknown,
            "no active Space makes every record unknown (SPI fallback)"
        )
        check(
            SpaceSight.membership(recordSpace: 5, activeSpace: 5) == .active,
            "matching ids are active"
        )
        check(
            SpaceSight.membership(recordSpace: 3, activeSpace: 5) == .foreign,
            "differing ids are foreign"
        )
        check(
            !SpaceSight.writeAllowed(recordSpace: 3, activeSpace: 5),
            "foreign membership refuses writes"
        )
        check(
            SpaceSight.writeAllowed(recordSpace: nil, activeSpace: 5),
            "unknown membership keeps writing (fallback)"
        )
        check(
            SpaceSight.writeAllowed(recordSpace: 5, activeSpace: nil),
            "no active Space keeps writing (fallback)"
        )
    }

    mutating func spaceContextRoundTrip() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let policy = LayoutPolicy(visibleColumns: 2)
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        for id in [WindowId(1), WindowId(2)] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: "Test",
                    title: "",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(1), nil, policy: policy)
        Model.insert(&workspace.state, WindowId(2), nil, policy: policy)
        engine.focusedWindowID = WindowId(2)
        let originalStore = engine.store

        _ = engine.store.selectWorkspace(id: 2, for: monitor.id)
        Model.insert(
            &engine.store.workspaces(for: monitor.id)[1].state,
            WindowId(1),
            nil,
            policy: policy
        )
        engine.store.setActiveWorkspace(index: 0, for: monitor.id)

        let box = engine.snapshotSpaceContext(for: monitor.id)
        engine.installSpaceContext(nil, for: monitor.id)
        check(engine.tiledPlacements().isEmpty, "fresh context carries no assignments")
        check(engine.focusedWindowID == nil, "fresh context carries no focus")
        check(
            engine.store.workspaces(for: monitor.id).count == 1,
            "fresh context starts with one workspace per monitor"
        )

        engine.installSpaceContext(box, for: monitor.id)
        check(
            engine.tiledAssignment(of: WindowId(1)) != nil && engine.tiledAssignment(of: WindowId(2)) != nil,
            "box reinstall restores assignments"
        )
        check(engine.focusedWindowID == WindowId(2), "box reinstall restores focus")
        check(engine.store === originalStore, "box reinstall restores the exact store")
        check(
            engine.store.workspaces(for: monitor.id).count == 2,
            "box reinstall restores every workspace"
        )
        check(
            engine.store.index(ofWorkspace: 2, for: monitor.id) != nil,
            "second workspace survived the round trip"
        )
    }

    mutating func workspacePlacementTakesTheLastOwner() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let store = WorkspaceStore(monitors: [monitor])
        store.ensureWorkspace(id: 2, for: monitor.id)
        for index in 0...1 {
            let workspace = store.workspaces(for: monitor.id)[index]
            workspace.state.columns = [[7]]
            workspace.floating[7] = Box(x: 0, y: 0, width: 100, height: 100)
        }
        check(
            store.tiledLocation(of: 7)?.index == 1 && store.floatingLocation(of: 7)?.index == 1,
            "placement: the last workspace that holds a window answers its placement"
        )
    }

    mutating func spaceFlipClassificationRules() {
        let map: [MonitorId: Int] = [1: 3, 11: 334]
        check(
            SpaceSight.classifySpaceChange(currentSpace: 3, newSpace: 334, spaceOfDisplay: map) == .flip,
            "cross-display focus move classifies as a flip"
        )
        check(
            SpaceSight.classifySpaceChange(currentSpace: 334, newSpace: 3, spaceOfDisplay: map) == .flip,
            "flip classification is symmetric"
        )
        check(
            SpaceSight.classifySpaceChange(currentSpace: 3, newSpace: 4, spaceOfDisplay: map) == .switch,
            "same-display Space switch classifies as a switch"
        )
        check(
            SpaceSight.classifySpaceChange(currentSpace: 3, newSpace: 334, spaceOfDisplay: [1: 3]) == .switch,
            "unmapped incoming Space classifies as a switch"
        )
        check(
            SpaceSight.classifySpaceChange(currentSpace: nil, newSpace: 334, spaceOfDisplay: map) == .switch,
            "no current Space classifies as a switch"
        )
        check(
            SpaceSight.writeAllowed(recordSpace: 334, recordDisplaySpace: 334, activeSpace: 3),
            "window on a visible non-focused display stays writable"
        )
        check(
            !SpaceSight.writeAllowed(recordSpace: 4, recordDisplaySpace: 3, activeSpace: 3),
            "a dragged-off Space tag stays foreign for its display"
        )
        check(
            SpaceSight.writeAllowed(recordSpace: nil, recordDisplaySpace: 334, activeSpace: 3),
            "untagged records stay writable (unknown is not foreign)"
        )
        check(
            !SpaceSight.writeAllowed(recordSpace: 334, recordDisplaySpace: nil, activeSpace: 3),
            "unmapped display falls back to the active-Space gate"
        )
    }

    mutating func spacePruneRules() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let policy = LayoutPolicy(visibleColumns: 2)
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        engine.activeSpaceID = 7
        for id in [WindowId(1), WindowId(2)] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: "Test",
                    title: "",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        engine.catalog.records[WindowId(1)]?.spaceID = 7
        engine.catalog.records[WindowId(2)]?.spaceID = 8
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(1), nil, policy: policy)
        Model.insert(&workspace.state, WindowId(2), nil, policy: policy)
        engine.focusedWindowID = WindowId(2)

        engine.pruneForeignWindows()
        check(
            engine.tiledAssignment(of: WindowId(1)) != nil,
            "active-Space window keeps its membership"
        )
        check(
            engine.tiledAssignment(of: WindowId(2)) == nil,
            "foreign-Space window loses its membership"
        )
        check(engine.focusedWindowID == nil, "foreign focus clears on prune")
        check(
            engine.catalog.records[WindowId(2)] != nil,
            "foreign record stays in the catalog (the window is alive)"
        )
    }

    mutating func workspaceGhostLandingPrune() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let policy = LayoutPolicy(visibleColumns: 2)

        func freshEngine() -> (Engine, WindowId) {
            let engine = Self.isolatedEngine(config: config, monitors: [monitor])
            let element = AXUIElementCreateSystemWide()
            let id = WindowId(1)
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: "Test",
                    title: "",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
            let workspace = engine.store.workspaces(for: monitor.id)[0]
            Model.insert(&workspace.state, id, nil, policy: policy)
            engine.focusedWindowID = id
            return (engine, id)
        }

        for follow in [false, true] {
            let (engine, _) = freshEngine()
            engine.store.selectWorkspace(id: 2, for: monitor.id)
            engine.moveNodeToWorkspace(target: .id(2), follow: follow)
            check(
                engine.store.workspaceIDs(for: monitor.id) == [2],
                "moving the last window onto the active workspace destroys the emptied source (follow=\(follow))"
            )
        }

        do {
            let (engine, id) = freshEngine()
            engine.store.selectWorkspace(id: 2, for: monitor.id)
            engine.focusedWindowID = nil
            engine.windowDestroyedNow(id)
            check(
                engine.store.workspaceIDs(for: monitor.id) == [2],
                "closing an inactive workspace's last window destroys the workspace"
            )
        }

        do {
            let (engine, id) = freshEngine()
            engine.store.selectWorkspace(id: 2, for: monitor.id)
            let source = engine.store.workspace(id: 1, for: monitor.id)!
            Model.remove(&source.state, id, policy: policy)
            engine.deferred.prunes.insert(monitor.id)
            engine.relayout(monitor: monitor, animated: false)
            check(
                engine.store.workspaceIDs(for: monitor.id) == [2]
                    && engine.deferred.prunes.isEmpty,
                "an instant publication inherits and drains a pending landing prune"
            )
        }

        do {
            let (engine, id) = freshEngine()
            engine.store.selectWorkspace(id: 2, for: monitor.id)
            let source = engine.store.workspace(id: 1, for: monitor.id)!
            Model.remove(&source.state, id, policy: policy)
            let snapshot = engine.snapshotForPersistence()
            check(
                snapshot.monitors.first?.workspaces.map(\.id) == [2]
                    && StatePersistence.isValid(snapshot),
                "the snapshot writes the pruned projection, not the ghost"
            )
        }
        FocusController.cancelPendingFocus()
    }

    mutating func foreignPruneDestroysTheEmptiedInactiveWorkspace() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let kept = Self.isolatedRecord(993_640, on: monitor, space: 7)
        let foreign = Self.isolatedRecord(993_641, on: monitor, space: 8)
        let records = [kept, foreign]
        let ids = Set(records.map(\.windowID))
        for record in records { engine.catalog.register(record) }
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: [:], discovered: [],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: ids, listed: ids)
        }
        let active = engine.store.workspace(id: 1, for: monitor.id)!
        let emptied = engine.store.ensureWorkspace(id: 2, for: monitor.id)!
        Model.insert(&active.state, kept.windowID, nil, policy: engine.modelPolicy())
        Model.insert(&emptied.state, foreign.windowID, nil, policy: engine.modelPolicy())
        check(
            engine.store.workspaceIDs(for: monitor.id) == [1, 2]
                && engine.assignment(of: foreign.windowID)?.index == 1,
            "fixture: the foreign window is the only member of the inactive workspace"
        )

        engine.fullReconcile()

        check(
            engine.assignment(of: foreign.windowID) == nil,
            "the reconcile prunes a window whose native Space left the installed context"
        )
        check(
            engine.store.workspaceIDs(for: monitor.id) == [1],
            "the foreign prune's emptied inactive workspace is destroyed "
                + "(list=\(engine.store.workspaceIDs(for: monitor.id)))"
        )
        check(
            engine.store.activeWorkspace(for: monitor.id)?.id == 1
                && active.state.columns == [[kept.windowID]],
            "the landing prune leaves the active workspace untouched"
        )
        FocusController.cancelPendingFocus()
    }
}

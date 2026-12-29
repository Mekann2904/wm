import Foundation
import WmCore
import WmKernel

extension SelfTest {
    mutating func sharedSpaceBatchPreservesBothHibernatedProjections() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 7]
        let oldA = engine.store.activeWorkspace(for: a.id)!
        let oldB = engine.store.activeWorkspace(for: b.id)!
        let recordA = Self.isolatedRecord(993_810, on: a, space: 7)
        let recordB = Self.isolatedRecord(993_820, on: b, space: 7)
        for record in [recordA, recordB] { engine.catalog.register(record) }
        oldA.state.columns = [[recordA.windowID]]
        oldB.state.columns = [[recordB.windowID]]
        func snapshot(_ id: Int) -> SpaceSight.Snapshot {
            .init(displays: [a.id: .init(id: id, isUserSpace: true),
                b.id: .init(id: id, isUserSpace: true)], focusedSpace: id, separateSpaces: false)
        }
        let payload: [[String: Any]] = [[
            "Display Identifier": "Main", "Current Space": ["ManagedSpaceID": 9],
            "Spaces": [["ManagedSpaceID": 7, "type": 0], ["ManagedSpaceID": 9, "type": 0]]
        ]]
        guard let switched = SpaceSight.decodeSnapshot(
            payload, monitors: [a, b], separateSpaces: false, focusedSpace: 9
        ) else { check(false, "shared desktop list decodes"); return }
        engine.commitSpaceSnapshot(switched)
        // The last scan still shows the desktop sliding out.
        recordA.offScreen = false
        recordB.offScreen = false
        check(engine.reclaimVisibleSpaceContexts().isEmpty,
              "outgoing windows cannot merge a still-listed desktop into its neighbour")
        check(engine.spaceOfDisplay == [a.id: 9, b.id: 9]
              && !engine.canPublish(recordA, to: a.id) && !engine.canPublish(recordB, to: b.id),
              "shared native switch revokes both outgoing publication destinations")
        engine.commitSpaceSnapshot(snapshot(7))
        check(engine.store.activeWorkspace(for: a.id) === oldA && engine.store.activeWorkspace(for: b.id) === oldB
              && oldA.state.columns == [[recordA.windowID]] && oldB.state.columns == [[recordB.windowID]],
              "shared round trip restores distinct per-display workspace objects without double ownership")
    }

    mutating func managedDisplaySnapshotDecoding() {
        let uuidA = "00000000-0000-0000-0000-000000000001"
        let uuidB = "00000000-0000-0000-0000-000000000002"
        let a = MonitorInfo(id: 901, workArea: Box(width: 1000, height: 800),
                            frame: Box(width: 1000, height: 800), uuid: uuidA)
        let b = MonitorInfo(id: 902, workArea: Box(x: 1000, width: 1000, height: 800),
                            frame: Box(x: 1000, width: 1000, height: 800), uuid: uuidB)
        func display(_ uuid: String, _ id: Int, type: Int = 0, spaceUUID: String? = nil) -> [String: Any] {
            var space: [String: Any] = ["ManagedSpaceID": id, "type": type]
            if let spaceUUID { space["uuid"] = spaceUUID }
            return ["Display Identifier": uuid, "Current Space": ["ManagedSpaceID": id],
                    "Spaces": [space]]
        }
        let high = 4_294_967_297
        let payload = [display(uuidA, high), display(uuidB, 8, type: 4)]
        let separate = SpaceSight.decodeSnapshot(payload, monitors: [a, b], separateSpaces: true, focusedSpace: high)
        check(separate?.displays[a.id]?.id == high, "managed snapshot preserves Space ids beyond Int32")
        check(separate?.displays[b.id]?.isUserSpace == false, "fullscreen/system Space is observed but not a tiling context")
        let main = SpaceSight.decodeSnapshot([display("Main", 7)], monitors: [a, b], separateSpaces: false, focusedSpace: 7)
        check(main?.displays == [a.id: .init(id: 7, isUserSpace: true), b.id: .init(id: 7, isUserSpace: true)],
              "confirmed shared Main group expands to all connected displays")
        let uuidShared = SpaceSight.decodeSnapshot([display(uuidA, 7)], monitors: [a], separateSpaces: false, focusedSpace: 7)
        check(uuidShared?.displays[a.id]?.id == 7, "shared mode accepts the UUID form measured on one physical display")
        check(SpaceSight.decodeSnapshot([display(uuidA, 7), display(uuidB, 8)], monitors: [a, b],
              separateSpaces: false, focusedSpace: 7) == nil, "contradictory shared display Spaces are not guessed away")
        check(SpaceSight.decodeSnapshot([display("Main", 7)], monitors: [a, b],
              separateSpaces: true, focusedSpace: 7) == nil, "Main cannot authorize separate-Space display owners")
        check(SpaceSight.decodeSnapshot([display(uuidA, 7)], monitors: [a, b],
              separateSpaces: true, focusedSpace: 7) == nil, "incomplete separate-display observation stays unknown")
        check(SpaceSight.decodeSnapshot([display(uuidA, 7), display(uuidA, 7)], monitors: [a],
              separateSpaces: true, focusedSpace: 7) == nil, "duplicate display identities are rejected")
        var malformed = display(uuidA, 7)
        malformed["Current Space"] = ["ManagedSpaceID": true]
        check(SpaceSight.decodeSnapshot([malformed], monitors: [a], separateSpaces: true, focusedSpace: 7) == nil,
              "boolean/invalid Space identity cannot authorize a context")
        malformed = display(uuidA, 7)
        malformed["Spaces"] = [["ManagedSpaceID": 8, "type": 0]]
        check(SpaceSight.decodeSnapshot([malformed], monitors: [a], separateSpaces: true, focusedSpace: 7) == nil,
              "current Space must exist exactly once in the managed list")
        let spaceUUID = "11111111-2222-3333-4444-555555555555"
        let identified = SpaceSight.decodeSnapshot([display(uuidA, 7, spaceUUID: spaceUUID)],
            monitors: [a], separateSpaces: true, focusedSpace: 7)
        check(identified?.displays[a.id]?.uuid == spaceUUID,
              "managed snapshot keeps the Space UUID that outlives its ManagedSpaceID")
    }

    mutating func sameSpaceUUIDKeepsContextAcrossManagedSpaceIDChange() {
        let monitor = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000001"
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 35
        engine.spaceOfDisplay = [monitor.id: 35]
        engine.spaceUUIDOfDisplay = [monitor.id: "11111111-2222-3333-4444-555555555555"]
        engine.stateWriter = StateWriter { _ in true }
        let resident = Self.isolatedRecord(997_401, on: monitor, space: 35)
        resident.offScreen = false
        engine.catalog.register(resident)
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[resident.windowID]], focused: resident.windowID)
        engine.focusedWindowID = resident.windowID

        engine.commitSpaceSnapshot(.init(
            displays: [monitor.id: .init(id: 44, isUserSpace: true,
                uuid: "11111111-2222-3333-4444-555555555555")],
            focusedSpace: 44, separateSpaces: true))
        check(engine.spaceOfDisplay[monitor.id] == 44 && engine.activeSpaceID == 44,
              "a changed ManagedSpaceID with the same Space UUID updates the display and active Space ids")
        check(engine.store.activeWorkspace(for: monitor.id) === workspace
              && workspace.state.columns == [[resident.windowID]],
              "same-Space id reuse keeps the installed workspaces instead of installing an empty context")
        check(resident.spaceID == 44 && engine.belongsToActiveSpace(resident),
              "same-Space id reuse retags its windows to the new id")
        check(engine.spaceContexts.isEmpty,
              "same-Space id reuse does not archive a hibernated context")

        engine.commitSpaceSnapshot(.init(
            displays: [monitor.id: .init(id: 55, isUserSpace: true,
                uuid: "22222222-3333-4444-5555-666666666666")],
            focusedSpace: 55, separateSpaces: true))
        let archived = engine.spaceContexts[Engine.SpaceContextKey(
            monitor: monitor.id, space: 44, uuid: monitor.uuid)]
        check(engine.spaceOfDisplay[monitor.id] == 55
              && engine.store.activeWorkspace(for: monitor.id) !== workspace,
              "a different Space UUID still switches and installs a fresh context")
        check(archived?.workspaces.workspaces.contains { $0 === workspace } == true
              && resident.spaceID == 44,
              "a different Space UUID hibernates the outgoing context with its tagged windows")
    }

    mutating func aDirectSwitchDropsItsRememberedSpaceUUID() {
        let monitor = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000001"
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 10
        engine.spaceOfDisplay = [monitor.id: 10]
        engine.spaceUUIDOfDisplay = [monitor.id: "11111111-2222-3333-4444-555555555555"]
        engine.stateWriter = StateWriter { _ in true }
        let resident = Self.isolatedRecord(997_421, on: monitor, space: 10)
        resident.offScreen = false
        engine.catalog.register(resident)
        let first = engine.store.activeWorkspace(for: monitor.id)!
        first.state = WorkspaceState(columns: [[resident.windowID]], focused: resident.windowID)

        engine.commitSpaceChange(to: 20, on: monitor.id)
        check(engine.spaceOfDisplay[monitor.id] == 20 && engine.spaceUUIDOfDisplay[monitor.id] == nil,
              "a direct Space switch forgets the outgoing Space's UUID before any snapshot names the new one")

        engine.commitSpaceSnapshot(.init(
            displays: [monitor.id: .init(id: 20, isUserSpace: true,
                uuid: "22222222-3333-4444-5555-666666666666")],
            focusedSpace: 20, separateSpaces: true))
        let switched = engine.store.activeWorkspace(for: monitor.id)!
        let second = Self.isolatedRecord(997_422, on: monitor, space: 20)
        second.offScreen = false
        engine.catalog.register(second)
        switched.state = WorkspaceState(columns: [[second.windowID]], focused: second.windowID)

        engine.commitSpaceSnapshot(.init(
            displays: [monitor.id: .init(id: 21, isUserSpace: true,
                uuid: "22222222-3333-4444-5555-666666666666")],
            focusedSpace: 21, separateSpaces: true))
        check(engine.store.activeWorkspace(for: monitor.id) === switched
              && switched.state.columns == [[second.windowID]] && second.spaceID == 21
              && engine.spaceContexts[Engine.SpaceContextKey(
                monitor: monitor.id, space: 20, uuid: monitor.uuid)] == nil,
              "a direct switch does not turn the next same-Space id reissue into another switch")
    }

    mutating func aRuntimeDisplayIdChangeKeepsItsSpaceUUIDForRemaps() {
        let uuid = "00000000-0000-0000-0000-000000000001"
        let spaceUUID = "11111111-2222-3333-4444-555555555555"
        let monitor = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800), uuid: uuid
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 35
        engine.spaceOfDisplay = [monitor.id: 35]
        engine.spaceUUIDOfDisplay = [monitor.id: spaceUUID]
        engine.stateWriter = StateWriter { _ in true }
        let resident = Self.isolatedRecord(997_431, on: monitor, space: 35)
        resident.offScreen = false
        engine.catalog.register(resident)
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[resident.windowID]], focused: resident.windowID)
        engine.focusedWindowID = resident.windowID

        let moved = MonitorInfo(id: 903, workArea: monitor.workArea, frame: monitor.frame, uuid: uuid)
        _ = engine.updateDisplayContexts(to: [moved])
        check(engine.spaceUUIDOfDisplay == [moved.id: spaceUUID],
              "a runtime display id change carries the Space UUID to the new monitor id")
        engine.commitSpaceSnapshot(.init(
            displays: [moved.id: .init(id: 44, isUserSpace: true, uuid: spaceUUID)],
            focusedSpace: 44, separateSpaces: true))
        check(engine.store.activeWorkspace(for: moved.id) === workspace
              && workspace.state.columns == [[resident.windowID]]
              && resident.spaceID == 44 && engine.spaceContexts.isEmpty,
              "the carried Space UUID keeps the context across a later ManagedSpaceID reissue")
    }

    mutating func visibleStaleContextRejoinsActiveDisplaySpace() {
        let monitor = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000001"
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 44
        engine.spaceOfDisplay = [monitor.id: 44]
        engine.stateWriter = StateWriter { _ in true }
        let fresh = Self.isolatedRecord(997_501, on: monitor, space: 44)
        fresh.offScreen = false
        let vivaldi = Self.isolatedRecord(997_502, on: monitor, space: 35)
        vivaldi.offScreen = false
        let parked = Self.isolatedRecord(997_503, on: monitor, space: 35)
        parked.offScreen = false
        parked.frame = engine.parker.parkedFrame(windowSize: (400, 400), monitor: monitor,
                                               corner: .bottomRight)
        let ghost = WindowId(997_504)
        for record in [fresh, vivaldi, parked] { engine.catalog.register(record) }
        let active = engine.store.activeWorkspace(for: monitor.id)!
        active.state = WorkspaceState(columns: [[fresh.windowID]], focused: fresh.windowID)
        let oldActive = Workspace(id: 4)
        oldActive.state = WorkspaceState(columns: [[vivaldi.windowID], [ghost]], focused: vivaldi.windowID)
        let oldParked = Workspace(id: 2)
        oldParked.state = WorkspaceState(columns: [[parked.windowID]], focused: parked.windowID)
        let key = Engine.SpaceContextKey(monitor: monitor.id, space: 35, uuid: monitor.uuid)
        engine.spaceContexts[key] = Engine.SpaceContextBox(
            workspaces: WorkspaceStore.MonitorContext(
                workspaces: [oldParked, oldActive], activeIndex: 1, nextID: 4),
            monitorFrame: monitor.frame,
            focusedWindowID: vivaldi.windowID,
            pinnedPlacements: [:],
            floatingDispositions: [:],
            region: nil,
            regionWidth: nil,
            ownedWindows: []
        )
        check(engine.hibernatedWindowIDs.contains(vivaldi.windowID), "fixture: old Space windows start hibernated")
        engine.reclaimVisibleSpaceContexts()
        check(engine.spaceContexts[key] == nil,
              "a stale Space context whose live windows are visible on the active Space is removed")
        check(vivaldi.spaceID == 44 && parked.spaceID == 44
              && engine.belongsToActiveSpace(vivaldi) && engine.belongsToActiveSpace(parked),
              "windows moved into the active Space are retagged and belong to it")
        check(engine.hibernatedWindowIDs.isEmpty,
              "reclaimed windows are no longer hibernated; absent members are dropped")
        check(active.state.columns == [[fresh.windowID], [vivaldi.windowID]],
              "the stale context's active visible member joins the current active workspace")
        check(engine.assignment(of: vivaldi.windowID)?.monitor == monitor.id
              && engine.tiledAssignment(of: vivaldi.windowID)?.index == engine.store.activeWorkspaceIndex(for: monitor.id),
              "the reclaimed window is assigned to the active display workspace")
        let kept = engine.store.workspace(id: 2, for: monitor.id)
        check(kept?.state.columns == [[parked.windowID]],
              "the stale context's inactive workspace returns with its parked member")

        let hidden = Self.isolatedRecord(997_511, on: monitor, space: 35)
        hidden.offScreen = true
        engine.catalog.register(hidden)
        let hiddenKey = Engine.SpaceContextKey(monitor: monitor.id, space: 35, uuid: monitor.uuid)
        let hiddenWorkspace = Workspace(id: 3)
        hiddenWorkspace.state = WorkspaceState(columns: [[hidden.windowID]], focused: hidden.windowID)
        engine.spaceContexts[hiddenKey] = Engine.SpaceContextBox(
            workspaces: WorkspaceStore.MonitorContext(
                workspaces: [hiddenWorkspace], activeIndex: 0, nextID: 3),
            monitorFrame: monitor.frame,
            focusedWindowID: hidden.windowID,
            pinnedPlacements: [:],
            floatingDispositions: [:],
            region: nil,
            regionWidth: nil,
            ownedWindows: []
        )
        engine.reclaimVisibleSpaceContexts()
        check(engine.spaceContexts[hiddenKey] != nil && hidden.spaceID == 35,
              "a genuinely hidden archived Space is not reclaimed as visible")
    }

    /// A grid-on context archived on a display that has since moved merges into a grid-off
    /// workspace with every member floating where it is: the live frames are already in the
    /// display's current coordinates, unlike the archived ones.
    mutating func reclaimedGridOffContextKeepsVisibleFloatsWhereTheyAre() {
        let monitor = MonitorInfo(
            id: 921, workArea: Box(x: 100_500, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_500, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000003"
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 44
        engine.spaceOfDisplay = [monitor.id: 44]
        engine.stateWriter = StateWriter { _ in true }
        let member = Self.isolatedRecord(998_601, on: monitor, space: 35)
        member.offScreen = false
        member.frame = Box(x: 100_100, y: 60, width: 400, height: 300)
        engine.catalog.register(member)
        let active = engine.store.activeWorkspace(for: monitor.id)!
        active.grid = .off(kept: WorkspaceState())
        let archived = Workspace(id: 4)
        archived.state = WorkspaceState(columns: [[member.windowID]], focused: member.windowID)
        let key = Engine.SpaceContextKey(monitor: monitor.id, space: 35, uuid: monitor.uuid)
        engine.spaceContexts[key] = Engine.SpaceContextBox(
            workspaces: WorkspaceStore.MonitorContext(
                workspaces: [archived], activeIndex: 0, nextID: 5),
            monitorFrame: Box(x: 100_000, y: 0, width: 1000, height: 800),
            focusedWindowID: member.windowID,
            pinnedPlacements: [:],
            floatingDispositions: [:],
            region: nil,
            regionWidth: nil,
            ownedWindows: []
        )
        engine.reclaimVisibleSpaceContexts()
        check(engine.spaceContexts[key] == nil,
              "fixture: the stale context is reclaimed")
        check(active.floating[member.windowID] == member.frame,
              "a visible member of a reclaimed grid-on context floats where it is on a grid-off workspace, not shifted by the display's move (floating \(active.floating[member.windowID].map(String.init(describing:)) ?? "nil"), frame \(member.frame))")
    }

    mutating func destroyedWindowLeavesArchivedSpaceContext() {
        let monitor = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000001"
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let gone = Self.isolatedRecord(997_601, on: monitor, space: 35)
        engine.catalog.register(gone)
        let workspace = Workspace(id: 4)
        workspace.state = WorkspaceState(columns: [[gone.windowID]], focused: gone.windowID)
        let key = Engine.SpaceContextKey(monitor: monitor.id, space: 35, uuid: monitor.uuid)
        engine.spaceContexts[key] = Engine.SpaceContextBox(
            workspaces: WorkspaceStore.MonitorContext(
                workspaces: [workspace], activeIndex: 0, nextID: 4),
            monitorFrame: monitor.frame,
            focusedWindowID: gone.windowID,
            pinnedPlacements: [gone.windowID: Engine.PinnedPlacement(monitor: monitor.id, frame: gone.frame)],
            floatingDispositions: [gone.windowID: .userFloating],
            region: nil,
            regionWidth: nil,
            ownedWindows: [gone.windowID]
        )
        engine.forgetWindow(gone.windowID)
        let box = engine.spaceContexts[key]
        check(box?.workspaces.workspaces.first?.state.columns.isEmpty == true
              && workspace.state.focused == nil,
              "destroying a window removes it from archived Space contexts too")
        check(!engine.hibernatedWindowIDs.contains(gone.windowID),
              "an archived context cannot keep a destroyed window hibernated")
    }

    mutating func unknownTopologyPreservesModelsWithoutAuthorizingWork() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        let record = Self.isolatedRecord(993_610, on: a, space: 7)
        record.offScreen = false
        engine.catalog.register(record)
        let source = engine.store.activeWorkspace(for: a.id)!
        let neighbour = engine.store.activeWorkspace(for: b.id)!
        source.state = WorkspaceState(columns: [[record.windowID]])
        let before = source.state
        Self.scriptedPlatform(of: engine).spaces = { _ in nil }
        engine.sessionSpaceDidChange()
        engine.pruneForeignWindows()
        engine.switchToWorkspace(target: .id(3), monitorID: a.id)
        engine.pan(monitorID: a.id, direction: 1)
        engine.applyFrame(record.windowID, record.frame, on: a.id)
        check(source.state == before && engine.store.activeWorkspace(for: a.id) === source
              && engine.store.activeWorkspace(for: b.id) === neighbour && engine.store.workspaceIDs(for: a.id) == [1],
              "unknown topology suspends commands without pruning, switching or changing either model")
        check(engine.lastApplied[record.windowID] == nil && !engine.requestFocus(record.windowID).didApply,
              "unknown multi-display topology cannot authorize frame or focus writes")
        let known = SpaceSight.Snapshot(displays: [a.id: .init(id: 7, isUserSpace: true),
            b.id: .init(id: 8, isUserSpace: true)], focusedSpace: 7, separateSpaces: true)
        record.offScreen = true
        Self.scriptedPlatform(of: engine).spaces = { _ in known }
        engine.sessionSpaceDidChange()
        check(engine.suspendedDisplays.isEmpty && engine.store.activeWorkspace(for: a.id) === source,
              "valid same-owner observation resumes the retained projection rather than rebuilding it")
    }

    mutating func suspendedCauseRules() {
        let a = Self.isolatedDisplay(911, x: 930_000)
        let b = Self.isolatedDisplay(912, x: 931_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        var observed = SpaceSight.Snapshot(displays: [
            a.id: .init(id: 7, isUserSpace: true),
            b.id: .init(id: 9, isUserSpace: true),
        ], focusedSpace: 7, separateSpaces: true)
        Self.scriptedPlatform(of: engine).spaces = { _ in observed }
        engine.sessionSpaceDidChange()
        check(
            engine.suspendedDisplays.cause(of: b.id) == .awaitingConfirmation,
            "an unconfirmed observation suspends its display awaiting confirmation"
        )
        engine.spaceChangeConfirmTimer?.fire()
        check(
            engine.suspendedDisplays.isEmpty,
            "a confirmed user space resumes every display"
        )
        observed = SpaceSight.Snapshot(displays: [
            a.id: .init(id: 7, isUserSpace: true),
            b.id: .init(id: 9, isUserSpace: false),
        ], focusedSpace: 7, separateSpaces: true)
        engine.sessionSpaceDidChange()
        check(
            engine.suspendedDisplays.cause(of: b.id) == .nonUserSpace,
            "a full-screen space suspends its display for the non-user space"
        )
        check(
            !engine.suspendedDisplays.hasUnknownTopology,
            "a known full-screen space is not an unknown topology"
        )
        let saves = SelfTestCounter()
        engine.stateWriter = StateWriter { _ in
            _ = saves.next()
            return true
        }
        engine.persistStateNow()
        check(saves.value == 1, "a known suspended cause still saves the state")
        observed = SpaceSight.Snapshot(displays: [
            a.id: .init(id: 7, isUserSpace: true),
            b.id: .init(id: 9, isUserSpace: true),
        ], focusedSpace: 7, separateSpaces: true)
        Self.scriptedPlatform(of: engine).spaces = { _ in nil }
        engine.sessionSpaceDidChange()
        check(
            engine.suspendedDisplays.cause(of: a.id) == .unknownTopology,
            "an unreadable topology names the unknown topology for every display"
        )
        engine.persistStateNow()
        check(saves.value == 1, "an unknown topology blocks the save")

        // Both displays full screen: the same membership as the unknown topology, so only the
        // cause tells that the observation is settled now.
        observed = SpaceSight.Snapshot(displays: [
            a.id: .init(id: 7, isUserSpace: false),
            b.id: .init(id: 9, isUserSpace: false),
        ], focusedSpace: 7, separateSpaces: true)
        Self.scriptedPlatform(of: engine).spaces = { _ in observed }
        engine.sessionSpaceDidChange()
        check(
            engine.suspendedDisplays.cause(of: a.id) == .nonUserSpace
                && engine.suspendedDisplays.cause(of: b.id) == .nonUserSpace
                && !engine.suspendedDisplays.hasUnknownTopology,
            "a settled observation names the known non-user cause on every display it suspends"
        )
        engine.persistStateNow()
        check(saves.value == 2, "a display whose cause settled saves the state again")
    }

    /// A mutation re-reads the topology before it changes anything, from the moment the kernel's
    /// Space tracking has started; before it there is no observation to check against.
    mutating func aMutationReReadsTheTopologyOnceTrackingHasStarted() {
        let a = Self.isolatedDisplay(919, x: 934_000)
        let b = Self.isolatedDisplay(920, x: 935_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        var observed = SpaceSight.Snapshot(displays: [
            a.id: .init(id: 7, isUserSpace: true),
            b.id: .init(id: 8, isUserSpace: true),
        ], focusedSpace: 7, separateSpaces: true)
        var spaceAsks = 0
        Self.scriptedPlatform(of: engine).spaces = { _ in
            spaceAsks += 1
            return observed
        }
        let asksAtBirth = spaceAsks
        _ = engine.pan(monitorID: a.id, direction: 1)
        check(spaceAsks == asksAtBirth, "before the Space tracking starts, a mutation reads no topology")
        engine.startSpaceTracking()
        check(
            engine.spaceOfDisplay == [a.id: 7, b.id: 8],
            "startSpaceTracking commits the topology it reads"
        )
        let asksWhenStarted = spaceAsks
        observed = SpaceSight.Snapshot(displays: [
            a.id: .init(id: 7, isUserSpace: true),
            b.id: .init(id: 11, isUserSpace: true),
        ], focusedSpace: 7, separateSpaces: true)
        _ = engine.pan(monitorID: a.id, direction: 1)
        check(
            spaceAsks > asksWhenStarted
                && engine.suspendedDisplays.cause(of: b.id) == .awaitingConfirmation,
            "once the tracking has started, a mutation re-reads the topology first"
        )
        engine.spaceChangeConfirmTimer?.invalidate()
        engine.spaceChangeConfirmTimer = nil
    }

    mutating func topologyConfirmationKeepsItsDeadlineAndRejectsFlaps() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        var observed = 9
        Self.scriptedPlatform(of: engine).spaces = { _ in SpaceSight.Snapshot(displays: [
            a.id: .init(id: 7, isUserSpace: true), b.id: .init(id: observed, isUserSpace: true)
        ], focusedSpace: 7, separateSpaces: true) }
        engine.sessionSpaceDidChange()
        let first = engine.spaceChangeConfirmTimer
        engine.sessionSpaceDidChange()
        first?.fire()
        check(engine.spaceOfDisplay[b.id] == 9, "repeated identical observations do not postpone the pending switch")
        observed = 10
        engine.sessionSpaceDidChange()
        observed = 11
        engine.spaceChangeConfirmTimer?.fire()
        check(engine.spaceOfDisplay[b.id] == 9 && engine.suspendedDisplays.contains(b.id),
              "nonmatching confirmation cannot install or write through a flapping topology")
        check(engine.spaceChangeConfirmTimer != nil,
              "a refused confirmation re-arms its own check: no display stays suspended until a notice or a command comes (timer \(engine.spaceChangeConfirmTimer == nil ? "nil" : "armed"))")
        engine.spaceChangeConfirmTimer?.fire()
        check(engine.spaceOfDisplay[b.id] == 11 && !engine.suspendedDisplays.contains(b.id),
              "the re-armed confirmation installs the owner that stayed stable")
        engine.sessionSpaceDidChange()
        engine.spaceChangeConfirmTimer?.fire()
        check(engine.spaceOfDisplay[b.id] == 11 && !engine.suspendedDisplays.contains(b.id),
              "the later stable full observation installs the actual owner")
    }

    mutating func twoSwitchesInsideTheConfirmWindowResumeOnTheSecondTimersOwnFire() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        var observed = 9
        SelfTest.scriptedPlatform(of: engine).spaces = { _ in SpaceSight.Snapshot(displays: [
            a.id: .init(id: 7, isUserSpace: true), b.id: .init(id: observed, isUserSpace: true)
        ], focusedSpace: 7, separateSpaces: true) }
        engine.sessionSpaceDidChange()
        let first = engine.spaceChangeConfirmTimer
        check(first != nil && engine.suspendedDisplays.cause(of: b.id) == .awaitingConfirmation,
              "two-switch fixture: the first switch suspends its display with a timer armed")
        engine.sessionSpaceDidChange()
        check(first?.isValid == true,
              "a repeat notice of the same switch leaves the armed timer to confirm it")
        observed = 10
        engine.sessionSpaceDidChange()
        check(first?.isValid == false,
              "a second switch inside the confirm window retires the first timer instead of leaving it to return")
        engine.spaceChangeConfirmTimer?.fire()
        check(engine.spaceOfDisplay[b.id] == 10 && !engine.suspendedDisplays.contains(b.id),
              "the second switch confirms on its own timer and the display resumes (space \(String(describing: engine.spaceOfDisplay[b.id])), suspended \(engine.suspendedDisplays.ids.sorted()))")
        check(engine.spaceChangeConfirmTimer == nil && !engine.suspendedDisplays.contains(b.id),
              "two-switch fixture: no timer is left armed after the confirmation")
    }
}

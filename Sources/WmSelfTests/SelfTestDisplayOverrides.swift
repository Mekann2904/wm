@testable import WmCore
import ApplicationServices
import Foundation

extension SelfTest {
    private func overrideDisplay(_ id: MonitorId, uuid: String, x: Double) -> MonitorInfo {
        MonitorInfo(
            id: id, workArea: Box(x: x, y: 0, width: 1000, height: 800),
            frame: Box(x: x, y: 0, width: 1000, height: 800), backingScale: 2, uuid: uuid
        )
    }

    private mutating func overridesEngine(_ a: MonitorInfo, _ b: MonitorInfo) -> Engine {
        var config = Config()
        config.visibleColumns = 3
        config.innerGap = 8
        config.outerGap = 8
        config.panel.widthFraction = 0.25
        config.panel.apps = [
            Config.PanelAppConfig(bundleIdentifier: "", ownerName: "Vivaldi", titleContains: "", launchArgument: "")
        ]
        let engine = Self.isolatedEngine(config: config, monitors: [a, b])
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.activeSpaceID = 8
        engine.stateWriter = StateWriter { _ in true }

        let element = AXUIElementCreateSystemWide()
        let dock = WindowRecord(
            windowID: WindowId(996_001), pid: 111, element: element, appElement: element,
            ownerName: "Vivaldi", title: "", classification: .tiled,
            frame: Box(x: 742, y: 8, width: 250, height: 784)
        )
        dock.spaceID = 7
        engine.catalog.register(dock)
        dock.frame = Box(x: 392, y: 8, width: 600, height: 784)
        check(
            Self.claimScriptedRegion(engine, 
                monitor: a.id, width: 600, selected: dock.windowID, windows: [dock.windowID]) != nil,
            "fixture: the region's owner claims with its window"
        )
        Self.scriptedRegion(of: engine).widthsByDisplay[a.display] = 600
        engine.setColumns(.count(4), monitorID: a.id)

        check(engine.visibleColumns(on: a.id) == 4, "fixture: the density override is set")
        check(near((Self.scriptedRegion(of: engine).widthsByDisplay[a.display] ?? 0), 600), "fixture: the region width override is set")
        return engine
    }

    mutating func perDisplayOverridesFollowTheDisplay() {
        let uuidA = "00000000-0000-4000-8000-0000000A0A0A"
        let uuidB = "00000000-0000-4000-8000-0000000B0B0B"
        let a = overrideDisplay(901, uuid: uuidA, x: 0)
        let b = overrideDisplay(902, uuid: uuidB, x: 1000)
        let renamed = overrideDisplay(911, uuid: uuidA, x: 0)

        let identityChange = overridesEngine(a, b)
        _ = identityChange.updateDisplayContexts(to: [renamed, b])
        check(
            identityChange.visibleColumns(on: renamed.id) == 4,
            "density follows its display through a runtime id change"
        )
        check(
            near((Self.scriptedRegion(of: identityChange).widthsByDisplay[renamed.display] ?? 0), 600),
            "the region width follows its display through a runtime id change"
        )

        let sameID = overridesEngine(a, b)
        _ = sameID.updateDisplayContexts(to: [b])
        _ = sameID.updateDisplayContexts(to: [a, b])
        check(sameID.visibleColumns(on: a.id) == 4, "density survives an unplug and a same-id replug")
        check(
            near((Self.scriptedRegion(of: sameID).widthsByDisplay[a.display] ?? 0), 600),
            "the region width survives an unplug and a same-id replug"
        )

        let newID = overridesEngine(a, b)
        _ = newID.updateDisplayContexts(to: [b])
        _ = newID.updateDisplayContexts(to: [renamed, b])
        check(
            newID.visibleColumns(on: renamed.id) == 4,
            "density survives an unplug and a new-id replug"
        )
        check(
            near((Self.scriptedRegion(of: newID).widthsByDisplay[renamed.display] ?? 0), 600),
            "the region width survives an unplug and a new-id replug"
        )

        FocusController.cancelPendingFocus()
    }

    mutating func uuidlessDisplayLosesItsOverridesOnIDReissue() {
        let a = MonitorInfo(
            id: 901, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800), backingScale: 2
        )
        let b = overrideDisplay(902, uuid: "00000000-0000-4000-8000-0000000B0B0B", x: 1000)
        let engine = overridesEngine(a, b)
        check(engine.visibleColumns(on: a.id) == 4, "fixture: the UUID-less display carries a density")
        check(near((Self.scriptedRegion(of: engine).widthsByDisplay[a.display] ?? 0), 600), "fixture: the UUID-less display carries a region width")

        let returned = MonitorInfo(id: 911, workArea: a.workArea, frame: a.frame, backingScale: 2)
        _ = engine.updateDisplayContexts(to: [b, returned])
        check(
            engine.visibleColumns(on: returned.id) == 3,
            "a UUID-less display's density does not survive an id reissue"
        )
        check(
            Self.scriptedRegion(of: engine).widthsByDisplay[returned.display] == nil,
            "a UUID-less display's region width does not survive an id reissue"
        )

        FocusController.cancelPendingFocus()
    }

    mutating func reconnectedDisplayKeepsItsOverrides() {
        let uuidA = "00000000-0000-4000-8000-0000000A0A0A"
        let uuidB = "00000000-0000-4000-8000-0000000B0B0B"
        let a = overrideDisplay(901, uuid: uuidA, x: 0)
        let b = overrideDisplay(902, uuid: uuidB, x: 1000)
        let engine = overridesEngine(a, b)
        let window = Self.isolatedRecord(996_101, on: a, space: 7)
        window.offScreen = false
        engine.catalog.register(window)
        engine.store.activeWorkspace(for: a.id)!.state =
            WorkspaceState(columns: [[window.windowID]], focused: window.windowID)

        _ = engine.updateDisplayContexts(to: [b])
        check(
            engine.store.workspaces(for: b.id).contains { $0.graftedFrom == a.displayIdentity },
            "fixture: the retired display reclaims its grafted workspace"
        )

        let returned = overrideDisplay(911, uuid: uuidA, x: 0)
        _ = engine.updateDisplayContexts(to: [b, returned])
        engine.commitSpaceSnapshot(
            .init(
                displays: [
                    b.id: .init(id: 8, isUserSpace: true),
                    returned.id: .init(id: 7, isUserSpace: true),
                ],
                focusedSpace: 8, separateSpaces: true
            )
        )
        check(
            engine.visibleColumns(on: returned.id) == 4,
            "reclaim keeps the density of the display it returns to"
        )
        check(
            near((Self.scriptedRegion(of: engine).widthsByDisplay[returned.display] ?? 0), 600),
            "reclaim keeps the region width of the display it returns to"
        )

        FocusController.cancelPendingFocus()
    }

    mutating func dormantContextKeepsItsColumnDensity() {
        let uuidA = "00000000-0000-4000-8000-0000000A0A0A"
        let uuidB = "00000000-0000-4000-8000-0000000B0B0B"
        let a = overrideDisplay(901, uuid: uuidA, x: 0)
        let b = overrideDisplay(902, uuid: uuidB, x: 1000)
        let engine = overridesEngine(a, b)
        engine.nativeSpaceSession = "dormant-density-fixture"
        engine.commitSpaceChange(to: 9, on: a.id)
        _ = engine.updateDisplayContexts(to: [b])

        let path = NSTemporaryDirectory() + "mac-overflow-dormant-density-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let saved = StatePersistence.save(engine.snapshotForPersistence(), to: path)
            ? StatePersistence.load(from: path) : nil
        check(
            saved?.inactiveMonitors?.first { $0.displayUUID == uuidA }?.visibleColumns == 4,
            "a dormant display context keeps its column count"
        )
        FocusController.cancelPendingFocus()
    }

    mutating func dormantContextKeepsItsPageGroup() {
        let uuidA = "00000000-0000-4000-8000-0000000A0A0A"
        let uuidB = "00000000-0000-4000-8000-0000000B0B0B"
        let a = overrideDisplay(901, uuid: uuidA, x: 0)
        let b = overrideDisplay(902, uuid: uuidB, x: 1000)
        let engine = overridesEngine(a, b)
        let kept = (0..<4).map { WindowId(996_201 + $0) }
        let moved = WindowId(996_205)
        for id in kept {
            let record = Self.isolatedRecord(id, on: a, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let movedRecord = Self.isolatedRecord(moved, on: a, space: 9)
        movedRecord.offScreen = false
        engine.catalog.register(movedRecord)

        let workspace = engine.store.activeWorkspace(for: a.id)!
        workspace.state = WorkspaceState(columns: kept.map { [$0] } + [[moved]], focused: kept[0])
        _ = Model.groupVisiblePage(
            &workspace.state,
            policy: LayoutPolicy(visibleColumns: 4),
            geometry: Model.geometry(workspace.state, a.workArea, 0.25),
            viewport: 0,
            areaWidth: a.workArea.width
        )
        workspace.state.displayedPage = DisplayedPage(anchorWindow: kept[0], columnCount: 4)
        check(
            workspace.state.pageGroups.first?.columnShares.count == 4,
            "fixture: the workspace carries a four-column page group"
        )

        engine.nativeSpaceSession = "dormant-page-group-fixture"
        engine.commitSpaceChange(to: 9, on: a.id)
        _ = engine.updateDisplayContexts(to: [b])

        let saved = engine.snapshotForPersistence().inactiveMonitors?
            .first { $0.displayUUID == uuidA }?.workspaces.first?.state
        check(
            saved?.columns.count == 4,
            "the save reconcile drops the window that left the archived Space"
        )
        check(
            saved?.pageGroups.count == 1,
            "a dormant context keeps the page group its display's count allows"
        )
        check(
            saved?.displayedPage?.columnCount == 4,
            "a dormant context keeps the page its display's count allows"
        )
        FocusController.cancelPendingFocus()
    }
}

@testable import WmCore
import AppKit
import Foundation

extension SelfTest {
    mutating func auditVocabulary() {
        var fired = Set<Invariant>()
        var state = WorkspaceState()
        state.columns = [[0]]
        witness(.windowIdZero, state.audit(LayoutPolicy()), &fired)
        state = WorkspaceState()
        state.columns = [[7], [7]]
        witness(.duplicateWindowInState, state.audit(LayoutPolicy()), &fired)
        state = WorkspaceState()
        state.columns = [[7], []]
        witness(.emptyColumn, state.audit(LayoutPolicy()), &fired)
        state = WorkspaceState()
        state.columns = [[7, 8], [9, 10]]
        state.nextGroupId = 2
        state.pageGroups = [
            PageGroup(id: 1, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[0.5, 0.5]])
        ]
        witness(.groupsInvalid, state.audit(LayoutPolicy()), &fired)
        state = WorkspaceState()
        state.columns = [[7]]
        state.nextGroupId = 2
        state.pageGroups = [
            PageGroup(id: 1, firstColumn: Int.max, columnShares: [1], rowShares: [[]])
        ]
        witness(.groupsInvalid, Model.layoutShape(state), &fired)
        witness(.groupsInvalid, state.audit(LayoutPolicy()), &fired)
        state = WorkspaceState()
        state.columns = [[7]]
        state.displayedPage = DisplayedPage(anchorWindow: 7, columnCount: 2)
        witness(.displayedPageInvalid, state.audit(LayoutPolicy()), &fired)
        state = WorkspaceState()
        state.columns = [[7, 8]]
        state.nextGroupId = 1
        state.pageGroups = [
            PageGroup(id: 5, firstColumn: 0, columnShares: [1], rowShares: [[0.5, 0.5]])
        ]
        witness(.nextGroupIdNotAhead, state.audit(LayoutPolicy()), &fired)
        state = WorkspaceState()
        state.viewport = -1
        witness(.viewportNegative, state.audit(LayoutPolicy()), &fired)
        state = WorkspaceState()
        state.columns = [[7, 8]]
        state.nextGroupId = 1
        state.pageGroups = [
            PageGroup(id: 0, firstColumn: 0, columnShares: [1], rowShares: [[0.5, 0.5]])
        ]
        witness(.groupIdZero, state.audit(LayoutPolicy()), &fired)
        var workspace = Workspace(id: 1)
        workspace.state.columns = [[7]]
        workspace.floating = [7: Box(x: 0, y: 0, width: 10, height: 10)]
        witness(.floatingOverlapsTiled, workspace.audit(LayoutPolicy()), &fired)
        workspace = Workspace(id: 1)
        workspace.state.columns = [[7]]
        workspace.state.focused = 9
        witness(.focusedNotMember, workspace.audit(LayoutPolicy()), &fired)
        let pinFixture = Self.engineFixture(monitors: [Self.isolatedDisplay(901, x: 100_000)])
        pinFixture.store.activeWorkspace(for: 901)!.state.columns = [[7]]
        let provider = StaticLayoutPins()
        provider.pin = LayoutPin(window: 9, solitary: false, releasedByPan: false)
        pinFixture.pins.add(provider)
        witness(.pinNotMember, pinFixture.audit(), &fired)
        workspace = Workspace(id: 1)
        workspace.state.columns = [[7]]
        workspace.floating = [9: Box(x: 0, y: 0, width: -1, height: 10)]
        witness(.floatingFrameInvalid, workspace.audit(LayoutPolicy()), &fired)
        workspace = Workspace(id: 1)
        workspace.state.columns = [[7]]
        workspace.grid = .off(kept: WorkspaceState())
        witness(.gridOffTilesWorkspace, workspace.audit(LayoutPolicy()), &fired)
        workspace = Workspace(id: 1)
        workspace.grid = .off(kept: WorkspaceState(columns: [[7]]))
        witness(.keptColumnNotFloating, workspace.audit(LayoutPolicy()), &fired)

        let monitor = Self.isolatedDisplay(941, x: 940_000)
        let emptyStore = WorkspaceStore(monitors: [monitor])
        emptyStore.installContext(
            WorkspaceStore.MonitorContext(workspaces: [], activeIndex: 0, nextID: 1),
            for: monitor.id
        )
        witness(.noWorkspace, emptyStore.audit(), &fired)
        let invalidID = WorkspaceStore(monitors: [monitor])
        invalidID.installContext(
            WorkspaceStore.MonitorContext(
                workspaces: [Workspace(id: 0)], activeIndex: 0, nextID: 1),
            for: monitor.id
        )
        witness(.workspaceIdInvalid, invalidID.audit(), &fired)
        let duplicateIDs = WorkspaceStore(monitors: [monitor])
        duplicateIDs.installContext(
            WorkspaceStore.MonitorContext(
                workspaces: [Workspace(id: 1), Workspace(id: 1)], activeIndex: 0, nextID: 2),
            for: monitor.id
        )
        witness(.workspaceIdsNotUnique, duplicateIDs.audit(), &fired)
        let outOfRange = WorkspaceStore(monitors: [monitor])
        outOfRange.installContext(
            WorkspaceStore.MonitorContext(
                workspaces: [Workspace(id: 1)], activeIndex: 5, nextID: 1),
            for: monitor.id
        )
        witness(.activeIndexOutOfRange, outOfRange.audit(), &fired)
        let behind = WorkspaceStore(monitors: [monitor])
        behind.installContext(
            WorkspaceStore.MonitorContext(
                workspaces: [Workspace(id: 5)], activeIndex: 0, nextID: 1),
            for: monitor.id
        )
        witness(.nextWorkspaceIdBehind, behind.audit(), &fired)
        let duplicateMonitors = WorkspaceStore(monitors: [monitor, monitor])
        witness(.monitorIdsNotUnique, duplicateMonitors.audit(), &fired)
        let twoOwners = WorkspaceStore(monitors: [monitor])
        let first = Workspace(id: 1)
        first.state.columns = [[7]]
        let second = Workspace(id: 2)
        second.state.columns = [[8], [7]]
        twoOwners.installContext(
            WorkspaceStore.MonitorContext(
                workspaces: [first, second], activeIndex: 0, nextID: 2),
            for: monitor.id
        )
        witness(.windowInTwoWorkspaces, twoOwners.audit(), &fired)

        let engine = Self.engineFixture(monitors: [monitor])
        engine.focusedWindowID = 999
        witness(.focusedWindowNotMember, engine.audit(), &fired)
        let pinned = Self.engineFixture(monitors: [monitor])
        pinned.store.activeWorkspace(for: monitor.id)!.state.columns = [[7]]
        pinned.pinnedPlacements[7] = Engine.PinnedPlacement(
            monitor: monitor.id, frame: Box(x: 0, y: 0, width: 10, height: 10))
        witness(.pinnedOverlapsTiled, pinned.audit(), &fired)
        let panel = Self.engineFixture(monitors: [monitor])
        panel.store.activeWorkspace(for: monitor.id)!.state.columns = [[7]]
        _ = Self.claimScriptedRegion(panel, monitor: monitor.id, width: 250, selected: 7, windows: [7])
        witness(.panelOverlapsTiled, panel.audit(), &fired)
        let claimed = Self.engineFixture(monitors: [monitor])
        claimed.store.activeWorkspace(for: monitor.id)!.state.columns = [[7]]
        claimed.catalog.claimFloating(7, owner: "caps-overlay")
        witness(.claimedOverlapsTiled, claimed.audit(), &fired)
        let hibernated = Self.engineFixture(monitors: [monitor])
        hibernated.store.activeWorkspace(for: monitor.id)!.state.columns = [[7]]
        hibernated.spaceContexts[Engine.SpaceContextKey(monitor: monitor.id, space: 9)] =
            Self.auditBox(monitor: monitor, windows: [7])
        witness(.hibernatedAlsoLive, hibernated.audit(), &fired)
        let archived = Self.engineFixture(monitors: [monitor])
        archived.spaceContexts[Engine.SpaceContextKey(monitor: monitor.id, space: 8)] =
            Self.auditBox(monitor: monitor, windows: [8])
        archived.spaceContexts[Engine.SpaceContextKey(monitor: monitor.id, space: 9)] =
            Self.auditBox(monitor: monitor, windows: [8])
        witness(.archivedDuplicate, archived.audit(), &fired)
        let decision = Self.engineFixture(monitors: [monitor])
        decision.store.activeWorkspace(for: monitor.id)!.state.columns = [[7]]
        decision.deferred.regionHolds = [7]
        witness(.panelDecisionInStore, decision.audit(), &fired)
        let gridOff = Self.engineFixture(monitors: [monitor])
        let gridOffRecord = Self.isolatedRecord(993_950, on: monitor, space: 0)
        gridOffRecord.tilingMode = .gridOffFloating
        gridOff.catalog.register(gridOffRecord)
        gridOff.store.activeWorkspace(for: monitor.id)!.state.columns = [[gridOffRecord.windowID]]
        witness(.gridOffFloatOnTheGrid, gridOff.audit(), &fired)

        for invariant in Invariant.allCases {
            check(
                fired.contains(invariant),
                "audit witness \(invariant.rawValue) reached the checker"
            )
        }
    }

    mutating func auditTransients() {
        let monitor = Self.isolatedDisplay(942, x: 950_000)
        let rowOnly = Self.engineFixture(monitors: [monitor])
        rowOnly.store.activeWorkspace(for: monitor.id)!.state.columns = [[7]]
        check(rowOnly.audit().isEmpty, "row without a record is a legal transient")

        let recordOnly = Self.engineFixture(monitors: [monitor])
        recordOnly.catalog.register(Self.isolatedRecord(993_940, on: monitor, space: 0))
        check(recordOnly.audit().isEmpty, "record without a row is a legal transient")

        let applied = Self.engineFixture(monitors: [monitor])
        applied.lastApplied[7] = Box(x: 0, y: 0, width: 10, height: 10)
        check(applied.audit().isEmpty, "lastApplied without a record is a legal transient")

        let blindPin = Self.engineFixture(monitors: [monitor])
        blindPin.store.activeWorkspace(for: monitor.id)!.state.columns = [[7]]
        let stale = StaticLayoutPins()
        stale.pin = LayoutPin(window: 9, solitary: true, releasedByPan: true)
        blindPin.pins.add(stale)
        let previousBlind = SessionSight.blindOverride
        SessionSight.blindOverride = true
        check(blindPin.audit().isEmpty, "a stale pin while blind is a legal transient")
        SessionSight.blindOverride = previousBlind
        check(
            blindPin.audit().map { $0.invariant } == [.pinNotMember],
            "the same stale pin is a finding once sight returns"
        )

        let groups = Self.engineFixture(monitors: [monitor])
        let workspace = groups.store.activeWorkspace(for: monitor.id)!
        workspace.state.columns = [[7, 8], [9, 10]]
        workspace.state.nextGroupId = 3
        workspace.state.pageGroups = [
            PageGroup(
                id: 1, firstColumn: 0, columnShares: [0.5, 0.5],
                rowShares: [[0.5, 0.5], [0.5, 0.5]]),
            PageGroup(id: 2, firstColumn: 1, columnShares: [1], rowShares: [[0.5, 0.5]]),
        ]
        check(groups.audit().isEmpty, "overlapping page group ranges are a legal transient")

        let archived = Self.engineFixture(monitors: [monitor])
        _ = Self.claimScriptedRegion(archived, monitor: monitor.id, width: 250, open: false)
        archived.spaceContexts[Engine.SpaceContextKey(monitor: monitor.id, space: 8)] =
            Self.auditBox(monitor: monitor, windows: [8], panel: [0: 9])
        check(archived.audit().isEmpty, "archived and panel ids outside the store are legal")

        let pinned = Self.engineFixture(monitors: [monitor])
        pinned.store.activeWorkspace(for: monitor.id)!.state.columns = [[7]]
        let pins = StaticLayoutPins(precedence: 1)
        pinned.pins.add(pins)
        pins.pin = LayoutPin(window: 7, solitary: true, releasedByPan: true)
        check(pinned.audit().isEmpty, "a solitary pin between assignment and publish is legal")

        let viewport = Self.engineFixture(monitors: [monitor])
        viewport.store.activeWorkspace(for: monitor.id)!.state.viewport = 100
        check(viewport.audit().isEmpty, "viewport below the content window is a publish property")
    }

    private mutating func witness(
        _ invariant: Invariant,
        _ report: AuditReport,
        _ fired: inout Set<Invariant>
    ) {
        fired.insert(invariant)
        let names = report.map(\.invariant.rawValue).joined(separator: ",")
        check(
            report.count == 1 && report[0].invariant == invariant,
            "audit witness \(invariant.rawValue) fires alone, got [\(names)]"
        )
    }

    private static func auditBox(
        monitor: MonitorInfo,
        windows: [WindowId],
        panel: [Int: WindowId] = [:]
    ) -> Engine.SpaceContextBox {
        var state = WorkspaceState()
        state.columns = windows.map { [$0] }
        let workspace = Workspace(id: 1)
        workspace.state = state
        return Engine.SpaceContextBox(
            workspaces: WorkspaceStore.MonitorContext(
                workspaces: [workspace], activeIndex: 0, nextID: 1),
            monitorFrame: monitor.frame,
            focusedWindowID: nil,
            pinnedPlacements: [:],
            floatingDispositions: [:],
            region: panel.isEmpty ? nil : ScriptedRegion.contextState(windows: Array(panel.values)),
            ownedWindows: []
        )
    }
}

final class SelfTestAuditLog {
    private let lock = NSLock()
    private var entries: [Engine.CommitPoint: [String]] = [:]

    func record(_ point: Engine.CommitPoint, _ report: AuditReport) {
        let unknown = report.filter { SelfTestAuditKnown[$0.invariant] == nil }
        guard !unknown.isEmpty else { return }
        lock.lock()
        entries[point, default: []].append(contentsOf: unknown.map(\.description))
        lock.unlock()
    }

    func failures() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries.keys.sorted { $0.rawValue < $1.rawValue }.map { point in
            "unscheduled audit finding at \(point.rawValue): "
                + (entries[point] ?? []).joined(separator: "; ")
        }
    }
}

let SelfTestAuditKnown: [Invariant: String] = [:]

extension SelfTest {
    mutating func auditCoverage() {
        #if DEBUG
        let monitor = Self.isolatedDisplay(943, x: 960_000)
        let engine = Self.engineFixture(monitors: [monitor])
        let first = Self.isolatedRecord(943_001, on: monitor, space: 0, pid: 994_001)
        let second = Self.isolatedRecord(943_002, on: monitor, space: 0, pid: 994_002)
        let member = Self.isolatedRecord(943_006, on: monitor, space: 0, pid: 994_006)
        first.offScreen = false
        second.offScreen = false
        member.offScreen = false
        engine.catalog.register(first)
        engine.catalog.register(second)
        engine.catalog.register(member)
        engine.focusedWindowID = first.windowID
        if let workspace = engine.store.activeWorkspace(for: monitor.id) {
            workspace.state.columns = [[first.windowID]]
            workspace.state.focused = first.windowID
        }
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        engine.store.workspace(id: 2, for: monitor.id)?.state.columns = [[second.windowID]]

        let draft = NewWindowDraft(
            windowID: 943_003,
            pid: 994_003,
            element: AXUIElementCreateApplication(994_003),
            appElement: AXUIElementCreateApplication(994_003),
            ownerName: "Audit fixture",
            title: "Draft",
            classification: .tiled,
            frame: Box(x: monitor.frame.x + 40, y: 40, width: 200, height: 200)
        )

        let entries: [(String, () -> Void)] = [
            ("focus", { _ = engine.focus(direction: .right) }),
            ("focusWindow", { _ = engine.focusWindow(second.windowID) }),
            (
                "focusWindowAt",
                { _ = engine.focusWindow(at: Point(x: monitor.frame.x + 120, y: 120)) }
            ),
            ("switchWorkspace", { _ = engine.switchWorkspace(monitorID: monitor.id, toIndex: 1) }),
            (
                "switchToWorkspace",
                {
                    _ = engine.switchToWorkspace(
                        target: .id(engine.store.activeWorkspace(for: monitor.id)?.id ?? 1),
                        monitorID: monitor.id
                    )
                }
            ),
            (
                "pan",
                {
                    _ = engine.pan(monitorID: monitor.id, direction: 1)
                }
            ),
            ("moveWindow", { engine.moveWindow(direction: .right) }),
            ("moveNodeToWorkspace", { _ = engine.moveNodeToWorkspace(target: .id(2), follow: false) }),
            ("setColumns", { _ = engine.setColumns(.count(3), monitorID: monitor.id) }),
            ("togglePanelMaximize", { engine.togglePanelMaximize() }),
            ("setPanelMaximize", { engine.setPanelMaximize(on: true) }),
            ("setPanel", { _ = engine.setPanel(.off) }),
            ("cyclePanel", { engine.cyclePanel(1) }),
            (
                "overviewDrop",
                {
                    _ = engine.overviewDrop(
                        id: second.windowID, into: Self.workspaceAddress(engine, monitor.id, 0),
                        contentPoint: Point(x: monitor.frame.x + 20, y: 20))
                }
            ),
            ("commitOverviewSelection", { engine.commitOverviewSelection(second.windowID) }),
            ("setOverview", { engine.setOverview(open: false, monitorID: monitor.id) }),
            (
                "setOverlayRetreat",
                { engine.setOverlayRetreat(on: false, monitorID: monitor.id) }
            ),
            ("reloadConfig", { engine.reloadConfig(Config()) }),
            ("prepareHandover", { _ = engine.prepareHandover() }),
            ("handleWindowEvent", { engine.handle(.titleChanged(first.windowID)) }),
            ("windowCreated", { engine.windowCreated(draft.windowID, draft: draft) }),
            ("handleCreated", { engine.handle(.created(943_004, draft: nil)) }),
            ("windowDestroyedNow", { engine.windowDestroyedNow(943_005) }),
            ("handleSessionEvent", { engine.handle(.screensDidSleep) }),
            ("reconcileScanTick", { engine.reconcileScanTick() }),
            ("fullReconcileBody", { engine.fullReconcile() }),
            (
                "updateDisplayContexts",
                { _ = engine.updateDisplayContexts(to: engine.store.monitors) }
            ),
            (
                "commitSpaceSnapshot",
                {
                    engine.commitSpaceSnapshot(
                        SpaceSight.Snapshot(
                            displays: [monitor.id: .init(id: 9, isUserSpace: true)],
                            focusedSpace: 9, separateSpaces: false))
                }
            ),
            ("commitSpaceChange", { engine.commitSpaceChange(to: 10, on: monitor.id) }),
            ("cancelContext", { engine.changes.cancelContext(on: monitor.id) }),
            (
                "onWriteResults",
                { engine.applier.onWriteResults?([first], []) }
            ),
            (
                "handleFrameMismatch",
                {
                    engine.handleFrameMismatch(
                        first.windowID,
                        target: Box(x: 0, y: 0, width: 100, height: 100),
                        observed: Box(x: 4, y: 0, width: 100, height: 100))
                }
            ),
            ("rebuildFromWindows", { engine.rebuildFromWindows() }),
            ("settleAfterPublication", { engine.settleAfterPublication(on: monitor.id) }),
            (
                "acceptFocusObservation",
                {
                    engine.commitSpaceChange(to: 9, on: monitor.id)
                    engine.removeWindow(id: member.windowID)
                    if let workspace = engine.store.ensureWorkspace(id: 3, for: monitor.id) {
                        workspace.state.columns = [[member.windowID]]
                        workspace.state.focused = member.windowID
                    }
                    _ = engine.store.selectWorkspace(id: 3, for: monitor.id)
                    engine.focusedWindowID = member.windowID
                    engine.acceptFocusObservation(
                        member.windowID, request: engine.issueFocusRequest(), reveal: false)
                }
            ),
            ("screensChanged", { engine.focusedWindowID = nil; engine.screensChanged() }),
        ]

        for (label, entry) in entries {
            let before = engine.auditCount
            entry()
            check(
                engine.auditCount > before,
                "audit coverage: \(label) grows auditCount"
            )
            let unknown = engine.audit().filter { SelfTestAuditKnown[$0.invariant] == nil }
            check(
                unknown.isEmpty,
                "audit coverage: \(label) leaves a valid model, got "
                    + unknown.map(\.description).joined(separator: ", ")
            )
        }
        #endif
    }
}

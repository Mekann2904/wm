import Foundation
import WmCore
import WmKernel

extension SelfTest {
    mutating func closeKeepsCurrentWorkspace() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        for hasSurvivor in [false, true] {
            for focusArrivesFirst in [false, true] {
                let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
                engine.activeSpaceID = 7
                engine.spaceOfDisplay = [monitor.id: 7]
                let closing = Self.isolatedRecord(995_801, on: monitor, space: 7)
                let parked = Self.isolatedRecord(995_802, on: monitor, space: 7)
                let survivor = Self.isolatedRecord(995_803, on: monitor, space: 7)
                for record in [closing, parked, survivor] { engine.catalog.register(record) }
                let background = engine.store.activeWorkspace(for: monitor.id)!
                background.state = WorkspaceState(columns: [[parked.windowID]], focused: parked.windowID)
                engine.store.selectWorkspace(id: 2, for: monitor.id)
                let current = engine.store.activeWorkspace(for: monitor.id)!
                current.state = WorkspaceState(columns: hasSurvivor ? [[closing.windowID, survivor.windowID]] : [[closing.windowID]],
                                               focused: closing.windowID)
                engine.focusedWindowID = closing.windowID
                engine.focusArbiter.beginClose(closing.windowID)
                if !focusArrivesFirst { engine.windowDestroyedNow(closing.windowID) }
                engine.acknowledgeFocusReport(parked.windowID, acknowledgeWorkspace: true, reveal: false)
                if focusArrivesFirst { engine.windowDestroyedNow(closing.windowID) }
                check(engine.store.activeWorkspace(for: monitor.id) === current,
                      "Cmd+Q must stay on its workspace, even when it becomes empty (survivor=\(hasSurvivor), focusFirst=\(focusArrivesFirst))")
                check(engine.focusedWindowID == (hasSurvivor ? survivor.windowID : nil),
                      "close fallout must not leave keyboard focus on a parked window")
                check(background.state.columns == [[parked.windowID]], "close cannot mutate the background workspace")
                check(engine.catalog.records[closing.windowID] == nil,
                      "a destroyed window leaves the catalog, so a recycled CGWindowID can register")
                engine.focusArbiter.noteUserInteraction(selection: .window(parked.windowID))
                engine.acknowledgeFocusReport(parked.windowID, acknowledgeWorkspace: true, reveal: false)
                check(engine.store.activeWorkspace(for: monitor.id) === background,
                      "a deliberate selection after close still switches workspaces")
                engine.focusController.cancelPendingFocus()
            }
        }
    }

    /// A pinned float belongs to no workspace. Its close took no fallout guard, so the focus the
    /// system handed a parked window was taken for a selection of that window's workspace.
    mutating func closingAPinnedFloatKeepsTheCurrentWorkspace() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let floating = Self.isolatedRecord(995_811, on: monitor, space: 7)
        let parked = Self.isolatedRecord(995_812, on: monitor, space: 7)
        let survivor = Self.isolatedRecord(995_813, on: monitor, space: 7)
        for record in [floating, parked, survivor] { engine.catalog.register(record) }
        let background = engine.store.activeWorkspace(for: monitor.id)!
        background.state = WorkspaceState(columns: [[parked.windowID]], focused: parked.windowID)
        engine.store.selectWorkspace(id: 2, for: monitor.id)
        let current = engine.store.activeWorkspace(for: monitor.id)!
        current.state = WorkspaceState(columns: [[survivor.windowID]], focused: survivor.windowID)
        floating.offScreen = false
        engine.pinnedPlacements[floating.windowID] = Engine.PinnedPlacement(
            monitor: monitor.id, frame: Box(x: 10, y: 10, width: 300, height: 200))
        defer { engine.focusController.cancelPendingFocus() }
        engine.focusedWindowID = floating.windowID
        engine.focusArbiter.beginClose(floating.windowID)
        engine.windowDestroyedNow(floating.windowID)
        engine.acknowledgeFocusReport(parked.windowID, acknowledgeWorkspace: true, reveal: false)
        check(engine.store.activeWorkspace(for: monitor.id) === current,
              "closing a pinned float stays on the workspace it was shown with")
        check(engine.focusedWindowID == survivor.windowID,
              "the focus after a pinned float's close does not stay on a parked window (focused \(String(describing: engine.focusedWindowID)))")
    }

    mutating func closeKeepsViewportPage() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let ids: [WindowId] = [995_851, 995_852, 995_853, 995_854]
        for id in ids { engine.catalog.register(Self.isolatedRecord(id, on: monitor, space: 7)) }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: ids.map { [$0] }, focused: ids[2],
            displayedPage: DisplayedPage(anchorWindow: ids[1], columnCount: 2))
        _ = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        let viewport = workspace.state.viewport
        engine.focusedWindowID = ids[2]
        engine.focusArbiter.beginClose(ids[2])
        engine.windowDestroyedNow(ids[2])
        engine.acknowledgeFocusReport(ids[0], acknowledgeWorkspace: true, reveal: true)
        check(near(workspace.state.viewport, viewport) && engine.focusedWindowID == ids[1],
              "Cmd+Q keeps the current page instead of following an off-page automatic focus")
        engine.focusController.cancelPendingFocus()
    }

    mutating func aFocusReportLongAfterACloseIsTaken() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        var now: CFAbsoluteTime = 1_000
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b], clock: { now })
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        let closing = Self.isolatedRecord(995_871, on: a, space: 7)
        let survivor = Self.isolatedRecord(995_872, on: a, space: 7)
        let elsewhere = Self.isolatedRecord(995_873, on: b, space: 8, pid: 993_002)
        for record in [closing, survivor, elsewhere] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        let origin = engine.store.activeWorkspace(for: a.id)!
        origin.state = WorkspaceState(columns: [[closing.windowID, survivor.windowID]], focused: closing.windowID)
        let neighbour = engine.store.activeWorkspace(for: b.id)!
        neighbour.state = WorkspaceState(columns: [[elsewhere.windowID]], focused: elsewhere.windowID)
        engine.focusedWindowID = closing.windowID
        let lane = ApplicationLane.of(pid: closing.pid)
        let writer = SelfTest.scriptedWriter(of: engine)
        SelfTest.scriptedPlatform(of: engine).runningApplication = { _ in true }
        func settle() {
            engine.focusController.hopQueue.sync {}
            lane.sync {}
        }
        defer { engine.focusController.cancelPendingFocus() }

        engine.focusArbiter.beginClose(closing.windowID)
        engine.windowDestroyedNow(closing.windowID)
        settle()
        check(engine.focusedWindowID == survivor.windowID && writer.focuses.count == 1,
              "close fallout fixture: the successor is asked for the focus once")
        now += 3
        for expectedRequests in [2, 3, 3] {
            engine.acknowledgeFocusReport(elsewhere.windowID, acknowledgeWorkspace: true, reveal: false)
            settle()
            check(engine.focusedWindowID == survivor.windowID,
                  "close fallout stays on the successor through the deadline")
            check(writer.focuses.count == expectedRequests,
                  "close fallout retries the successor at most twice")
        }
        let asks = writer.focuses.count

        now += 60
        engine.acknowledgeFocusReport(elsewhere.windowID, acknowledgeWorkspace: true, reveal: false)
        settle()
        check(engine.focusedWindowID == elsewhere.windowID,
              "a focus report a minute after the close is taken, not swallowed as its fallout (focused \(String(describing: engine.focusedWindowID)))")
        check(writer.focuses.count == asks,
              "a focus report a minute after the close does not pull the focus back to the successor (asks \(writer.focuses.count - asks))")
    }

    mutating func retiredDisplayWindowsParkOnSurvivor() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 100_000, width: 1000, height: 800),
                            frame: Box(x: 100_000, width: 1000, height: 800),
                            uuid: "00000000-0000-0000-0000-000000000001")
        let b = MonitorInfo(id: 902, workArea: Box(x: 101_000, width: 1000, height: 800),
                            frame: Box(x: 101_000, width: 1000, height: 800),
                            uuid: "00000000-0000-0000-0000-000000000002")
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        let tiled = Self.isolatedRecord(995_861, on: b, space: 8)
        let floating = Self.isolatedRecord(995_862, on: b, space: 8)
        floating.tilingMode = .userFloating
        for record in [tiled, floating] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        let fixtureRecords = [tiled, floating]
        let fixtureIDs = Set(fixtureRecords.map(\.windowID))
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: fixtureIDs, frameUpdates: [:], discovered: fixtureRecords,
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: fixtureIDs, listed: fixtureIDs)
        }
        let source = engine.store.activeWorkspace(for: b.id)!
        source.state = WorkspaceState(columns: [[tiled.windowID]], focused: tiled.windowID)
        source.floating[floating.windowID] = Box(x: b.frame.x + 100, y: 100, width: 300, height: 200)
        engine.focusedWindowID = nil

        _ = engine.updateDisplayContexts(to: [a])
        for record in [tiled, floating] {
            record.frame = Box(x: a.frame.x + 50, y: 100, width: 400, height: 300)
        }
        engine.restampDisplaySpaces()
        engine.fullReconcile()
        let grafted = engine.store.workspaces(for: a.id).first { $0.graftedFrom == b.uuid }
        check(grafted != nil && engine.store.activeWorkspace(for: a.id) !== grafted,
              "the graft exists without stealing the survivor's active workspace")
        check(grafted?.state.columns == [[tiled.windowID]] && grafted?.floating[floating.windowID] != nil,
              "the graft carries tile and floating membership across the disconnect")
        check(engine.store.activeWorkspace(for: a.id)?.state.columns.isEmpty == true,
              "the survivor's own workspace never adopts the retired context's windows")
        check(tiled.spaceID == 7 && floating.spaceID == 7 && engine.canPublish(tiled, to: a.id),
              "grafted records retag to the survivor's Space and become publishable")
        for (id, _) in [(tiled.windowID, "tiled"), (floating.windowID, "floating")] {
            let parked = engine.lastApplied[id]
            check(parked.map { engine.parker.isParked($0, monitors: [a]) } == true
                  && parked.flatMap { engine.parker.parkedMonitor(of: $0, monitors: [a]) } == a.id,
                  "retired display windows are parked on the survivor, never left unmanaged")
        }

        let returned = MonitorInfo(id: 903, workArea: b.workArea, frame: b.frame, uuid: b.uuid)
        _ = engine.updateDisplayContexts(to: [a, returned])
        engine.commitSpaceSnapshot(.init(displays: [a.id: .init(id: 7, isUserSpace: true),
                                                    returned.id: .init(id: 8, isUserSpace: true)],
                                         focusedSpace: 7, separateSpaces: true))
        let restored = engine.store.activeWorkspace(for: returned.id)!
        check(engine.assignment(of: tiled.windowID)?.monitor == returned.id
              && restored.state.columns == [[tiled.windowID]]
              && engine.canPublish(tiled, to: returned.id) && tiled.spaceID == 8,
              "reconnect reclaims tile ownership, publication and Space tag")
        check(restored.floating[floating.windowID] != nil,
              "reconnect restores the floating member's saved frame")
        check(engine.store.workspaces(for: a.id).count == 1
              && engine.store.workspaces(for: a.id).allSatisfy { $0.graftedFrom == nil },
              "reclaim leaves the survivor with exactly its own workspaces")
        engine.focusController.cancelPendingFocus()
    }

    /// The survivor follows the focused window onto the graft and shows it. When the graft
    /// returns to its display, the store makes the survivor's own workspace active again, and
    /// only a relayout of the survivor shows it.
    mutating func reclaimShowsTheSurvivorsOwnWorkspace() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 100_000, width: 1000, height: 800),
                            frame: Box(x: 100_000, width: 1000, height: 800),
                            uuid: "00000000-0000-0000-0000-000000000001")
        let b = MonitorInfo(id: 902, workArea: Box(x: 101_000, width: 1000, height: 800),
                            frame: Box(x: 101_000, width: 1000, height: 800),
                            uuid: "00000000-0000-0000-0000-000000000002")
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        let own = Self.isolatedRecord(995_881, on: a, space: 7)
        let far = Self.isolatedRecord(995_882, on: b, space: 8)
        for record in [own, far] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        let home = engine.store.activeWorkspace(for: a.id)!
        home.state = WorkspaceState(columns: [[own.windowID]], focused: own.windowID)
        let away = engine.store.activeWorkspace(for: b.id)!
        away.state = WorkspaceState(columns: [[far.windowID]], focused: far.windowID)
        engine.focusedWindowID = far.windowID
        engine.relayout(monitor: a, animated: false)
        engine.relayout(monitor: b, animated: false)
        defer { engine.focusController.cancelPendingFocus() }

        _ = engine.updateDisplayContexts(to: [a])
        check(engine.store.activeWorkspace(for: a.id)?.graftedFrom == b.uuid,
              "fixture: the survivor follows the focused window onto the graft")
        check(engine.lastApplied[own.windowID].map { engine.parker.isParked($0, monitors: [a]) } == true,
              "fixture: the survivor's own window is parked while it shows the graft")

        let returned = MonitorInfo(id: 903, workArea: b.workArea, frame: b.frame, uuid: b.uuid)
        _ = engine.updateDisplayContexts(to: [a, returned])
        engine.commitSpaceSnapshot(.init(displays: [a.id: .init(id: 7, isUserSpace: true),
                                                    returned.id: .init(id: 8, isUserSpace: true)],
                                         focusedSpace: 8, separateSpaces: true))
        check(engine.store.activeWorkspace(for: a.id) === home, "fixture: the survivor's own workspace is active again in the store")
        let shown = engine.lastApplied[own.windowID] ?? Box()
        check(shown.x >= a.frame.x && shown.x + shown.width <= a.frame.x + a.frame.width
                  && !engine.parker.isParked(shown, monitors: [a, returned]),
              "reclaim shows the survivor's own workspace again (got \(shown))")
        let back = engine.lastApplied[far.windowID] ?? Box()
        check(back.x >= returned.frame.x && back.x < returned.frame.x + returned.frame.width,
              "the grafted window is written onto its returning display (got \(back))")
    }

    mutating func snapshotEqualityTracksPersistedChanges() {
        let group = PageGroup(id: 1, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
        let state = WorkspaceState(columns: [[1], [2]], focused: 1, pageGroups: [group], nextGroupId: 2)
        let monitor = StatePersistence.MonitorSnapshot(
            monitorID: 1, activeWorkspaceID: 1, workspaces: [.init(id: 1, state: state)])
        let base = StatePersistence.Snapshot(monitors: [monitor])
        var changed = base
        changed.savedAt += 10
        check(changed == base, "a new timestamp alone does not require a save")
        changed.monitors[0].workspaces[0].state.columns.swapAt(0, 1)
        check(changed != base, "reordering the same number of columns requires a save")
        changed = base
        changed.monitors[0].workspaces[0].state.pageGroups[0].columnShares = [0.4, 0.6]
        check(changed != base, "resizing a page group without changing its count requires a save")
        changed = base
        changed.focusedWindowID = 1
        check(changed != base, "changing keyboard focus requires a save")
    }

    /// A state written, another on its way to the file, the first asked for again: the file ends
    /// at the first, the engine's latest. (The dedupe read the last completed write while a
    /// different one was in flight, and skipped the latest.)
    mutating func stateWriterWritesTheLatestStateAcrossAnInFlightSave(replacingPending: Bool) {
        let inFlight = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let thirdSaveLanded = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var saved: [StatePersistence.Snapshot] = []
        let writer = StateWriter { snapshot in
            if snapshot.focusedWindowID == 2 {
                inFlight.signal()
                release.wait()
            }
            lock.lock()
            saved.append(snapshot)
            let count = saved.count
            lock.unlock()
            if count == 3 { thirdSaveLanded.signal() }
            return true
        }
        let first = StatePersistence.Snapshot(focusedWindowID: 1)
        let second = StatePersistence.Snapshot(focusedWindowID: 2)
        writer.flushNow(first)
        writer.enqueue(second)
        let started = inFlight.wait(timeout: .now() + 2) == .success
        if replacingPending { writer.enqueue(StatePersistence.Snapshot(focusedWindowID: 3)) }
        writer.enqueue(first)
        release.signal()
        let landed = thirdSaveLanded.wait(timeout: .now() + 2) == .success
        lock.lock()
        let written = saved.map(\.focusedWindowID)
        lock.unlock()
        check(started, "the second state's save is in flight")
        check(landed && written == [1, 2, 1],
              "the latest request replaces pending saves even when it matches the last completed save")
    }

    mutating func emptyGraftDoesNotReturnOnReconnect() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 100_000, width: 1000, height: 800),
                            frame: Box(x: 100_000, width: 1000, height: 800),
                            uuid: "00000000-0000-0000-0000-000000000001")
        let b = MonitorInfo(id: 902, workArea: Box(x: 101_000, width: 1000, height: 800),
                            frame: Box(x: 101_000, width: 1000, height: 800),
                            uuid: "00000000-0000-0000-0000-000000000002")
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        let active = Self.isolatedRecord(995_871, on: b, space: 8)
        let retiring = Self.isolatedRecord(995_872, on: b, space: 8)
        for record in [active, retiring] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        var liveIDs: Set<WindowId> = [active.windowID, retiring.windowID]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: liveIDs, frameUpdates: [:], discovered: [],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: liveIDs)
        }
        let source = engine.store.activeWorkspace(for: b.id)!
        source.state = WorkspaceState(columns: [[active.windowID]], focused: active.windowID)
        _ = engine.store.selectWorkspace(id: 2, for: b.id)
        engine.store.workspaces(for: b.id)[1].state =
            WorkspaceState(columns: [[retiring.windowID]], focused: retiring.windowID)
        engine.store.setActiveWorkspace(index: 0, for: b.id)
        engine.focusedWindowID = nil

        _ = engine.updateDisplayContexts(to: [a])
        let grafts = engine.store.workspaces(for: a.id).filter { $0.graftedFrom == b.uuid }
        check(grafts.count == 2, "disconnect rehosts both workspaces as grafts on the survivor")

        engine.removeWindow(id: retiring.windowID)
        liveIDs = [active.windowID]
        check(grafts.contains { $0.state.columns.isEmpty && $0.floating.isEmpty },
              "the closing window empties its graft on the survivor")

        let returned = MonitorInfo(id: 903, workArea: b.workArea, frame: b.frame, uuid: b.uuid)
        _ = engine.updateDisplayContexts(to: [a, returned])
        engine.commitSpaceSnapshot(.init(displays: [a.id: .init(id: 7, isUserSpace: true),
                                                    returned.id: .init(id: 8, isUserSpace: true)],
                                         focusedSpace: 7, separateSpaces: true))
        let returnedList = engine.store.workspaces(for: returned.id)
        let returnedActive = engine.store.activeWorkspace(for: returned.id)!
        check(returnedList.allSatisfy { ws in
            ws === returnedActive || !ws.state.columns.isEmpty || !ws.floating.isEmpty
        }, "the returned display carries no empty inactive zombie workspace")
        check(returnedList.contains { $0.state.columns == [[active.windowID]] },
              "the live graft returns with its window")
        check(engine.store.workspaces(for: a.id).allSatisfy { $0.graftedFrom != b.uuid }
            && returnedList.allSatisfy { $0.graftedFrom != b.uuid },
              "reclaim clears every graft marker, dropped empties included")
        engine.focusController.cancelPendingFocus()
    }

    mutating func reclaimReturnsPinnedPlacements() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 100_000, width: 1000, height: 800),
                            frame: Box(x: 100_000, width: 1000, height: 800),
                            uuid: "00000000-0000-0000-0000-000000000001")
        let b = MonitorInfo(id: 902, workArea: Box(x: 101_000, width: 1000, height: 800),
                            frame: Box(x: 101_000, width: 1000, height: 800),
                            uuid: "00000000-0000-0000-0000-000000000002")
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        let pinned = Self.isolatedRecord(995_881, on: b, space: 8)
        pinned.tilingMode = .userFloating
        pinned.offScreen = false
        engine.catalog.register(pinned)
        let ids: Set<WindowId> = [pinned.windowID]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: [:], discovered: [],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: ids)
        }
        engine.pinnedPlacements[pinned.windowID] = Engine.PinnedPlacement(
            monitor: b.id,
            frame: Box(x: b.frame.x + 50, y: 40, width: 300, height: 200)
        )
        engine.focusedWindowID = nil

        _ = engine.updateDisplayContexts(to: [a])
        check(engine.pinnedPlacements[pinned.windowID]?.monitor == a.id && pinned.spaceID == 7,
              "unplug translates the pinned placement onto the holder's Space")

        let returned = MonitorInfo(id: 903, workArea: b.workArea, frame: b.frame, uuid: b.uuid)
        _ = engine.updateDisplayContexts(to: [a, returned])
        engine.commitSpaceSnapshot(.init(displays: [a.id: .init(id: 7, isUserSpace: true),
                                                    returned.id: .init(id: 8, isUserSpace: true)],
                                         focusedSpace: 7, separateSpaces: true))
        let placement = engine.pinnedPlacements[pinned.windowID]
        check(placement?.monitor == returned.id,
              "reclaim returns the pinned placement to the returning display")
        check(placement.map { returned.frame.contains(Point(x: $0.frame.x + $0.frame.width / 2,
                                                           y: $0.frame.y + $0.frame.height / 2)) } == true,
              "the returned placement translates into the returning display's coordinates")
        check(engine.assignment(of: pinned.windowID)?.monitor == returned.id && pinned.spaceID == 8,
              "the pinned window returns to its display's Space without workspace membership")
        check(engine.lastApplied[pinned.windowID] == placement?.frame,
              "the pin is written at its returned position")
        engine.focusController.cancelPendingFocus()
    }

    mutating func retiredWorkspacesRemainUsableOnSurvivor() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 100_000, width: 1000, height: 800),
                            frame: Box(x: 100_000, width: 1000, height: 800),
                            uuid: "00000000-0000-0000-0000-000000000001")
        let b = MonitorInfo(id: 902, workArea: Box(x: 101_000, width: 1000, height: 800),
                            frame: Box(x: 101_000, width: 1000, height: 800),
                            uuid: "00000000-0000-0000-0000-000000000002")
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        let active = Self.isolatedRecord(995_871, on: b, space: 8)
        let background = Self.isolatedRecord(995_872, on: b, space: 8)
        for record in [active, background] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        let fixtureRecords = [active, background]
        let fixtureIDs = Set(fixtureRecords.map(\.windowID))
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: fixtureIDs, frameUpdates: [:], discovered: fixtureRecords,
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: fixtureIDs, listed: fixtureIDs)
        }
        let first = engine.store.activeWorkspace(for: b.id)!
        first.state = WorkspaceState(columns: [[active.windowID]], focused: active.windowID)
        engine.store.selectWorkspace(id: 9, for: b.id)
        let second = engine.store.activeWorkspace(for: b.id)!
        second.state = WorkspaceState(columns: [[background.windowID]], focused: background.windowID)
        engine.store.setActiveWorkspace(index: 0, for: b.id)
        engine.focusedWindowID = active.windowID

        _ = engine.updateDisplayContexts(to: [a])
        let grafted = engine.store.workspaces(for: a.id).filter { $0.graftedFrom == b.uuid }
        check(grafted.count == 2, "every non-empty workspace of the retired display rehosts on the survivor")
        check(engine.store.activeWorkspace(for: a.id) === first
              || engine.store.activeWorkspace(for: a.id)?.state.columns == [[active.windowID]],
              "the survivor follows the retired context's active workspace")
        func inside(_ frame: Box?) -> Bool {
            guard let frame else { return false }
            return frame.x >= a.workArea.x - 0.5
                && frame.x + frame.width <= a.workArea.x + a.workArea.width + 0.5
                && frame.y >= a.workArea.y - 0.5
                && frame.y + frame.height <= a.workArea.y + a.workArea.height + 0.5
        }
        check(inside(engine.lastApplied[active.windowID])
              && engine.parker.isParked(engine.lastApplied[active.windowID] ?? Box(), monitors: [a]) == false,
              "the followed workspace publishes its windows inside the survivor's work area")

        engine.switchToWorkspace(target: .id(1), monitorID: a.id)
        check(engine.parker.isParked(engine.lastApplied[active.windowID] ?? Box(), monitors: [a]),
              "switching away parks the grafted workspace's windows like any other")
        let graftedID = engine.store.workspaces(for: a.id).first { $0.state.columns.flatMap({ $0 }) == [active.windowID] }!.id
        engine.switchToWorkspace(target: .id(graftedID), monitorID: a.id)
        check(inside(engine.lastApplied[active.windowID]),
              "switching back republishes the grafted workspace on the survivor")

        let returned = MonitorInfo(id: 903, workArea: b.workArea, frame: b.frame, uuid: b.uuid)
        _ = engine.updateDisplayContexts(to: [a, returned])
        engine.commitSpaceSnapshot(.init(displays: [a.id: .init(id: 7, isUserSpace: true),
                                                    returned.id: .init(id: 8, isUserSpace: true)],
                                         focusedSpace: 7, separateSpaces: true))
        check(engine.store.workspaces(for: returned.id).map(\.id) == [1, 9]
              && engine.assignment(of: active.windowID)?.monitor == returned.id
              && engine.assignment(of: background.windowID)?.monitor == returned.id
              && active.spaceID == 8 && background.spaceID == 8,
              "reconnection reclaims both workspaces with the origin ids and Space tags")
        check(engine.store.workspaces(for: a.id).map(\.id) == [1],
              "the survivor is left with exactly its own workspace")
        engine.focusController.cancelPendingFocus()
    }

    mutating func workspaceReturnsAfterItsTemporaryDisplayDisconnects(together: Bool) {
        let origin = Self.isolatedDisplay(901, x: 100_000)
        let temporary = Self.isolatedDisplay(902, x: 101_000)
        let survivor = Self.isolatedDisplay(903, x: 102_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [temporary, origin, survivor])
        engine.stateWriter = StateWriter { _ in true }
        engine.activeSpaceID = 9
        engine.spaceOfDisplay = [origin.id: 7, temporary.id: 8, survivor.id: 9]
        let first = Self.isolatedRecord(995_891, on: origin, space: 7)
        let second = Self.isolatedRecord(995_892, on: temporary, space: 8)
        for (display, record) in [(origin, first), (temporary, second)] {
            record.offScreen = false
            engine.catalog.register(record)
            engine.store.activeWorkspace(for: display.id)?.state =
                WorkspaceState(columns: [[record.windowID]], focused: record.windowID)
        }
        let ids: Set<WindowId> = [first.windowID, second.windowID]
        Self.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: [:], discovered: [],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: ids)
        }
        defer { engine.focusController.cancelPendingFocus() }
        engine.focusedWindowID = first.windowID
        if !together { _ = engine.updateDisplayContexts(to: [temporary, survivor]) }
        _ = engine.updateDisplayContexts(to: [survivor])
        check(engine.store.activeWorkspace(for: survivor.id)?.state.columns == [[first.windowID]],
              "the survivor follows the focused workspace when displays disconnect \(together ? "together" : "in sequence")")

        _ = engine.updateDisplayContexts(to: [survivor, origin])
        engine.commitSpaceSnapshot(.init(displays: [survivor.id: .init(id: 9, isUserSpace: true),
                                                    origin.id: .init(id: 7, isUserSpace: true)],
                                         focusedSpace: 9, separateSpaces: true))
        check(engine.assignment(of: first.windowID)?.monitor == origin.id && first.spaceID == 7,
              "a displaced window returns to its original display and Space")
        check(engine.store.activeWorkspace(for: origin.id)?.id == 1
              && engine.store.activeWorkspace(for: origin.id)?.state.columns == [[first.windowID]],
              "rehosting preserves the original workspace number despite ID collisions")
        check(engine.assignment(of: second.windowID)?.monitor == survivor.id,
              "the temporary host's window stays on the survivor until its own display returns")
    }

    mutating func displayDisconnectKeepsWorkspaceOwnership() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 100_000, width: 1000, height: 800),
                            frame: Box(x: 100_000, width: 1000, height: 800),
                            uuid: "00000000-0000-0000-0000-000000000001")
        let b = MonitorInfo(id: 902, workArea: Box(x: 101_000, width: 1000, height: 800),
                            frame: Box(x: 101_000, width: 1000, height: 800),
                            uuid: "00000000-0000-0000-0000-000000000002")
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 7]
        let first = Self.isolatedRecord(995_811, on: a, space: 7)
        let second = Self.isolatedRecord(995_812, on: a, space: 7)
        let neighbour = Self.isolatedRecord(995_813, on: b, space: 7)
        let records = [first, second, neighbour]
        for record in records { engine.catalog.register(record) }
        let firstWorkspace = engine.store.activeWorkspace(for: a.id)!
        firstWorkspace.state = WorkspaceState(columns: [[first.windowID]], focused: first.windowID)
        engine.store.selectWorkspace(id: 9, for: a.id)
        let secondWorkspace = engine.store.activeWorkspace(for: a.id)!
        secondWorkspace.state = WorkspaceState(columns: [[second.windowID]], focused: second.windowID)
        let unaffected = engine.store.activeWorkspace(for: b.id)!
        unaffected.state = WorkspaceState(columns: [[neighbour.windowID]], focused: neighbour.windowID)
        engine.focusedWindowID = neighbour.windowID
        let neighbourBefore = unaffected.state
        _ = engine.updateDisplayContexts(to: [b])
        first.frame = neighbour.frame
        second.frame = neighbour.frame
        let ids = Set(records.map(\.windowID))
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: [:], discovered: records,
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: ids)
        }
        engine.fullReconcile()
        check(unaffected.state == neighbourBefore,
              "disconnect/mirror must not flatten a retired display's workspaces into the surviving workspace")
        let returned = MonitorInfo(id: 903, workArea: a.workArea, frame: a.frame, uuid: a.uuid)
        _ = engine.updateDisplayContexts(to: [returned, b])
        engine.commitSpaceSnapshot(.init(displays: [returned.id: .init(id: 7, isUserSpace: true),
                                                    b.id: .init(id: 7, isUserSpace: true)],
                                         focusedSpace: 7, separateSpaces: false))
        check(engine.store.workspaces(for: returned.id).map(\.id) == [1, 9]
              && engine.store.activeWorkspace(for: returned.id) === secondWorkspace,
              "display return restores its workspace identities and active workspace")
        check(firstWorkspace.state.columns == [[first.windowID]] && secondWorkspace.state.columns == [[second.windowID]],
              "display return restores the original membership, rather than pruning readopted windows")
        check(unaffected.state == neighbourBefore, "reconnect leaves the neighbour layout intact")
        _ = engine.updateDisplayContexts(to: [b])
        let saved = engine.snapshotForPersistence()
        let restarted = Self.isolatedEngine(config: Config(), monitors: [b])
        Self.scriptedPlatform(of: restarted).session = Self.scriptedPlatform(of: engine).session
        restarted.activeSpaceID = 7
        restarted.spaceOfDisplay = [b.id: 7]
        SelfTest.scriptedPlatform(of: restarted).readScan = SelfTest.scriptedPlatform(of: engine).readScan
        restarted.stateWriter = StateWriter { _ in true }
        if let data = try? JSONEncoder().encode(saved), let decoded = StatePersistenceMigration.decode(data) {
            check(restarted.restore(from: decoded), "rebuild while a display is detached restores the remaining display")
            check(restarted.store.activeWorkspace(for: b.id)?.state == neighbourBefore,
                  "detached windows must not be readopted during restart either")
            _ = restarted.updateDisplayContexts(to: [returned, b])
            restarted.commitSpaceSnapshot(.init(displays: [returned.id: .init(id: 7, isUserSpace: true), b.id: .init(id: 7, isUserSpace: true)],
                                                 focusedSpace: 7, separateSpaces: false))
            check(restarted.store.workspaces(for: returned.id).map(\.id) == [1, 9]
                  && restarted.store.activeWorkspace(for: returned.id)?.state == secondWorkspace.state,
                  "detached display workspaces survive both rebuild and reattachment")
        } else { check(false, "detached display snapshot encodes and validates") }
        engine.focusController.cancelPendingFocus()
    }

    mutating func restartPreservesInactiveDisplayContexts() {
        let monitor = MonitorInfo(id: 901, workArea: Box(x: 100_000, width: 1000, height: 800),
                                  frame: Box(x: 100_000, width: 1000, height: 800),
                                  uuid: "00000000-0000-0000-0000-000000000001")
        let first = Self.isolatedRecord(995_821, on: monitor, space: 7)
        let second = Self.isolatedRecord(995_822, on: monitor, space: 7)
        let other = Self.isolatedRecord(995_823, on: monitor, space: 9)
        let records = [first, second, other]
        let ids = Set(records.map(\.windowID))
        func makeEngine(space: Int) -> Engine {
            let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
            Self.scriptedPlatform(of: engine).session = "restart-all-contexts-fixture"
            engine.activeSpaceID = space
            engine.spaceOfDisplay = [monitor.id: space]
            engine.stateWriter = StateWriter { _ in true }
            SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
                .init(knownAtScanStart: known, seen: ids, frameUpdates: [:], discovered: records,
                      observedAt: CFAbsoluteTimeGetCurrent(), offScreen: ids)
            }
            for record in records { engine.catalog.register(record) }
            return engine
        }
        let before = makeEngine(space: 7)
        before.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[first.windowID]], focused: first.windowID)
        before.store.selectWorkspace(id: 9, for: monitor.id)
        before.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[second.windowID]], focused: second.windowID)
        before.focusedWindowID = second.windowID
        let expected = before.snapshotForPersistence().monitors
        before.commitSpaceChange(to: 9, on: monitor.id)
        before.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[other.windowID]], focused: other.windowID)
        let saved = before.snapshotForPersistence()
        let after = makeEngine(space: 9)
        check(after.restore(from: saved), "rebuild restores the visible projection")
        after.commitSpaceChange(to: 7, on: monitor.id)
        check(after.snapshotForPersistence().monitors == expected,
              "darwin-rebuild must preserve inactive native Space workspace structure, not only the visible projection")
    }

    mutating func restartGraftsDetachedVisibleContexts() {
        let survivor = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000001"
        )
        let retired = MonitorInfo(
            id: 902, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 101_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000002"
        )
        let session = "detached-display-restart-fixture"
        let windowID: WindowId = 995_830
        let record = Self.isolatedRecord(windowID, on: survivor, space: 8)
        record.offScreen = false
        let hiddenSpaceWindowID: WindowId = 995_834
        let parkedDetachedWindowID: WindowId = 995_835
        let parkedRecord = Self.isolatedRecord(parkedDetachedWindowID, on: survivor, space: 9)
        parkedRecord.frame = Parker().parkedFrame(
            windowSize: (width: 400, height: 300), monitor: survivor
        )
        parkedRecord.offScreen = false
        let snapshot = StatePersistence.Snapshot(
            monitors: [StatePersistence.MonitorSnapshot(
                monitorID: survivor.id,
                activeWorkspaceID: 1,
                workspaces: [StatePersistence.WorkspaceSnapshot(id: 1, state: WorkspaceState())],
                displayUUID: survivor.uuid,
                nativeSpaceID: 7,
                windowServerSession: session,
                monitorFrame: survivor.frame
            )],
            focusedWindowID: windowID,
            inactiveMonitors: [StatePersistence.MonitorSnapshot(
                monitorID: retired.id,
                activeWorkspaceID: 2,
                workspaces: [StatePersistence.WorkspaceSnapshot(
                    id: 2,
                    state: WorkspaceState(columns: [[windowID]], focused: windowID)
                )],
                displayUUID: retired.uuid,
                nativeSpaceID: 8,
                windowServerSession: session,
                monitorFrame: retired.frame
            ), StatePersistence.MonitorSnapshot(
                monitorID: retired.id,
                activeWorkspaceID: 3,
                workspaces: [StatePersistence.WorkspaceSnapshot(
                    id: 3,
                    state: WorkspaceState(columns: [[parkedDetachedWindowID]])
                )],
                displayUUID: retired.uuid,
                nativeSpaceID: 9,
                windowServerSession: session,
                monitorFrame: retired.frame
            ), StatePersistence.MonitorSnapshot(
                monitorID: survivor.id,
                activeWorkspaceID: 9,
                workspaces: [StatePersistence.WorkspaceSnapshot(
                    id: 9,
                    state: WorkspaceState(columns: [[hiddenSpaceWindowID]])
                )],
                displayUUID: survivor.uuid,
                nativeSpaceID: 6,
                windowServerSession: session,
                monitorFrame: survivor.frame
            )]
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [survivor])
        Self.scriptedPlatform(of: engine).session = session
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [survivor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: [windowID, parkedDetachedWindowID], frameUpdates: [:],
                  discovered: [record, parkedRecord], observedAt: CFAbsoluteTimeGetCurrent(),
                  offScreen: [], listed: [windowID, parkedDetachedWindowID])
        }

        check(engine.restore(from: snapshot), "restart accepts the remaining display projection")
        let grafted = engine.store.workspaces(for: survivor.id).first { $0.graftedFrom == retired.displayIdentity }
        check(grafted?.state.columns == [[windowID]] && engine.assignment(of: windowID)?.monitor == survivor.id,
              "a live window from a detached display is rehosted into a usable survivor workspace")
        check(!engine.hibernatedWindowIDs.contains(windowID) && record.spaceID == 7,
              "rehosted ownership is removed from the dormant context and retagged to the survivor Space")
        check(engine.store.activeWorkspace(for: survivor.id)?.id == 2
              && engine.focusedWindowID == windowID,
              "restart follows the retired context when its saved focused window was relocated")
        check(engine.hibernatedWindowIDs.contains(hiddenSpaceWindowID)
              && engine.store.location(of: hiddenSpaceWindowID) == nil,
              "a dormant native Space on a still-connected display remains archived")
        check(engine.hibernatedWindowIDs.contains(parkedDetachedWindowID)
              && engine.store.location(of: parkedDetachedWindowID) == nil,
              "a parked window from a detached display does not trigger a graft")
        engine.focusController.cancelPendingFocus()
    }

    /// A context grafted by a reconcile joins the survivor beside the user's focus: the focus
    /// the file archived does not replace the live one.
    mutating func reconcileGraftDoesNotStealTheLiveFocus() {
        let survivor = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000001"
        )
        let retired = MonitorInfo(
            id: 902, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 101_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000002"
        )
        let session = "reconcile-graft-focus-fixture"
        let live: WindowId = 995_841
        let late: WindowId = 995_842
        let liveRecord = Self.isolatedRecord(live, on: survivor, space: 7)
        liveRecord.offScreen = false
        let lateRecord = Self.isolatedRecord(late, on: survivor, space: 8)
        lateRecord.offScreen = false
        let snapshot = StatePersistence.Snapshot(
            monitors: [StatePersistence.MonitorSnapshot(
                monitorID: survivor.id,
                activeWorkspaceID: 1,
                workspaces: [StatePersistence.WorkspaceSnapshot(
                    id: 1, state: WorkspaceState(columns: [[live]], focused: live)
                )],
                displayUUID: survivor.uuid,
                nativeSpaceID: 7,
                windowServerSession: session,
                monitorFrame: survivor.frame
            )],
            focusedWindowID: live,
            inactiveMonitors: [StatePersistence.MonitorSnapshot(
                monitorID: retired.id,
                activeWorkspaceID: 2,
                workspaces: [StatePersistence.WorkspaceSnapshot(
                    id: 2,
                    state: WorkspaceState(columns: [[late]], focused: late)
                )],
                displayUUID: retired.uuid,
                nativeSpaceID: 8,
                windowServerSession: session,
                monitorFrame: retired.frame
            )]
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [survivor])
        Self.scriptedPlatform(of: engine).session = session
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [survivor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        var shown: Set<WindowId> = [live]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: shown, frameUpdates: [:],
                  discovered: [liveRecord, lateRecord].filter { shown.contains($0.windowID) },
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: shown)
        }
        check(engine.restore(from: snapshot), "restart accepts the remaining display projection")
        check(engine.focusedWindowID == live && engine.hibernatedWindowIDs.contains(late),
              "fixture: the live focus is on the survivor and the late window is archived")
        shown.insert(late)
        engine.fullReconcile()
        check(engine.assignment(of: late)?.monitor == survivor.id,
              "the late window from the archived context is grafted into the survivor")
        check(engine.store.activeWorkspace(for: survivor.id)?.id == 1 && engine.focusedWindowID == live,
              "the graft leaves the survivor's shown workspace and the live focus alone")
    }

    /// A context grafted by a reconcile brings its floating reasons and its pin along, as an
    /// installed context does: the file stays saveable and the float stays a float.
    mutating func reconcileGraftCarriesFloatingReasonsAndPins() {
        let survivor = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000001"
        )
        let retired = MonitorInfo(
            id: 902, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 101_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000002"
        )
        let session = "reconcile-graft-float-fixture"
        let live: WindowId = 995_851
        let late: WindowId = 995_852
        let lateFloat: WindowId = 995_853
        let latePin: WindowId = 995_854
        let liveRecord = Self.isolatedRecord(live, on: survivor, space: 7)
        liveRecord.offScreen = false
        let lateRecord = Self.isolatedRecord(late, on: survivor, space: 8)
        lateRecord.offScreen = false
        let floatRecord = Self.isolatedRecord(lateFloat, on: survivor, space: 8)
        floatRecord.offScreen = false
        let pinRecord = Self.isolatedRecord(latePin, on: survivor, space: 8)
        pinRecord.offScreen = false
        let snapshot = StatePersistence.Snapshot(
            monitors: [StatePersistence.MonitorSnapshot(
                monitorID: survivor.id,
                activeWorkspaceID: 1,
                workspaces: [StatePersistence.WorkspaceSnapshot(
                    id: 1, state: WorkspaceState(columns: [[live]], focused: live)
                )],
                displayUUID: survivor.uuid,
                nativeSpaceID: 7,
                windowServerSession: session,
                monitorFrame: survivor.frame
            )],
            focusedWindowID: live,
            inactiveMonitors: [StatePersistence.MonitorSnapshot(
                monitorID: retired.id,
                activeWorkspaceID: 2,
                workspaces: [StatePersistence.WorkspaceSnapshot(
                    id: 2,
                    state: WorkspaceState(columns: [[late]], focused: lateFloat),
                    floating: [StatePersistence.FloatingPlacement(
                        id: lateFloat, disposition: .userFloating,
                        frame: Box(x: retired.frame.x + 50, y: 60, width: 300, height: 200)
                    )]
                )],
                pinned: [StatePersistence.FloatingPlacement(
                    id: latePin, disposition: .naturallyFloating, frame: retired.frame
                )],
                displayUUID: retired.uuid,
                nativeSpaceID: 8,
                windowServerSession: session,
                monitorFrame: retired.frame
            )]
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [survivor])
        Self.scriptedPlatform(of: engine).session = session
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [survivor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        var shown: Set<WindowId> = [live]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: shown, frameUpdates: [:],
                  discovered: [liveRecord, lateRecord, floatRecord, pinRecord].filter { shown.contains($0.windowID) },
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: shown)
        }
        check(engine.restore(from: snapshot),
              "restart accepts the remaining display projection (\(StatePersistence.rejection(of: snapshot) ?? "ok"))")
        shown.insert(late)
        shown.insert(lateFloat)
        shown.insert(latePin)
        engine.fullReconcile()
        let grafted = engine.store.workspaces(for: survivor.id).first { $0.id == 2 }
        check(grafted?.floating[lateFloat] != nil && floatRecord.tilingMode == .userFloating
              && !floatRecord.isTiled,
              "the archived float keeps its reason: a float in the grafted workspace")
        check(engine.pinnedPlacements[latePin]?.monitor == survivor.id
              && engine.pinnedPlacements[latePin]?.frame == survivor.frame,
              "the archived pin follows its window to the survivor")
        let saved = engine.snapshotForPersistence()
        let savedFloat = saved.monitors.first?.workspaces.first { $0.id == 2 }?.floating.first { $0.id == lateFloat }
        check(StatePersistence.rejection(of: saved) == nil && savedFloat?.disposition == .userFloating,
              "the grafted workspace saves with its float (got \(StatePersistence.rejection(of: saved) ?? "ok"))")
    }

    /// A context the file archived under a stale display id is keyed by the display's current id:
    /// the shutdown restore, the snapshot and the audit read that id.
    mutating func hibernatedContextTakesTheDisplaysCurrentID() {
        let survivor = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000001"
        )
        let returned = MonitorInfo(
            id: 903, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 101_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000002"
        )
        let session = "stale-monitor-id-fixture"
        let live: WindowId = 995_861
        let archived: WindowId = 995_862
        let liveRecord = Self.isolatedRecord(live, on: survivor, space: 7)
        liveRecord.offScreen = false
        let snapshot = StatePersistence.Snapshot(
            monitors: [StatePersistence.MonitorSnapshot(
                monitorID: survivor.id,
                activeWorkspaceID: 1,
                workspaces: [StatePersistence.WorkspaceSnapshot(
                    id: 1, state: WorkspaceState(columns: [[live]], focused: live)
                )],
                displayUUID: survivor.uuid,
                nativeSpaceID: 7,
                windowServerSession: session,
                monitorFrame: survivor.frame
            )],
            focusedWindowID: live,
            inactiveMonitors: [StatePersistence.MonitorSnapshot(
                monitorID: 902,
                activeWorkspaceID: 2,
                workspaces: [StatePersistence.WorkspaceSnapshot(
                    id: 2, state: WorkspaceState(columns: [[archived]], focused: archived)
                )],
                displayUUID: returned.uuid,
                nativeSpaceID: 8,
                windowServerSession: session,
                monitorFrame: returned.frame
            )]
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [survivor, returned])
        Self.scriptedPlatform(of: engine).session = session
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [survivor.id: 7, returned.id: 9]
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: [live], frameUpdates: [:], discovered: [liveRecord],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: [live])
        }
        check(engine.restore(from: snapshot) && engine.hibernatedWindowIDs.contains(archived),
              "the archived Space of the reconnected display hibernates")
        check(engine.spaceContexts.keys.allSatisfy { $0.monitor == returned.id },
              "the hibernated box is keyed by the display's current id (got \(engine.spaceContexts.keys.map(\.monitor)))")
        let saved = engine.snapshotForPersistence()
        check(saved.inactiveMonitors?.allSatisfy { $0.monitorID == returned.id } == true,
              "the file names the display's current id")
        check(engine.audit().isEmpty, "the engine audits clean")
    }

    mutating func reclaimResolvesMaximumOriginCollisions() {
        let holder = Self.isolatedDisplay(901, x: 0)
        let returned = Self.isolatedDisplay(902, x: 1000)
        for archived in [false, true] {
            let engine = Self.engineFixture(monitors: [holder])
            engine.spaceOfDisplay = [holder.id: 7]
            for id in 1...2 {
                let record = Self.isolatedRecord(WindowId(id), on: holder, space: 7)
                engine.catalog.register(record)
                let workspace = engine.store.ensureWorkspace(id: id, for: holder.id)!
                workspace.state = WorkspaceState(columns: [[record.windowID]])
                workspace.graftedFrom = returned.displayIdentity
                workspace.graftedOriginID = Int.max
            }
            if archived {
                let key = Engine.SpaceContextKey(monitor: holder.id, space: 7, uuid: holder.uuid)
                engine.spaceContexts[key] = engine.snapshotSpaceContext(for: holder.id)
                engine.store.installContext(nil, for: holder.id)
                engine.spaceOfDisplay = [holder.id: 9]
            }
            _ = engine.updateDisplayContexts(to: [holder, returned])
            engine.commitSpaceSnapshot(.init(displays: [holder.id: .init(id: archived ? 9 : 7, isUserSpace: true),
                                                        returned.id: .init(id: 8, isUserSpace: true)],
                                             focusedSpace: 8, separateSpaces: true))
            let workspaces = engine.store.workspaces(for: returned.id).filter { !$0.state.columns.isEmpty }
            check(Set(workspaces.map(\.id)) == [1, Int.max]
                  && Set(workspaces.flatMap { $0.state.columns.flatMap { $0 } }) == [1, 2],
                  "duplicate maximum origins restore both windows with distinct IDs (archived: \(archived))")
        }
    }

    mutating func restartReclaimsGraftArchivedBySpaceSwitch() {
        let survivor = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000001"
        )
        let retired = MonitorInfo(
            id: 902, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 101_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000002"
        )
        let session = "archived-graft-reclaim-fixture"
        let window = Self.isolatedRecord(995_836, on: retired, space: 8)
        window.offScreen = false
        let live: Set<WindowId> = [window.windowID]
        func scan(_ known: Set<WindowId>) -> CatalogScan {
            .init(knownAtScanStart: known, seen: live, frameUpdates: [:], discovered: [window],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: live)
        }

        let before = Self.isolatedEngine(config: Config(), monitors: [survivor, retired])
        Self.scriptedPlatform(of: before).session = session
        before.activeSpaceID = 8
        before.spaceOfDisplay = [survivor.id: 7, retired.id: 8]
        before.stateWriter = StateWriter { _ in true }
        before.catalog.register(window)
        SelfTest.scriptedPlatform(of: before).readScan = { known, _ in scan(known) }
        before.store.activeWorkspace(for: retired.id)!.state =
            WorkspaceState(columns: [[window.windowID]], focused: window.windowID)
        before.focusedWindowID = nil

        _ = before.updateDisplayContexts(to: [survivor])
        check(before.store.workspaces(for: survivor.id).contains { $0.graftedFrom == retired.displayIdentity },
              "fixture: the retired display's workspace rehosts on the survivor")

        before.spaceContexts[Engine.SpaceContextKey(monitor: survivor.id, space: 7, uuid: survivor.uuid)] =
            before.snapshotSpaceContext(for: survivor.id)
        before.store.installContext(nil, for: survivor.id)
        before.spaceOfDisplay = [survivor.id: 9]
        before.activeSpaceID = 9
        let saved = before.snapshotForPersistence()
        check(saved.inactiveMonitors?.isEmpty == false,
              "fixture: the grafted list persists as a dormant context")

        let after = Self.isolatedEngine(config: Config(), monitors: [survivor])
        Self.scriptedPlatform(of: after).session = session
        after.activeSpaceID = 9
        after.spaceOfDisplay = [survivor.id: 9]
        after.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedPlatform(of: after).readScan = { known, _ in scan(known) }
        check(after.restore(from: saved), "the successor restores the snapshot")

        let returned = MonitorInfo(id: 903, workArea: retired.workArea, frame: retired.frame, uuid: retired.uuid)
        _ = after.updateDisplayContexts(to: [survivor, returned])
        after.commitSpaceSnapshot(.init(displays: [survivor.id: .init(id: 9, isUserSpace: true),
                                                  returned.id: .init(id: 8, isUserSpace: true)],
                                        focusedSpace: 9, separateSpaces: true))
        let list = after.store.workspaces(for: returned.id)
        check(list.count == 1 && list[0].id == 1 && list[0].state.columns == [[window.windowID]],
              "the returning display reclaims the grafted workspace with its origin id")
        check(after.assignment(of: window.windowID)?.monitor == returned.id
              && after.store.location(of: window.windowID) != nil,
              "the reconnected display owns the grafted window again")
        let written = after.lastApplied[window.windowID]
        check(written.map { box in
            box.x >= returned.workArea.x - 0.5
                && box.x + box.width <= returned.workArea.x + returned.workArea.width + 0.5
                && box.y >= returned.workArea.y - 0.5
                && box.y + box.height <= returned.workArea.y + returned.workArea.height + 0.5
        } == true,
              "the reclaimed window is written inside the returning display's work area, not the dormant sliver")
    }

    mutating func restartReclaimsGraftWithItsOverrides() {
        let survivor = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000001"
        )
        let retired = MonitorInfo(
            id: 902, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 101_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000002"
        )
        let session = "restart-reclaim-overrides-fixture"
        let window = Self.isolatedRecord(995_860, on: retired, space: 8)
        window.offScreen = false
        let live: Set<WindowId> = [window.windowID]
        func scan(_ known: Set<WindowId>) -> CatalogScan {
            .init(knownAtScanStart: known, seen: live, frameUpdates: [:], discovered: [window],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: live)
        }
        var config = Config()
        config.visibleColumns = 3

        let before = Self.isolatedEngine(config: config, monitors: [survivor, retired])
        Self.scriptedPlatform(of: before).session = session
        before.activeSpaceID = 8
        before.spaceOfDisplay = [survivor.id: 7, retired.id: 8]
        before.stateWriter = StateWriter { _ in true }
        before.catalog.register(window)
        SelfTest.scriptedPlatform(of: before).readScan = { known, _ in scan(known) }
        before.store.activeWorkspace(for: retired.id)!.state =
            WorkspaceState(columns: [[window.windowID]], focused: window.windowID)
        before.focusedWindowID = nil
        before.setColumns(.count(4), monitorID: retired.id)
        _ = Self.claimScriptedRegion(before, monitor: retired.id, width: 600, open: false)
        Self.scriptedRegion(of: before).source?.setRegionWidth(600, on: retired.display)
        check(
            before.visibleColumns(on: retired.id) == 4
                && near(before.regionWidthsByDisplay[retired.display] ?? 0, 600),
            "fixture: the retiring display carries its density and its owner's width"
        )

        _ = before.updateDisplayContexts(to: [survivor])
        check(
            before.store.workspaces(for: survivor.id).contains { $0.graftedFrom == retired.displayIdentity },
            "fixture: the retired display's workspace rehosts on the survivor"
        )

        before.spaceContexts[Engine.SpaceContextKey(monitor: survivor.id, space: 7, uuid: survivor.uuid)] =
            before.snapshotSpaceContext(for: survivor.id)
        before.store.installContext(nil, for: survivor.id)
        before.spaceOfDisplay = [survivor.id: 9]
        before.activeSpaceID = 9
        let saved = before.snapshotForPersistence()

        let after = Self.isolatedEngine(config: config, monitors: [survivor])
        Self.scriptedPlatform(of: after).session = session
        after.activeSpaceID = 9
        after.spaceOfDisplay = [survivor.id: 9]
        after.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedPlatform(of: after).readScan = { known, _ in scan(known) }
        _ = Self.claimScriptedRegion(after, monitor: survivor.id, width: 250, open: false)
        check(after.restore(from: saved), "the successor restores the snapshot")

        let returned = MonitorInfo(id: 903, workArea: retired.workArea, frame: retired.frame, uuid: retired.uuid)
        _ = after.updateDisplayContexts(to: [survivor, returned])
        after.commitSpaceSnapshot(.init(displays: [survivor.id: .init(id: 9, isUserSpace: true),
                                                  returned.id: .init(id: 8, isUserSpace: true)],
                                        focusedSpace: 9, separateSpaces: true))
        let list = after.store.workspaces(for: returned.id)
        check(
            list.count == 1 && list[0].id == 1 && list[0].state.columns == [[window.windowID]],
            "the returning display reclaims its grafted workspace with its origin id"
        )
        check(
            after.visibleColumns(on: returned.id) == 4,
            "the restart reclaim keeps the column count the display had"
        )
        check(
            near(after.regionWidthsByDisplay[returned.display] ?? 0, 600),
            "the restart reclaim keeps the width the owner kept for the display"
        )
    }

    mutating func dormantContextKeepsWorkspaceAfterReclaim() {
        let survivor = MonitorInfo(
            id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 100_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000001"
        )
        let retired = MonitorInfo(
            id: 902, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800),
            frame: Box(x: 101_000, y: 0, width: 1000, height: 800),
            uuid: "00000000-0000-0000-0000-000000000002"
        )
        let session = "dormant-reclaim-fixture"
        let window = Self.isolatedRecord(995_847, on: retired, space: 8)
        window.offScreen = false
        let live: Set<WindowId> = [window.windowID]
        func scan(_ known: Set<WindowId>) -> CatalogScan {
            .init(knownAtScanStart: known, seen: live, frameUpdates: [:], discovered: [window],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: live)
        }

        let before = Self.isolatedEngine(config: Config(), monitors: [survivor, retired])
        Self.scriptedPlatform(of: before).session = session
        before.activeSpaceID = 8
        before.spaceOfDisplay = [survivor.id: 7, retired.id: 8]
        before.stateWriter = StateWriter { _ in true }
        before.catalog.register(window)
        SelfTest.scriptedPlatform(of: before).readScan = { known, _ in scan(known) }
        before.store.activeWorkspace(for: retired.id)!.state =
            WorkspaceState(columns: [[window.windowID]], focused: window.windowID)
        before.focusedWindowID = window.windowID

        _ = before.updateDisplayContexts(to: [survivor])
        guard let graft = before.store.workspaces(for: survivor.id).first(where: { $0.graftedFrom == retired.displayIdentity }),
            before.store.activeWorkspace(for: survivor.id) === graft
        else {
            check(false, "fixture: the survivor follows the retired display's rehosted workspace")
            return
        }

        before.spaceContexts[Engine.SpaceContextKey(monitor: survivor.id, space: 7, uuid: survivor.uuid)] =
            before.snapshotSpaceContext(for: survivor.id)
        before.store.installContext(nil, for: survivor.id)
        before.spaceOfDisplay = [survivor.id: 9]
        before.activeSpaceID = 9
        let saved = before.snapshotForPersistence()
        check(saved.inactiveMonitors?.first { $0.nativeSpaceID == 7 }?.workspaces.map(\.id) == [graft.id],
              "fixture: the dormant context holds the graft alone")

        let after = Self.isolatedEngine(config: Config(), monitors: [survivor])
        Self.scriptedPlatform(of: after).session = session
        after.activeSpaceID = 9
        after.spaceOfDisplay = [survivor.id: 9]
        after.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedPlatform(of: after).readScan = { known, _ in scan(known) }
        check(after.restore(from: saved), "the successor restores the snapshot")

        let returned = MonitorInfo(id: 903, workArea: retired.workArea, frame: retired.frame, uuid: retired.uuid)
        _ = after.updateDisplayContexts(to: [survivor, returned])
        after.commitSpaceSnapshot(.init(displays: [survivor.id: .init(id: 9, isUserSpace: true),
                                                  returned.id: .init(id: 8, isUserSpace: true)],
                                        focusedSpace: 9, separateSpaces: true))
        check(after.store.workspaces(for: returned.id).count == 1,
              "the returning display reclaims the grafted workspace")

        after.commitSpaceSnapshot(.init(displays: [survivor.id: .init(id: 7, isUserSpace: true),
                                                  returned.id: .init(id: 8, isUserSpace: true)],
                                        focusedSpace: 7, separateSpaces: true))
        check(!after.store.workspaces(for: survivor.id).isEmpty
              && after.store.activeWorkspace(for: survivor.id) != nil,
              "switching back to the reclaimed Space leaves the survivor a daemon workspace")
        let next = after.snapshotForPersistence()
        check(StatePersistence.isValid(next), "the projection after switching back is valid")
        let temporary = NSTemporaryDirectory() + "wm-test-state-\(getpid()).json"
        defer { try? FileManager.default.removeItem(atPath: temporary) }
        check(StatePersistence.save(next, to: temporary), "persistence keeps running after the reclaim")
    }

    mutating func restartWaitsForAXReadiness() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let first = Self.isolatedRecord(995_831, on: monitor, space: 7)
        let delayed = Self.isolatedRecord(995_832, on: monitor, space: 7)
        let floating = Self.isolatedRecord(995_833, on: monitor, space: 7)
        floating.tilingMode = .userFloating
        let before = Self.isolatedEngine(config: Config(), monitors: [monitor])
        Self.scriptedPlatform(of: before).session = "readiness-fixture"
        before.activeSpaceID = 7
        before.spaceOfDisplay = [monitor.id: 7]
        for record in [first, delayed, floating] { before.catalog.register(record) }
        before.store.activeWorkspace(for: monitor.id)!.state.columns = [[first.windowID]]
        before.store.selectWorkspace(id: 9, for: monitor.id)
        before.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[delayed.windowID]], focused: delayed.windowID)
        before.store.activeWorkspace(for: monitor.id)!.floating[floating.windowID] = floating.frame
        let saved = before.snapshotForPersistence()
        let after = Self.isolatedEngine(config: Config(), monitors: [monitor])
        Self.scriptedPlatform(of: after).session = Self.scriptedPlatform(of: before).session
        after.activeSpaceID = 7
        after.spaceOfDisplay = [monitor.id: 7]
        after.stateWriter = StateWriter { _ in true }
        var ready = false
        let live = Set([first.windowID, delayed.windowID, floating.windowID])
        SelfTest.scriptedPlatform(of: after).readScan = { known, _ in
            let records = ready ? [first, delayed, floating] : [first]
            return .init(knownAtScanStart: known, seen: Set(records.map(\.windowID)), frameUpdates: [:],
                         discovered: records, observedAt: CFAbsoluteTimeGetCurrent(), offScreen: live, listed: live)
        }
        check(after.restore(from: saved), "restart accepts its identified snapshot while one app's AX is unready")
        check(after.snapshotForPersistence().monitors == saved.monitors,
              "an AX timeout during restart must not delete a still-live window's saved membership")
        ready = true
        after.fullReconcile()
        check(after.snapshotForPersistence().monitors == saved.monitors,
              "late AX readiness must fill the original slot, not readopt into the active workspace")
        SelfTest.scriptedPlatform(of: after).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: [], frameUpdates: [:], discovered: [],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: nil)
        }
        after.fullReconcile()
        check(after.catalog.records[floating.windowID] === floating && floating.tilingMode == .userFloating
              && after.snapshotForPersistence().monitors == saved.monitors,
              "an unavailable WindowServer list preserves both placement and floating disposition")
        var writes = 0
        after.stateWriter = StateWriter { _ in writes += 1; return true }
        check(after.prepareHandover() && writes == 0,
              "handover during a failed server scan keeps the last good checkpoint")
    }

    mutating func restartWaitsForSpaceTopology() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let record = Self.isolatedRecord(995_841, on: a, space: 7)
        let before = Self.isolatedEngine(config: Config(), monitors: [a, b])
        Self.scriptedPlatform(of: before).session = "topology-readiness-fixture"
        before.activeSpaceID = 7
        before.spaceOfDisplay = [a.id: 7, b.id: 8]
        before.catalog.register(record)
        before.store.selectWorkspace(id: 9, for: a.id)
        before.store.activeWorkspace(for: a.id)!.state = WorkspaceState(columns: [[record.windowID]], focused: record.windowID)
        let saved = before.snapshotForPersistence()
        for alreadyBound in [false, true] {
            let after = Self.isolatedEngine(config: Config(), monitors: [a, b])
            Self.scriptedPlatform(of: after).session = Self.scriptedPlatform(of: before).session
            if alreadyBound { after.spaceOfDisplay = before.spaceOfDisplay }
            after.suspendedDisplays = [a.id, b.id]
            after.stateWriter = StateWriter { _ in true }
            SelfTest.scriptedPlatform(of: after).readScan = { known, _ in
                .init(knownAtScanStart: known, seen: [record.windowID], frameUpdates: [:], discovered: [record],
                      observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [record.windowID])
            }
            check(after.restore(from: saved), "unknown topology defers restore instead of rebuilding")
            check(StatePersistence.isValid(after.snapshotForPersistence()), "a deferred restore remains persistable")
            after.commitSpaceSnapshot(.init(displays: [a.id: .init(id: 7, isUserSpace: true), b.id: .init(id: 8, isUserSpace: true)],
                                             focusedSpace: 7, separateSpaces: true))
            check(after.snapshotForPersistence().monitors == saved.monitors,
                  "confirmed topology installs the deferred projection, including a previously known suspended owner")
        }
    }

    mutating func rebuildHandoverPreservesLayout() {
        let monitor = MonitorInfo(id: 901,
            workArea: Box(x: 100_000, y: 56, width: 2560, height: 1608),
            frame: Box(x: 100_000, width: 2560, height: 1664),
            uuid: "00000000-0000-0000-0000-000000000001")
        let ids: [WindowId] = [994_901, 994_902, 994_903, 994_904, 994_905, 994_906]
        let records = ids.map { Self.isolatedRecord($0, on: monitor, space: 5) }
        func engine() -> Engine {
            let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
            Self.scriptedPlatform(of: engine).session = "restart-fixture-session"
            Self.scriptedPlatform(of: engine).spaces = { _ in .init(displays: [monitor.id: .init(id: 5, isUserSpace: true)],
                focusedSpace: 5, separateSpaces: false) }
            SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
                .init(knownAtScanStart: known, seen: Set(ids), frameUpdates: [:], discovered: records,
                      observedAt: CFAbsoluteTimeGetCurrent(), offScreen: Set(ids))
            }
            engine.startSpaceTracking()
            return engine
        }
        let before = engine()
        for record in records { before.catalog.register(record) }
        before.store.selectWorkspace(id: 2, for: monitor.id)
        before.store.setActiveWorkspace(index: 0, for: monitor.id)
        let workspace = before.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[ids[0], ids[1]], [ids[2]], [ids[3]], [ids[4]]],
                                         viewport: 1276, focused: ids[3])
        workspace.state.displayedPage = DisplayedPage(anchorWindow: ids[2], columnCount: 2)
        before.store.workspaces(for: monitor.id)[1].state = WorkspaceState(columns: [[ids[5]]], focused: ids[5])
        before.focusedWindowID = ids[5]
        let expected = before.snapshotForPersistence()
        let expectedBoxes = before.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        var saved: StatePersistence.Snapshot?
        before.stateWriter = StateWriter { snapshot in saved = snapshot; return true }
        check(before.prepareHandover(), "fixture graceful rebuild handover saves its model")
        guard let saved else { check(false, "handover produced a snapshot"); return }
        let after = engine()
        after.stateWriter = StateWriter { _ in true }
        check(after.restore(from: saved), "successor restores the identified handover projection")
        check(after.snapshotForPersistence().monitors == expected.monitors,
              "rebuild must preserve columns, active workspace, viewport and displayed-page anchor")
        check(after.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0) == expectedBoxes,
              "rebuild must preserve visible window target frames, not just workspace membership")
    }
}

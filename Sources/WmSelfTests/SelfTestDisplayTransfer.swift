import Foundation
import WmCore
import WmKernel

extension SelfTest {
    mutating func brandNewMonitorManagesOnlyItsOwnWindows() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 56, width: 2560, height: 1608),
                            frame: Box(x: 100_000, width: 2560, height: 1664),
                            uuid: "00000000-0000-0000-0000-000000000001")
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let resident = Self.isolatedRecord(996_201, on: a, space: 7)
        resident.offScreen = false
        engine.catalog.register(resident)
        var liveIDs: Set<WindowId> = [resident.windowID]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: liveIDs, frameUpdates: [:], discovered: [],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: liveIDs)
        }
        let source = engine.store.activeWorkspace(for: a.id)!
        source.state = WorkspaceState(columns: [[resident.windowID]], focused: resident.windowID)
        engine.focusedWindowID = resident.windowID

        let c = MonitorInfo(id: 903, workArea: Box(x: 102_560, y: 0, width: 3840, height: 2103),
                            frame: Box(x: 102_560, width: 3840, height: 2160),
                            uuid: "00000000-0000-0000-0000-000000000003")
        _ = engine.updateDisplayContexts(to: [a, c])
        check(engine.store.workspaces(for: c.id).count == 1
            && engine.store.workspaces(for: c.id).allSatisfy { $0.graftedFrom == nil },
              "a brand-new monitor starts with one fresh workspace")
        check(engine.assignment(of: resident.windowID)?.monitor == a.id,
              "adding a monitor never adopts the resident's windows")

        engine.commitSpaceSnapshot(.init(displays: [a.id: .init(id: 7, isUserSpace: true),
                                                    c.id: .init(id: 9, isUserSpace: true)],
                                         focusedSpace: 7, separateSpaces: true))
        check(engine.spaceOfDisplay[c.id] == 9 && !engine.suspendedDisplays.contains(c.id),
              "the newcomer binds its Space and lifts its suspension at confirmation")

        let newcomer = Self.isolatedRecord(996_202, on: c, space: 9)
        newcomer.offScreen = false
        engine.catalog.register(newcomer)
        liveIDs.insert(newcomer.windowID)
        engine.focusedWindowID = nil
        engine.fullReconcile()
        check(engine.assignment(of: newcomer.windowID)?.monitor == c.id,
              "a window on the newcomer adopts into the newcomer")
        check(engine.assignment(of: resident.windowID)?.monitor == a.id,
              "the resident keeps its display across the newcomer's adoption")

        _ = engine.updateDisplayContexts(to: [a])
        check(engine.store.workspaces(for: a.id).contains { $0.graftedFrom == c.uuid },
              "unplugging the newcomer grafts its workspace onto the survivor")
        check(engine.assignment(of: resident.windowID)?.monitor == a.id,
              "the survivor's own windows keep their display")
        engine.focusController.cancelPendingFocus()
    }

    mutating func originShiftDoesNotParkSurvivingDisplays() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 56, width: 2560, height: 1608),
                            frame: Box(x: 100_000, width: 2560, height: 1664),
                            uuid: "00000000-0000-0000-0000-000000000001")
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let resident = Self.isolatedRecord(996_203, on: a, space: 7)
        resident.offScreen = false
        engine.catalog.register(resident)
        let ids: Set<WindowId> = [resident.windowID]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: [:], discovered: [],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: ids)
        }
        let source = engine.store.activeWorkspace(for: a.id)!
        source.state = WorkspaceState(columns: [[resident.windowID]], focused: resident.windowID)
        engine.focusedWindowID = resident.windowID

        let aShifted = MonitorInfo(id: 904, workArea: Box(x: 101_000, y: 56, width: 2560, height: 1608),
                                   frame: Box(x: 101_000, width: 2560, height: 1664),
                                   uuid: "00000000-0000-0000-0000-000000000001")
        let c = MonitorInfo(id: 903, workArea: Box(x: 103_560, y: 0, width: 3840, height: 2103),
                            frame: Box(x: 103_560, width: 3840, height: 2160),
                            uuid: "00000000-0000-0000-0000-000000000003")
        let affected = engine.updateDisplayContexts(to: [aShifted, c])
        check(engine.lastApplied[resident.windowID] == nil,
              "an origin-shifted surviving display's windows are never parked")
        check(affected.contains(aShifted.id),
              "the shifted display is affected so its archive restores")
        check(engine.assignment(of: resident.windowID)?.monitor == aShifted.id,
              "the archive restore reinstalls the shifted display's workspace")
        check(engine.store.workspaces(for: aShifted.id).contains {
            $0.state.columns == [[resident.windowID]]
        }, "the shifted display's membership survives the reconfiguration")
        engine.focusController.cancelPendingFocus()
    }

    mutating func archiveRestoreRetagsStaleSpaces() {
        let a = MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 56, width: 2560, height: 1608),
                            frame: Box(x: 100_000, width: 2560, height: 1664),
                            uuid: "00000000-0000-0000-0000-000000000001")
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let resident = Self.isolatedRecord(996_204, on: a, space: 999)
        resident.offScreen = false
        engine.catalog.register(resident)
        let ids: Set<WindowId> = [resident.windowID]
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: ids, frameUpdates: [:], discovered: [],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: ids)
        }
        let source = engine.store.activeWorkspace(for: a.id)!
        source.state = WorkspaceState(columns: [[resident.windowID]], focused: resident.windowID)
        engine.focusedWindowID = resident.windowID

        let aShifted = MonitorInfo(id: 904, workArea: Box(x: 101_000, y: 56, width: 2560, height: 1608),
                                   frame: Box(x: 101_000, width: 2560, height: 1664),
                                   uuid: "00000000-0000-0000-0000-000000000001")
        _ = engine.updateDisplayContexts(to: [aShifted])
        check(resident.spaceID == 7,
              "an archive restore retags a stale Space id to the display's Space")
        check(engine.assignment(of: resident.windowID)?.monitor == aShifted.id,
              "a stale-tagged member keeps its workspace through the restore")
        check(engine.store.workspaces(for: aShifted.id).contains {
            $0.state.columns == [[resident.windowID]]
        }, "the restored workspace keeps the stale-tagged member's column")
        engine.focusController.cancelPendingFocus()
    }

    mutating func instantPublicationDrainsParkObligation() {
        let monitor = MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 56, width: 2560, height: 1608),
                                  frame: Box(x: 100_000, width: 2560, height: 1664))
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let stranded = Self.isolatedRecord(996_208, on: monitor, space: 7)
        stranded.offScreen = false
        engine.catalog.register(stranded)
        _ = engine.store.ensureWorkspace(id: 1, for: monitor.id)
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        engine.store.selectWorkspace(id: 2, for: monitor.id)
        engine.store.workspace(id: 1, for: monitor.id)!.state.columns = [[stranded.windowID]]
        let layoutSize = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[stranded.windowID]
            .map { ($0.width, $0.height) }
        let expectedPark = engine.parkFrame(for: stranded, monitor: monitor, size: layoutSize)
        engine.deferred.parks = [(monitor.id, 1)]
        _ = engine.publishBoxes(monitor: monitor, animated: false)
        check(engine.lastApplied[stranded.windowID] == expectedPark,
              "an instant publication parks the killed slide's outgoing workspace")
        check(engine.deferred.parks.isEmpty,
              "the inherited park obligation is consumed, not left queued")
        engine.focusController.cancelPendingFocus()
    }

    mutating func instantPublicationDrainsDeferredAdoption() {
        var config = Config()
        config.animationDurationMs = 60
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        Self.scriptedPlatform(of: engine).pointer = { Point(x: monitor.frame.x + 200, y: 200) }
        let resident = Self.isolatedRecord(996_221, on: monitor, space: 7)
        resident.offScreen = false
        engine.catalog.register(resident)
        engine.store.activeWorkspace(for: monitor.id)!.state =
            WorkspaceState(columns: [[resident.windowID]], focused: resident.windowID)
        engine.focusedWindowID = resident.windowID
        engine.relayout(monitor: monitor, animated: true)
        check(engine.slideInFlight(on: monitor.id),
              "fixture: the animated publication is in flight, so a created window defers")
        let newcomer = Self.isolatedRecord(996_222, on: monitor, space: 7)
        newcomer.offScreen = false
        engine.catalog.register(newcomer)
        engine.adoptCreatedWindow(newcomer)
        check(engine.deferred.adoptions == [newcomer.windowID],
              "fixture: the created window waits for the running publication to settle")
        engine.relayout(monitor: monitor, animated: false)
        let index = engine.store.activeWorkspaceIndex(for: monitor.id)
        let target = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: index)
        check(engine.assignment(of: newcomer.windowID) != nil,
              "an instant publication inherits the killed settle's deferred adoption")
        check(target[newcomer.windowID] != nil
              && engine.lastApplied[newcomer.windowID] == target[newcomer.windowID],
              "the inherited adoption is written at its stored slot")
        check(target[resident.windowID] != nil
              && engine.lastApplied[resident.windowID] == target[resident.windowID],
              "the resident is written at its reflowed slot, not the pre-adoption frame")
        check(engine.deferred.adoptions.isEmpty,
              "the inherited adoption obligation is consumed, not left queued")

        let pruned = Self.isolatedEngine(config: config, monitors: [monitor])
        pruned.activeSpaceID = 7
        pruned.spaceOfDisplay = [monitor.id: 7]
        pruned.stateWriter = StateWriter { _ in true }
        let kept = Self.isolatedRecord(996_231, on: monitor, space: 7)
        kept.offScreen = false
        pruned.catalog.register(kept)
        _ = pruned.store.ensureWorkspace(id: 1, for: monitor.id)
        _ = pruned.store.ensureWorkspace(id: 2, for: monitor.id)
        pruned.store.selectWorkspace(id: 2, for: monitor.id)
        pruned.store.workspace(id: 2, for: monitor.id)!.state =
            WorkspaceState(columns: [[kept.windowID]], focused: kept.windowID)
        pruned.deferred.prunes.insert(monitor.id)
        _ = pruned.publishBoxes(monitor: monitor, animated: false)
        let keptTarget = pruned.resolveTargetBoxes(
            monitor: monitor, workspaceIndex: pruned.store.activeWorkspaceIndex(for: monitor.id))
        check(keptTarget[kept.windowID] != nil
              && pruned.lastApplied[kept.windowID] == keptTarget[kept.windowID],
              "an inherited prune publishes the active workspace's frames, not the shifted index's")
        check(pruned.deferred.prunes.isEmpty, "the inherited prune obligation is consumed")
        engine.focusController.cancelPendingFocus()
    }

    mutating func externalDisplayAcceptsUserWindows() {
        let primary = MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 56, width: 2560, height: 1608),
                                  frame: Box(x: 100_000, width: 2560, height: 1664))
        let external = MonitorInfo(id: 902, workArea: Box(x: 102_560, y: -991, width: 3840, height: 2103),
                                   frame: Box(x: 102_560, y: -1048, width: 3840, height: 2160))
        for (a, b, sourceSpace, targetSpace) in [(primary, external, 3, 1027), (external, primary, 1027, 3)] {
            for path in ["overview", "native-drag", "created", "untagged-created"] {
                for floating in [false, true] {
                    let engine = Self.isolatedEngine(config: Config(), monitors: [primary, external])
                    engine.activeSpaceID = sourceSpace
                    engine.spaceOfDisplay = [a.id: sourceSpace, b.id: targetSpace]
                    Self.scriptedPlatform(of: engine).pointer = { Point(x: b.workArea.x + 200, y: b.workArea.y + 200) }
                    engine.stateWriter = StateWriter { _ in true }
                    let record = Self.isolatedRecord(996_101, on: a, space: sourceSpace)
                    if floating { record.tilingMode = .userFloating }
                    if path == "untagged-created" { record.spaceID = nil; record.offScreen = false }
                    engine.catalog.register(record)
                    let originalFrame = record.frame
                    let source = engine.store.activeWorkspace(for: a.id)!
                    if path == "overview" || path == "native-drag" {
                        if floating { source.floating[record.windowID] = record.frame }
                        else { source.state = WorkspaceState(columns: [[record.windowID]], focused: record.windowID) }
                        engine.focusedWindowID = record.windowID
                    }
                    switch path {
                    case "overview":
                        check(engine.overviewDrop(id: record.windowID, into: Self.workspaceAddress(engine, b.id, 0),
                                                  contentPoint: Point(x: 200, y: 200)),
                              "visible display accepts an explicit overview drop (floating=\(floating))")
                    case "native-drag":
                        engine.changes.beginDrag(record.windowID)
                        if !floating { engine.dragPreview(id: record.windowID, at: Self.workspaceAddress(engine, a.id, 0)) }
                        record.frame = Box(x: b.workArea.x + 100, y: b.workArea.y + 100, width: 400, height: 400)
                        engine.changes.interpretUserDrag(record.windowID)
                    default:
                        engine.adoptCreatedWindow(record)
                    }
                    check(engine.assignment(of: record.windowID)?.monitor == b.id,
                          "\(path) leaves the window on the requested display \(b.id) (floating=\(floating))")
                    check(record.spaceID == targetSpace && engine.canPublish(record, to: b.id),
                          "\(path) authorizes the destination's visible context, not the app's old key-window display")
                    check(source.state.columns.isEmpty && source.floating.isEmpty,
                          "\(path) leaves no duplicate source membership")
                    check(record.tilingMode == (floating ? .userFloating : .tiled),
                          "\(path) preserves the user's floating disposition")
                    let workspace = engine.store.activeWorkspace(for: b.id)!
                    let frame = floating ? workspace.floating[record.windowID]
                        : engine.resolveTargetBoxes(monitor: b, workspaceIndex: 0)[record.windowID]
                    check(frame.map { b.workArea.contains(Point(x: $0.x + $0.width / 2, y: $0.y + $0.height / 2)) } == true,
                          "\(path) publishes a visible destination frame, including negative-y display origins")
                    record.frame = originalFrame
                    record.offScreen = false
                    engine.restampDisplaySpaces()
                    check(record.spaceID == targetSpace, "a stale source frame cannot undo the committed display transfer")
                    SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
                        .init(knownAtScanStart: known, seen: [record.windowID], frameUpdates: [:], discovered: [record],
                              observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [record.windowID])
                    }
                    engine.fullReconcile()
                    check(engine.assignment(of: record.windowID)?.monitor == b.id && record.spaceID == targetSpace,
                          "reconcile preserves the destination instead of bouncing the window back")
                    check(StatePersistence.isValid(engine.snapshotForPersistence()),
                          "\(path) ownership remains persistable after moving to \(b.id) (floating=\(floating))")
                    engine.focusController.cancelPendingFocus()
                }
            }
        }
    }

    /// A pinned float of a display that leaves is shown again on the display that stays: its
    /// pin moves there with the window. (Dec 18: the window was parked on the survivor, and
    /// nothing laid the survivor out again, so the pin stayed off screen.)
    mutating func aPinnedFloatOfADisplayThatLeavesIsShownOnTheSurvivor() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let pin = Self.isolatedRecord(996_301, on: b, space: 8)
        pin.offScreen = false
        pin.tilingMode = .userFloating
        engine.catalog.register(pin)
        let frame = Box(x: b.frame.x + 200, y: 200, width: 400, height: 300)
        engine.pinnedPlacements[pin.windowID] = Engine.PinnedPlacement(monitor: b.id, frame: frame)
        engine.lastApplied[pin.windowID] = frame
        SelfTest.scriptedPlatform(of: engine).monitorList = [a]
        engine.screensChanged()
        Self.drain(pids: [pin.pid])
        SelfTest.drainMainQueue()
        let placement = engine.pinnedPlacements[pin.windowID]
        let shown = engine.lastApplied[pin.windowID] ?? Box()
        check(placement?.monitor == a.id && !Parker().isParked(shown, monitors: [a]),
              "the pin of the display that left is shown on the survivor (placement \(String(describing: placement)), applied \(shown))")
        engine.focusController.cancelPendingFocus()
    }

    /// A display that keeps its identity but takes another id has its boxed Spaces under the id
    /// it has now, so the shutdown restore finds them. (Dec 18: a box kept the id it was made
    /// under in its key, and the restore, matching on that, left the Space's windows parked.)
    mutating func boxedSpacesFollowADisplayThatChangesItsId() {
        let uuid = "11111111-2222-3333-4444-555555555555"
        let area = Box(x: 100_000, y: 0, width: 1000, height: 800)
        let before = MonitorInfo(id: 901, workArea: area, frame: area, uuid: uuid)
        let after = MonitorInfo(id: 903, workArea: area, frame: area, uuid: uuid)
        let engine = Self.isolatedEngine(config: Config(), monitors: [before])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [before.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let hidden = Self.isolatedRecord(996_401, on: before, space: 8)
        hidden.offScreen = true
        engine.catalog.register(hidden)
        var state = WorkspaceState()
        state.columns = [[hidden.windowID]]
        let workspace = Workspace(id: 1)
        workspace.state = state
        engine.spaceContexts[Engine.SpaceContextKey(monitor: before.id, space: 8, uuid: uuid)] =
            Engine.SpaceContextBox(
                workspaces: WorkspaceStore.MonitorContext(
                    workspaces: [workspace], activeIndex: 0, nextID: 1),
                monitorFrame: before.frame, focusedWindowID: nil, pinnedPlacements: [:],
                floatingDispositions: [:], region: nil, regionWidth: nil, ownedWindows: [])
        SelfTest.scriptedPlatform(of: engine).monitorList = [after]
        engine.screensChanged()
        let key = engine.spaceContexts.keys.first { $0.monitor == before.id || $0.monitor == after.id }
        check(key?.monitor == after.id,
              "the boxed Space is keyed by the id the display has now (\(String(describing: key?.monitor)))")
        engine.lastApplied[hidden.windowID] = Box(x: 99_600, y: 799, width: 400, height: 400)
        var restored: [Box] = []
        SelfTest.scriptedWriter(of: engine).write = { _, record, frame in
            if record.windowID == hidden.windowID { restored.append(frame) }
            return true
        }
        engine.shutdownRestore()
        Self.drain(pids: [hidden.pid])
        check(restored.last?.x ?? 0 >= after.frame.x,
              "the shutdown restore brings the boxed Space's window back (writes \(restored))")
        engine.focusController.cancelPendingFocus()
    }

    mutating func displayTransferRejectsUnavailableContexts() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        for reason in ["source-suspended", "target-suspended", "source-unknown", "target-unknown", "foreign"] {
            let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [a.id: 7, b.id: 8]
            let record = Self.isolatedRecord(996_111, on: a, space: 7)
            engine.catalog.register(record)
            engine.store.activeWorkspace(for: a.id)!.state = WorkspaceState(columns: [[record.windowID]], focused: record.windowID)
            engine.focusedWindowID = record.windowID
            switch reason {
            case "source-suspended": engine.suspendedDisplays = [a.id]
            case "target-suspended": engine.suspendedDisplays = [b.id]
            case "source-unknown": engine.spaceOfDisplay[a.id] = nil
            case "target-unknown": engine.spaceOfDisplay[b.id] = nil
            case "foreign": record.spaceID = 9
            default: break
            }
            let before = engine.snapshotForPersistence()
            let focus = engine.focusedWindowID
            let space = record.spaceID
            check(!engine.overviewDrop(id: record.windowID, into: Self.workspaceAddress(engine, b.id, 0),
                                       contentPoint: Point(x: 100, y: 100)), "user transfer still rejects \(reason)")
            let after = engine.snapshotForPersistence()
            check(before.monitors == after.monitors && before.inactiveMonitors == after.inactiveMonitors
                  && focus == engine.focusedWindowID && space == record.spaceID,
                  "rejected \(reason) transfer changes neither ownership, focus nor membership")
        }
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        let record = Self.isolatedRecord(996_112, on: a, space: 7)
        record.offScreen = false
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: a.id)!.state = WorkspaceState(columns: [[record.windowID]], focused: record.windowID)
        engine.focusedWindowID = record.windowID
        _ = engine.updateDisplayContexts(to: [b])
        check(engine.store.workspaces(for: b.id).contains { $0.graftedFrom == a.displayIdentity },
              "disconnect rehosts the context as a graft on the survivor")
        check(engine.overviewDrop(id: record.windowID, into: Self.workspaceAddress(engine, b.id, 0),
                                  contentPoint: Point(x: 100, y: 100)),
              "a grafted window accepts deliberate placement into the survivor's own workspace")
        check(engine.assignment(of: record.windowID)?.monitor == b.id && record.spaceID == 8,
              "the deliberate move takes ownership and the survivor's Space tag")
        engine.focusController.cancelPendingFocus()
    }

    mutating func deferredCreationKeepsRequestedDisplay() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        for deferral in ["slide", "title"] {
            let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
            if deferral == "title" {
                _ = Self.claimScriptedRegion(engine, monitor: a.id, width: 250, open: false)
                Self.scriptedRegion(of: engine).waitsForTitles = true
            }
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [a.id: 7, b.id: 8]
            var point = Point(x: b.frame.x + 200, y: 200)
            Self.scriptedPlatform(of: engine).pointer = { point }
            let record = Self.isolatedRecord(996_121, on: a, space: 7)
            engine.catalog.register(record)
            if deferral == "slide" {
                engine.transitionExtension = ScriptedTransitions()
                Self.holdTransition([996_122], on: b.id, in: engine)
            }
            engine.adoptCreatedWindow(record, titleKnown: deferral != "title")
            check(engine.assignment(of: record.windowID) == nil && engine.deferred.createdPlacements[record.windowID]?.monitor == b.id,
                  "\(deferral) defers the newcomer without losing its requested display")
            point = Point(x: a.frame.x + 200, y: 200)
            if deferral == "slide" {
                engine.stopTransitions(on: b.id)
                engine.drainPendingAdoptions(on: b.id)
            } else {
                record.title = "ordinary window"
                engine.regionTitleKnown(record.windowID)
            }
            check(engine.assignment(of: record.windowID)?.monitor == b.id && record.spaceID == 8
                  && engine.deferred.createdPlacements[record.windowID] == nil,
                  "\(deferral) completion uses the original display, not the later cursor or app frame")
        }
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        Self.scriptedPlatform(of: engine).pointer = { Point(x: b.frame.x + 200, y: 200) }
        let record = Self.isolatedRecord(996_131, on: a, space: 7)
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            .init(knownAtScanStart: known, seen: [record.windowID], frameUpdates: [:], discovered: [record],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [record.windowID])
        }
        engine.fullReconcile()
        check(engine.assignment(of: record.windowID)?.monitor == a.id && record.spaceID == 7,
              "background reconcile never uses the pointer as permission to transfer a window")
        engine.focusController.cancelPendingFocus()
    }

    mutating func createdPlacementFollowsFocusAndSmartSplit() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)

        func makeEngine(
            visibleColumns: Int = 3,
            pointer: Point?,
            columnsOnA: [[WindowId]] = [[996_201], [996_202], [996_203]],
            focused: WindowId? = 996_201
        ) -> Engine {
            var config = Config()
            config.visibleColumns = visibleColumns
            let engine = Self.isolatedEngine(config: config, monitors: [a, b])
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [a.id: 7, b.id: 8]
            Self.scriptedPlatform(of: engine).pointer = { pointer }
            for col in columnsOnA {
                for id in col {
                    let rec = Self.isolatedRecord(id, on: a, space: 7, pid: 996_200)
                    rec.offScreen = false
                    engine.catalog.register(rec)
                }
            }
            if !columnsOnA.isEmpty {
                let ws = engine.store.activeWorkspace(for: a.id)!
                ws.state = WorkspaceState(columns: columnsOnA, focused: focused)
                engine.focusedWindowID = focused
                engine.relayout(monitor: a, animated: false)
            }
            return engine
        }

        // 1. Focused monitor beats pointer monitor, and pointer on another monitor falls back
        //    to opening beside the focused column (not appending to the end of the workspace).
        do {
            let engine = makeEngine(pointer: Point(x: b.frame.x + 200, y: 200))
            let newcomer = Self.isolatedRecord(996_210, on: b, space: 8, pid: 996_299)
            engine.catalog.register(newcomer)
            engine.adoptCreatedWindow(newcomer)
            let colsA = engine.store.activeWorkspace(for: a.id)!.state.columns
            check(engine.assignment(of: newcomer.windowID)?.monitor == a.id,
                  "created tiled window prefers the focused window's monitor over the pointer's monitor")
            check(colsA == [[996_201], [996_210], [996_202], [996_203]],
                  "pointer on another monitor opens beside the focused column (got \(colsA))")
            engine.focusController.cancelPendingFocus()
        }

        // 2. Without a focused window, creation falls back to the pointer's monitor.
        do {
            let engine = makeEngine(pointer: Point(x: b.frame.x + 200, y: 200), columnsOnA: [], focused: nil)
            let newcomer = Self.isolatedRecord(996_211, on: a, space: 7, pid: 996_299)
            engine.catalog.register(newcomer)
            engine.adoptCreatedWindow(newcomer)
            check(engine.assignment(of: newcomer.windowID)?.monitor == b.id,
                  "without a focused window, created tiled window falls back to the pointer's monitor")
            engine.focusController.cancelPendingFocus()
        }

        // 3. Floating window beside its app stays on the app's monitor even when focus is elsewhere.
        do {
            let engine = makeEngine(pointer: Point(x: a.frame.x + 200, y: 200))
            let appOnB = Self.isolatedRecord(996_212, on: b, space: 8, pid: 996_250)
            appOnB.offScreen = false
            engine.catalog.register(appOnB)
            engine.store.activeWorkspace(for: b.id)!.state = WorkspaceState(columns: [[996_212]], focused: 996_212)
            let popup = Self.isolatedRecord(996_213, on: b, space: 8, classification: .floatingTracked, pid: 996_250)
            engine.catalog.register(popup)
            engine.adoptCreatedWindow(popup)
            check(engine.floatingAssignment(of: popup.windowID)?.monitor == b.id,
                  "floating window of an app on display B stays beside its app rather than jumping to focused display A")
            engine.focusController.cancelPendingFocus()
        }

        func open(_ id: WindowId, in engine: Engine, scanFirst: Bool) {
            let newcomer = Self.isolatedRecord(id, on: a, space: 7, pid: 996_299)
            newcomer.offScreen = false
            if scanFirst {
                Self.scriptedPlatform(of: engine).readScan = { known, _ in
                    let seen = known.union([id])
                    return CatalogScan(knownAtScanStart: known, seen: seen, frameUpdates: [:],
                                       discovered: [newcomer], observedAt: CFAbsoluteTimeGetCurrent(),
                                       offScreen: [], listed: seen)
                }
                engine.fullReconcile()
            } else {
                engine.catalog.register(newcomer)
            }
            engine.adoptCreatedWindow(newcomer)
        }

        // 4. Pointer inside the focused window splits along its normalized X-diagonals
        //    (left, right, exact center -> right, top, bottom).
        let cases: [(String, Double, Double, [[WindowId]])] = [
            ("left",   0.15, 0.50, [[996_220], [996_201], [996_202], [996_203]]),
            ("right",  0.85, 0.50, [[996_201], [996_220], [996_202], [996_203]]),
            ("center", 0.50, 0.50, [[996_201], [996_220], [996_202], [996_203]]),
            ("top",    0.50, 0.15, [[996_220, 996_201], [996_202], [996_203]]),
            ("bottom", 0.50, 0.85, [[996_201, 996_220], [996_202], [996_203]]),
        ]
        for (label, fx, fy, expected) in cases {
            for scanFirst in [false, true] {
                let engine = makeEngine(pointer: nil)
                let box = engine.lastApplied[996_201]!
                Self.scriptedPlatform(of: engine).pointer = {
                    Point(x: box.x + box.width * fx, y: box.y + box.height * fy)
                }
                open(996_220, in: engine, scanFirst: scanFirst)
                let cols = engine.store.activeWorkspace(for: a.id)!.state.columns
                check(cols == expected,
                      "\(label) split (scan first: \(scanFirst)): expected \(expected), got \(cols)")
                engine.focusController.cancelPendingFocus()
            }
        }

        do {
            let engine = makeEngine(pointer: nil)
            let workspace = engine.store.activeWorkspace(for: a.id)!
            workspace.state.pageGroups = [
                PageGroup(id: 1, firstColumn: 0, columnShares: [0.3, 0.4, 0.3], rowShares: [[1], [1], [1]])
            ]
            workspace.state.nextGroupId = 2
            engine.relayout(monitor: a, animated: false)
            let box = engine.lastApplied[996_201]!
            Self.scriptedPlatform(of: engine).pointer = {
                Point(x: box.x + box.width * 0.85, y: box.y + box.height * 0.5)
            }
            let newcomer = Self.isolatedRecord(996_223, on: a, space: 7, pid: 996_299)
            engine.catalog.register(newcomer)
            engine.adoptCreatedWindow(newcomer)
            check(workspace.state.columns == [[996_201], [996_223], [996_202], [996_203]],
                  "a full page still opens next to focus, got \(workspace.state.columns)")
            engine.focusController.cancelPendingFocus()
        }

        let anchor: WindowId = 996_202
        let added: WindowId = 996_224
        let visiblePairs: [(Double, Double, [[WindowId]])] = [
            (0.15, 0.5, [[added], [anchor]]),
            (0.85, 0.5, [[anchor], [added]]),
            (0.5, 0.15, [[996_201], [added, anchor]]),
            (0.5, 0.85, [[996_201], [anchor, added]]),
        ]
        for (x, y, expected) in visiblePairs {
            for scanFirst in [false, true] {
                let engine = makeEngine(visibleColumns: 2, pointer: nil, focused: anchor)
                let platform = Self.scriptedPlatform(of: engine)
                let box = engine.lastApplied[anchor]!
                platform.pointer = { Point(x: box.x + box.width * x, y: box.y + box.height * y) }
                open(added, in: engine, scanFirst: scanFirst)
                let workspace = engine.store.activeWorkspace(for: a.id)!
                let shown = Self.shownColumns(workspace, of: engine, on: a)
                check(shown == expected,
                      "keep both tiles visible (scan first: \(scanFirst)): expected \(expected), got \(shown)")
                engine.focusController.cancelPendingFocus()
            }
        }

        // 5. Pointer left behind on another (unfocused) window on the same monitor opens
        //    beside the focused column instead of splitting the stale pointer window.
        do {
            let engine = makeEngine(pointer: nil)
            let otherBox = engine.lastApplied[996_203]!
            Self.scriptedPlatform(of: engine).pointer = {
                Point(x: otherBox.x + otherBox.width * 0.5, y: otherBox.y + otherBox.height * 0.15)
            }
            let newcomer = Self.isolatedRecord(996_221, on: a, space: 7, pid: 996_299)
            engine.catalog.register(newcomer)
            engine.adoptCreatedWindow(newcomer)
            let cols = engine.store.activeWorkspace(for: a.id)!.state.columns
            check(cols == [[996_201], [996_221], [996_202], [996_203]],
                  "stale pointer on unfocused window opens beside the focused column (got \(cols))")
            engine.focusController.cancelPendingFocus()
        }

        // 6. Nil pointer opens beside the focused column instead of appending to the end.
        do {
            let engine = makeEngine(pointer: nil)
            let newcomer = Self.isolatedRecord(996_222, on: a, space: 7, pid: 996_299)
            engine.catalog.register(newcomer)
            engine.adoptCreatedWindow(newcomer)
            let cols = engine.store.activeWorkspace(for: a.id)!.state.columns
            check(cols == [[996_201], [996_222], [996_202], [996_203]],
                  "nil pointer opens beside the focused column (got \(cols))")
            engine.focusController.cancelPendingFocus()
        }
    }
}

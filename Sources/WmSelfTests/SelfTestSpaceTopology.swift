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
        engine.commitSpaceSnapshot(snapshot(9))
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
        func display(_ uuid: String, _ id: Int, type: Int = 0) -> [String: Any] {
            ["Display Identifier": uuid, "Current Space": ["ManagedSpaceID": id],
             "Spaces": [["ManagedSpaceID": id, "type": type]]]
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

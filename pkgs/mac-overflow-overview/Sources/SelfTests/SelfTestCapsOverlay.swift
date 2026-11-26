@testable import OverflowKit
import ApplicationServices
import Foundation

extension SelfTest {
    mutating func capsOverlayRules() {
        var key = CapsOverlayRules.keyDecision(enabled: true)
        check(key.toggle && key.consume, "enabled caps lock toggles and consumes")
        key = CapsOverlayRules.keyDecision(enabled: false)
        check(!key.toggle && !key.consume, "disabled caps lock is native")
        let tapLayer = InputController.capsOverlayKeyDecision(enabled: true)
        check(tapLayer.consume, "the tap layer mirrors the same policy")

        check(
            InputController.capsCorrectionFlags(.maskAlphaShift).isEmpty,
            "correction clears a lone alpha-shift"
        )
        check(
            InputController.capsCorrectionFlags([.maskAlphaShift, .maskAlternate, .maskShift])
                == [.maskAlternate, .maskShift],
            "correction keeps non-alpha bits"
        )

    }

    mutating func capsOverlayLadderRules() {
        check(
            !CapsOverlayRules.captureNeeded(heldWindow: true, frameReadable: true),
            "a live owned window needs no capture"
        )
        let readable = CapsOverlayRules.ownedWindowLadder(
            frameReadable: true, heldID: 7, ownedID: 7, misses: 2
        )
        check(
            readable.misses == 0 && !readable.release,
            "a readable frame clears the owned window's miss count"
        )

        check(
            CapsOverlayRules.captureNeeded(heldWindow: true, frameReadable: false),
            "a held owned window whose frame no longer reads goes back to the capture"
        )
        let relisted = CapsOverlayRules.ownedWindowLadder(
            frameReadable: false, heldID: 7, ownedID: 7, misses: 2
        )
        check(
            relisted.misses == 0 && !relisted.release,
            "a capture that lists the owned window again clears the miss count"
        )

        func closedPass(misses: Int) -> (misses: Int, release: Bool) {
            let capture = CapsOverlayRules.captureNeeded(heldWindow: true, frameReadable: false)
            let heldID: WindowId? = capture ? nil : 7
            return CapsOverlayRules.ownedWindowLadder(
                frameReadable: false, heldID: heldID, ownedID: 7, misses: misses
            )
        }
        let first = closedPass(misses: 0)
        check(first.misses == 1 && !first.release, "a closed owned window's first pass counts one miss")
        let second = closedPass(misses: first.misses)
        check(second.misses == 2 && !second.release, "a second pass counts two misses and keeps the overlay")
        let third = closedPass(misses: second.misses)
        check(
            third.release && third.misses == 0,
            "the third consecutive miss of a closed owned window hides the overlay and releases it"
        )

        let newcomer = CapsOverlayRules.ownedWindowLadder(
            frameReadable: false, heldID: 9, ownedID: 7, misses: 2
        )
        check(
            newcomer.misses == 0 && !newcomer.release,
            "a capture that settles on another window clears the miss count"
        )
    }

    mutating func capsOverlayLiftReleaseRules() {
        let now = CFAbsoluteTimeGetCurrent()
        let fresh = now + 2.5
        check(
            CapsOverlayRules.liftWhileFresh(
                shown: true, liftAssertUntil: fresh, now: now,
                releasedThisSummon: false, overlayWindowIsFront: false
            ),
            "a fresh summon that sits behind a sibling lifts again"
        )
        check(
            !CapsOverlayRules.liftWhileFresh(
                shown: true, liftAssertUntil: fresh, now: now,
                releasedThisSummon: false, overlayWindowIsFront: true
            ),
            "the app's own key window needs no lift"
        )
        check(
            !CapsOverlayRules.liftWhileFresh(
                shown: true, liftAssertUntil: now - 1, now: now,
                releasedThisSummon: false, overlayWindowIsFront: false
            ),
            "the tick stops lifting once the assert window expired"
        )
        check(
            !CapsOverlayRules.liftWhileFresh(
                shown: true, liftAssertUntil: fresh, now: now,
                releasedThisSummon: true, overlayWindowIsFront: false
            ),
            "a mouse-down inside the assert window keeps the focus"
        )
    }

    mutating func capsOverlayReleaseUnpinsTheReleasedWindow() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Engine(config: Config(), monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        let releasedID = WindowId(41)
        engine.catalog.floatingWindowIDs.insert(releasedID)
        let recycled = WindowRecord(
            windowID: releasedID, pid: 222, element: element, appElement: element,
            ownerName: "kitty", title: "", classification: .tiled,
            frame: Box(x: 0, y: 0, width: 100, height: 100)
        )
        engine.catalog.register(recycled)
        engine.adoptCreatedWindow(recycled)
        check(
            engine.assignments[releasedID] == nil,
            "a window that takes a still-pinned id stays out of the tiling"
        )
        let third = CapsOverlayRules.ownedWindowLadder(
            frameReadable: false, heldID: nil, ownedID: releasedID, misses: 2
        )
        check(
            third.release && third.misses == 0,
            "the third consecutive miss still releases the owned window"
        )

        engine.releaseCapsOverlayWindow(releasedID)

        check(
            !engine.catalog.floatingWindowIDs.contains(releasedID),
            "the release drops the released id's floating pin"
        )
        engine.adoptCreatedWindow(recycled)
        check(
            engine.assignments[releasedID] != nil,
            "a window that takes the released id tiles again"
        )
    }

    mutating func capsOverlayEngineGates() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Engine(config: Config(), monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        engine.catalog.register(
            WindowRecord(
                windowID: WindowId(7), pid: 111, element: element, appElement: element,
                ownerName: "kitty", title: "", classification: .tiled,
                frame: Box(x: 0, y: 0, width: 400, height: 800)
            )
        )
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(7), nil, policy: engine.modelPolicy())
        engine.lastLayoutBoxes[WindowId(7)] = Box(x: 0, y: 0, width: 400, height: 800)

        engine.overlayInteractionFrame = {
            Box(x: 400, y: 0, width: 600, height: 800)
        }
        check(
            engine.focusWindow(at: Point(x: 950, y: 400), surfaces: { [] }) == nil,
            "pointer inside the overlay frame focuses nothing"
        )
        check(
            engine.focusWindow(at: Point(x: 50, y: 400), surfaces: { [] }) == WindowId(7),
            "pointer outside the overlay frame follows the mouse"
        )
        let overlayFrame = Box(x: 400, y: 0, width: 600, height: 800)
        check(
            overlayFrame.overlaps(Box(x: 0, y: 0, width: 500, height: 800)),
            "a tile straddling the overlay edge overlaps it"
        )
        check(
            !overlayFrame.overlaps(Box(x: 0, y: 0, width: 400, height: 800)),
            "a tile beside the overlay does not overlap it"
        )
        engine.overlayInteractionFrame = nil

        let newcomer = WindowRecord(
            windowID: WindowId(8), pid: 222, element: element, appElement: element,
            ownerName: "Vivaldi", title: "", classification: .tiled,
            frame: Box(x: 0, y: 0, width: 100, height: 100)
        )
        engine.catalog.register(newcomer)
        engine.capsOverlayExpectsNewcomer = { $0.windowID == WindowId(8) }
        engine.adoptCreatedWindow(newcomer)
        check(engine.assignments[WindowId(8)] == nil, "a summon-flight newcomer stays unassigned")
        engine.capsOverlayExpectsNewcomer = nil
        engine.adoptCreatedWindow(newcomer)
        check(engine.assignments[WindowId(8)] != nil, "after the flight the newcomer tiles")
    }

    mutating func capsOverlayRetreatRules() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let policy = LayoutPolicy(visibleColumns: 2)

        let engine = Engine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        for index in 0..<2 {
            engine.catalog.register(
                WindowRecord(
                    windowID: WindowId(index + 1),
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: "Test",
                    title: "window \(index + 1)",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        for index in 0..<2 {
            Model.insert(&workspace.state, WindowId(index + 1), nil, policy: policy)
        }

        let ordinary = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(ordinary.count == 2, "retreat setup: ordinary publication covers every window")
        check(
            ordinary.values.allSatisfy { $0.overlaps(engine.tilingArea(for: monitor)) },
            "retreat setup: ordinary boxes sit in the tiling area"
        )

        workspace.overlayRetreat = true
        let retreated = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        let bottom = monitor.workArea.y + monitor.workArea.height
        check(
            retreated.values.allSatisfy { near($0.y, bottom - 1) },
            "the retreat sinks every window below the bottom edge (1pt sliver)"
        )
        check(
            zip(retreated.values.sorted { $0.x < $1.x }, ordinary.values.sorted { $0.x < $1.x })
                .allSatisfy { pair in near(pair.0.x, pair.1.x) },
            "each window keeps its x — it sinks straight down, not sideways"
        )
        check(
            retreated.values.allSatisfy { box in
                ordinary.values.contains { near($0.width, box.width) && near($0.height, box.height) }
            },
            "the retreat preserves every window's size"
        )

        workspace.overlayRetreat = false
        let restored = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(
            restored == ordinary,
            "clearing the flag restores the ordinary boxes verbatim"
        )

        var dismissed = 0
        engine.onOverlayDismiss = { dismissed += 1 }
        workspace.overlayRetreat = true
        engine.pan(monitorID: monitor.id, direction: 1)
        check(
            dismissed == 1 && !workspace.overlayRetreat,
            "a pan dismisses the overlay and clears the retreat"
        )
        workspace.overlayRetreat = true
        engine.store.selectWorkspace(id: 2, for: monitor.id)
        engine.focusedWindowID = WindowId(2)
        engine.moveNodeToWorkspace(target: .id(2), follow: false)
        engine.switchWorkspace(monitorID: monitor.id, toIndex: 0)
        workspace.overlayRetreat = true
        engine.switchWorkspace(monitorID: monitor.id, toIndex: 1)
        check(
            dismissed == 2 && !workspace.overlayRetreat,
            "a workspace switch dismisses the overlay"
        )
        engine.onOverlayDismiss = nil
    }

    mutating func capsOverlayRetreatTeardownRules() {
        let summon = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let other = MonitorInfo(
            id: 2,
            workArea: Box(x: 1000, y: 0, width: 1000, height: 800),
            frame: Box(x: 1000, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let policy = LayoutPolicy(visibleColumns: 2)
        let engine = Engine(config: config, monitors: [summon, other])
        let element = AXUIElementCreateSystemWide()
        for (monitorIndex, monitor) in [summon, other].enumerated() {
            let workspace = engine.store.workspaces(for: monitor.id)[0]
            for offset in 0..<2 {
                let id = WindowId(monitorIndex * 2 + offset + 1)
                engine.catalog.register(
                    WindowRecord(
                        windowID: id,
                        pid: pid_t(880_001 + monitorIndex * 2 + offset),
                        element: element,
                        appElement: element,
                        ownerName: "Test",
                        title: "window \(id)",
                        classification: .tiled,
                        frame: Box(x: monitor.frame.x, y: 0, width: 100, height: 100)
                    )
                )
                Model.insert(&workspace.state, id, nil, policy: policy)
            }
        }
        let ordinary = engine.resolveTargetBoxes(monitor: summon, workspaceIndex: 0)

        engine.setOverlayRetreat(on: true, monitorID: summon.id)
        let bottom = summon.workArea.y + summon.workArea.height
        check(
            engine.resolveTargetBoxes(monitor: summon, workspaceIndex: 0)
                .values.allSatisfy { near($0.y, bottom - 1) },
            "teardown setup: arming the summon monitor sinks its windows"
        )

        engine.setOverlayRetreat(on: false, monitorID: other.id)

        check(
            !engine.store.workspaces(for: summon.id)[0].overlayRetreat,
            "ending the retreat unsinks the summon monitor it was armed on"
        )
        check(
            engine.resolveTargetBoxes(monitor: summon, workspaceIndex: 0) == ordinary,
            "the summon monitor's windows return to their ordinary frames"
        )
        check(
            engine.lastLayoutBoxes.filter { ordinary.keys.contains($0.key) } == ordinary,
            "the stored layout boxes hold the restored frames"
        )
    }

    mutating func capsOverlayZenPrecedenceRules() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let policy = LayoutPolicy(visibleColumns: 2)
        let engine = Engine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        for id: WindowId in [1, 2] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: "Vivaldi",
                    title: "window \(id)",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let first = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&first.state, WindowId(1), nil, policy: policy)
        Model.insert(&first.state, WindowId(2), nil, policy: policy)

        _ = engine.store.selectWorkspace(id: 2, for: monitor.id)
        engine.focusedWindowID = WindowId(2)
        engine.moveNodeToWorkspace(target: .id(2), follow: false)
        engine.switchWorkspace(monitorID: monitor.id, toIndex: 0)

        func zenSummary() -> String {
            let records = engine.store.workspaces(for: monitor.id)
            let active = engine.store.activeWorkspace(for: monitor.id)?.id
            let fields = records.map { "workspace \($0.id) zen=\(String(describing: $0.zen))" }
            return "active=\(String(describing: active)) " + fields.joined(separator: ", ")
        }

        func zenOwnsTheMonitor() -> Bool {
            CapsOverlayRules.zenOwnsSummonMonitor(
                workspaces: engine.store.workspaces(for: monitor.id),
                activeWorkspaceID: engine.store.activeWorkspace(for: monitor.id)?.id
            )
        }

        engine.focusedWindowID = WindowId(1)
        check(engine.setZen(on: true), "zen setup: the focused window becomes the target")
        check(
            engine.store.activeWorkspace(for: monitor.id)?.id == first.id,
            "zen setup: the target's workspace is active"
        )
        check(zenOwnsTheMonitor(), "zen on the active workspace owns the summon monitor")

        check(engine.setZen(on: false), "the user ends zen")
        check(first.zen == nil, "ending zen on the active workspace clears the record's target")
        check(!zenOwnsTheMonitor(), "zen ended on the active workspace owns nothing")

        engine.focusedWindowID = WindowId(1)
        check(engine.setZen(on: true), "zen setup: zen holds the first workspace again")
        engine.switchWorkspace(monitorID: monitor.id, toIndex: 1)
        check(
            engine.store.activeWorkspace(for: monitor.id)?.id == 2,
            "leaving zen: the user is on the second workspace"
        )
        check(
            engine.store.workspaces(for: monitor.id).first(where: { $0.zen != nil })?.id == 1,
            "leaving zen keeps the target on the inactive record"
        )
        check(
            engine.lastApplied[WindowId(1)].map {
                engine.parker.isParked($0, monitors: engine.store.monitors)
            } == true,
            "leaving zen sinks the target to a corner sliver"
        )
        check(
            !zenOwnsTheMonitor(),
            "after the user leaves zen, the summon keeps the overlay up (\(zenSummary()))"
        )

        engine.focusedWindowID = WindowId(2)
        check(engine.setZen(on: true), "zen setup: the second workspace takes its own target")
        check(
            engine.store.workspaces(for: monitor.id).allSatisfy { $0.zen != nil },
            "two targets at once: each workspace carries its own target (\(zenSummary()))"
        )
        check(
            zenOwnsTheMonitor(),
            "the active workspace's target owns the monitor while the inactive workspace keeps its target (\(zenSummary()))"
        )

        check(engine.setZen(on: false), "the user ends zen on the second workspace")
        check(
            first.zen == WindowId(1),
            "ending zen on the active workspace keeps the inactive record's target"
        )
        check(
            !zenOwnsTheMonitor(),
            "a target on the inactive workspace only owns nothing (\(zenSummary()))"
        )
    }

    mutating func capsOverlayPrefersTheKeyWindow() {
        let large = AXUIElementCreateApplication(994_013)
        let key = AXUIElementCreateApplication(994_014)
        let candidates = [
            CapsOverlayRules.SummonCandidate(
                element: large,
                id: WindowId(13),
                frame: Box(x: 0, y: 0, width: 1200, height: 800)
            ),
            CapsOverlayRules.SummonCandidate(
                element: key,
                id: WindowId(14),
                frame: Box(x: 0, y: 0, width: 800, height: 600)
            ),
        ]

        let target = CapsOverlayRules.keyWindowTarget(
            candidates: candidates,
            mainID: WindowId(14)
        )
        check(
            target?.id == WindowId(14) && target?.frame.width == 800,
            "the summon targets the key window, not the larger sibling"
        )

        let fallback = CapsOverlayRules.keyWindowTarget(
            candidates: candidates,
            mainID: WindowId(15)
        )
        check(
            fallback?.id == WindowId(13) && fallback?.frame.width == 1200,
            "a key-window id outside the candidates keeps the largest fallback"
        )

        let unread = CapsOverlayRules.keyWindowTarget(
            candidates: candidates,
            mainID: nil
        )
        check(
            unread?.id == WindowId(13) && unread?.frame.width == 1200,
            "an unreadable key window keeps the largest fallback"
        )
    }
}

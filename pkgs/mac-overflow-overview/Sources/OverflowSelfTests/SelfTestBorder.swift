@testable import OverflowKit
import ApplicationServices
import Foundation

extension SelfTest {
    mutating func frameDispatchEconomyRules() {
        check(
            Engine.frameIsVisiblyNew(nil, Box(x: 0, y: 0, width: 10, height: 10)),
            "a first frame is always visibly new"
        )
        check(
            !Engine.frameIsVisiblyNew(
                Box(x: 100.0, y: 50.0, width: 400.0, height: 700.0),
                Box(x: 100.4, y: 50.2, width: 400.0, height: 700.0)
            ),
            "a sub-pixel delta is not visibly new"
        )
        check(
            Engine.frameIsVisiblyNew(
                Box(x: 100.0, y: 50.0, width: 400.0, height: 700.0),
                Box(x: 101.0, y: 50.0, width: 400.0, height: 700.0)
            ),
            "a full-pixel move is visibly new"
        )

        check(
            Animator.tickAllowed(now: 10.0, lastTickAt: nil),
            "the first fire writes"
        )
        check(
            Animator.tickAllowed(now: 10.0, lastTickAt: 9.983),
            "a 60 Hz display link (16.6 ms) always writes"
        )
        check(
            !Animator.tickAllowed(now: 10.0, lastTickAt: 9.996),
            "the second fire of a 120 Hz pair is skipped"
        )

        check(
            ActiveBorderController.pollStride(stableTicks: 0) == 6,
            "the first stable tick uses the 10 Hz rung"
        )
        check(
            ActiveBorderController.pollStride(stableTicks: 119) == 6,
            "just under 2 s of stillness stays on the 10 Hz rung"
        )
        check(
            ActiveBorderController.pollStride(stableTicks: 120) == 60,
            "the 2 s boundary steps up to the 1 Hz rung"
        )
        check(
            ActiveBorderController.pollStride(stableTicks: 599) == 60,
            "just under 10 s of stillness stays on the 1 Hz rung"
        )
        check(
            ActiveBorderController.pollStride(stableTicks: 600) == 300,
            "the 10 s boundary steps up to the 5 s rung"
        )
        check(
            ActiveBorderController.pollStride(stableTicks: 3_600) == 300,
            "a fully rested target rests on the 5 s rung"
        )

        var streak = 0
        var rungs: Set<Int> = []
        for _ in 0..<900 {
            streak = ActiveBorderController.nextStableTicks(current: streak, fast: false)
            rungs.insert(ActiveBorderController.pollStride(stableTicks: streak))
        }
        check(streak == 900, "an unbroken streak grows one tick at a time")
        check(
            rungs == [6, 60, 300],
            "an unbroken streak climbs all three rungs"
        )
        check(
            ActiveBorderController.nextStableTicks(current: 900, fast: true) == 0,
            "a fast tick resets even a fully rested streak"
        )

        func fastGate(
            targetChanged: Bool = false,
            slideInFlight: Bool = false,
            applierBusy: Bool = false,
            dragActive: Bool = false,
            recentObservedChange: Bool = false,
            recentInput: Bool = false,
            freshFrameEvidence: Bool = false
        ) -> Bool {
            ActiveBorderController.fastPoll(
                targetChanged: targetChanged,
                slideInFlight: slideInFlight,
                applierBusy: applierBusy,
                dragActive: dragActive,
                recentObservedChange: recentObservedChange,
                recentInput: recentInput,
                freshFrameEvidence: freshFrameEvidence
            )
        }
        check(!fastGate(), "a quiet tick does not force a full-rate poll")
        check(fastGate(targetChanged: true), "a target change alone polls fast")
        check(fastGate(slideInFlight: true), "our own animation alone polls fast")
        check(fastGate(applierBusy: true), "pending frame writes alone poll fast")
        check(fastGate(dragActive: true), "an armed drag alone polls fast")
        check(fastGate(recentObservedChange: true), "recently observed motion alone polls fast")
        check(fastGate(recentInput: true), "fresh pointer input alone polls fast")
        check(fastGate(freshFrameEvidence: true), "fresh external frame evidence alone polls fast")

        check(
            !ActiveBorderController.evidenceIsFresh(notedAt: nil, now: 100),
            "no note means no evidence"
        )
        check(
            ActiveBorderController.evidenceIsFresh(notedAt: 100, now: 100.016),
            "a note one tick old is fresh"
        )
        check(
            ActiveBorderController.evidenceIsFresh(
                notedAt: 100,
                now: 100 + ActiveBorderController.evidenceTTL
            ),
            "a note exactly at the TTL boundary is still fresh"
        )
        check(
            !ActiveBorderController.evidenceIsFresh(
                notedAt: 100,
                now: 100 + ActiveBorderController.evidenceTTL + 0.001
            ),
            "a note past the TTL is stale"
        )
    }

    mutating func activeBorderMotionRefreshRules() {
        let monitor = MonitorInfo(id: 931, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                                  frame: Box(x: 0, y: 0, width: 1000, height: 800))
        var config = Config()
        config.animationDurationMs = 100
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        let element = AXUIElementCreateSystemWide()
        let record = WindowRecord(
            windowID: 71, pid: 995_001, element: element, appElement: element,
            ownerName: "Fixture", title: "", classification: .tiled,
            frame: Box(x: 10, y: 10, width: 400, height: 700)
        )
        engine.catalog.register(record)
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, 71, nil, policy: LayoutPolicy(visibleColumns: 1))
        engine.applyFrame(71, Box(x: 200, y: 10, width: 400, height: 700), on: monitor.id)
        check(
            engine.lastAppliedFrame(71) == Box(x: 200, y: 10, width: 400, height: 700),
            "lastAppliedFrame reads back the dispatched frame"
        )
        check(
            engine.inFlightAppliedFrame(71) == nil,
            "no in-flight frame while nothing is moving"
        )
        engine.animator.animate(
            entries: [
                Animator.Entry(
                    id: 71, element: element,
                    from: Box(x: 200, y: 10, width: 400, height: 700),
                    to: Box(x: 600, y: 10, width: 400, height: 700),
                    monitor: monitor.id
                )
            ],
            kind: .glide
        )
        check(
            engine.inFlightAppliedFrame(71) == Box(x: 200, y: 10, width: 400, height: 700),
            "the in-flight frame reads while a glide runs"
        )
        engine.animator.finishAllNow()
        check(
            engine.inFlightAppliedFrame(71) == nil,
            "the in-flight frame closes once motion settles"
        )
    }

    mutating func borderHoverTargetRules() {
        let a = Self.isolatedDisplay(901, x: 0)
        let b = Self.isolatedDisplay(902, x: 2_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.store.activeWorkspace(for: a.id)!.state.columns = [[10], [11]]
        engine.store.activeWorkspace(for: b.id)!.state.columns = [[20], [21]]
        engine.lastLayoutBoxes = [
            10: Box(x: 8, y: 8, width: 488, height: 784),
            11: Box(x: 504, y: 8, width: 488, height: 784),
            20: Box(x: 2_008, y: 8, width: 488, height: 784),
            21: Box(x: 2_504, y: 8, width: 488, height: 784),
        ]
        engine.focusedWindowID = 10

        check(
            engine.ringHoverTarget(at: Point(x: 2_600, y: 400)) == 21,
            "hover: the window under the pointer wins even when AX focus rests on another monitor"
        )
        check(
            engine.ringHoverTarget(at: Point(x: 300, y: 400)) == 10,
            "hover: the pointer's own window resolves when focus agrees"
        )
        check(
            engine.ringHoverTarget(at: Point(x: 9_000, y: 400)) == nil,
            "hover: a pointer over no managed window resolves nothing (focus fallback applies)"
        )
        engine.lastLayoutBoxes[30] = Box(x: 999, y: 799, width: 500, height: 800)
        engine.store.activeWorkspace(for: a.id)!.state.columns.append([30])
        check(
            engine.ringHoverTarget(at: Point(x: 999.5, y: 799.5)) == nil,
            "hover: a parked corner sliver never becomes the ring target"
        )
        engine.lastLayoutBoxes[30] = nil
        engine.store.activeWorkspace(for: a.id)!.state.columns.removeLast()

        engine.store.activeWorkspace(for: a.id)!.maximized = 11
        check(
            engine.ringHoverTarget(at: Point(x: 300, y: 400)) == 11,
            "hover: a maximized window wins over the box the pointer overlaps"
        )
        engine.store.activeWorkspace(for: a.id)!.maximized = nil

        engine.store.activeWorkspace(for: a.id)!.zen = 11
        check(
            engine.ringHoverTarget(at: Point(x: 300, y: 400)) == 11,
            "hover: the zen target is the only surface under the pointer"
        )
        engine.store.activeWorkspace(for: a.id)!.zen = nil

        borderHoverMemoRules()
    }

    mutating func borderHoverMemoRules() {
        let base = ActiveBorderController.HoverKey(
            point: Point(x: 300, y: 400),
            layoutGeneration: 7,
            frameEvidence: 2,
            panelOpen: false,
            panelSelected: nil,
            panelMaximized: false,
            workspaceRouting: 5,
            writesInFlight: false
        )
        check(
            ActiveBorderController.hoverCacheHit(key: base, cached: base),
            "hover memo: an identical key reuses the cached resolution"
        )
        check(
            !ActiveBorderController.hoverCacheHit(key: base, cached: nil),
            "hover memo: an empty cache never reuses"
        )
        check(
            !ActiveBorderController.hoverCacheHit(
                key: ActiveBorderController.HoverKey(
                    point: Point(x: 301, y: 400), layoutGeneration: 7, frameEvidence: 2,
                    panelOpen: false, panelSelected: nil, panelMaximized: false,
                    workspaceRouting: 5, writesInFlight: false
                ), cached: base
            ),
            "hover memo: a moved pointer re-resolves"
        )
        check(
            !ActiveBorderController.hoverCacheHit(
                key: ActiveBorderController.HoverKey(
                    point: Point(x: 300, y: 400), layoutGeneration: 8, frameEvidence: 2,
                    panelOpen: false, panelSelected: nil, panelMaximized: false,
                    workspaceRouting: 5, writesInFlight: false
                ), cached: base
            ),
            "hover memo: a layout publication bump re-resolves"
        )
        check(
            !ActiveBorderController.hoverCacheHit(
                key: ActiveBorderController.HoverKey(
                    point: Point(x: 300, y: 400), layoutGeneration: 7, frameEvidence: 3,
                    panelOpen: false, panelSelected: nil, panelMaximized: false,
                    workspaceRouting: 5, writesInFlight: false
                ), cached: base
            ),
            "hover memo: a fresh external frame note re-resolves"
        )
        check(
            !ActiveBorderController.hoverCacheHit(
                key: ActiveBorderController.HoverKey(
                    point: Point(x: 300, y: 400), layoutGeneration: 7, frameEvidence: 2,
                    panelOpen: true, panelSelected: nil, panelMaximized: false,
                    workspaceRouting: 5, writesInFlight: false
                ), cached: base
            ),
            "hover memo: the panel opening re-resolves"
        )
        check(
            !ActiveBorderController.hoverCacheHit(
                key: ActiveBorderController.HoverKey(
                    point: Point(x: 300, y: 400), layoutGeneration: 7, frameEvidence: 2,
                    panelOpen: false, panelSelected: WindowId(99), panelMaximized: false,
                    workspaceRouting: 5, writesInFlight: false
                ), cached: base
            ),
            "hover memo: a panel slot switch re-resolves (slot switches publish nothing)"
        )
        check(
            !ActiveBorderController.hoverCacheHit(
                key: ActiveBorderController.HoverKey(
                    point: Point(x: 300, y: 400), layoutGeneration: 7, frameEvidence: 2,
                    panelOpen: false, panelSelected: nil, panelMaximized: true,
                    workspaceRouting: 5, writesInFlight: false
                ), cached: base
            ),
            "hover memo: the panel maximize flag re-resolves"
        )
        check(
            !ActiveBorderController.hoverCacheHit(
                key: ActiveBorderController.HoverKey(
                    point: Point(x: 300, y: 400), layoutGeneration: 7, frameEvidence: 2,
                    panelOpen: false, panelSelected: nil, panelMaximized: false,
                    workspaceRouting: 6, writesInFlight: false
                ), cached: base
            ),
            "hover memo: an active workspace switch re-resolves"
        )
        check(
            !ActiveBorderController.hoverCacheHit(
                key: ActiveBorderController.HoverKey(
                    point: Point(x: 300, y: 400), layoutGeneration: 7, frameEvidence: 2,
                    panelOpen: false, panelSelected: nil, panelMaximized: false,
                    workspaceRouting: 5, writesInFlight: true
                ), cached: base
            ),
            "hover memo: frame writes in flight re-resolve (retry landings)"
        )

        let a = Self.isolatedDisplay(901, x: 0)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        engine.store.activeWorkspace(for: a.id)!.state.columns = [[10], [11]]
        engine.lastLayoutBoxes = [
            10: Box(x: 8, y: 8, width: 488, height: 784),
            11: Box(x: 504, y: 8, width: 488, height: 784),
        ]
        let controller = ActiveBorderController(engine: engine)
        let pointer = Point(x: 300, y: 400)

        check(
            controller.hoverTarget(at: pointer) == 10,
            "hover memo: the first resolution answers the window under the pointer"
        )
        let missesAfterFirst = controller.hoverMemoMisses
        check(
            controller.hoverTarget(at: pointer) == 10 && controller.hoverMemoHits == 1,
            "hover memo: an unchanged key reuses the cached resolution instead of re-resolving"
        )
        check(
            controller.hoverMemoMisses == missesAfterFirst,
            "hover memo: the reuse path performs no re-resolution"
        )

        engine.notePublishedBoxes(
            [10: Box(x: -2_000, y: 8, width: 488, height: 784), 11: Box(x: 8, y: 8, width: 488, height: 784)],
            for: a
        )
        check(
            controller.hoverTarget(at: pointer) == 11,
            "hover memo: a layout generation bump never returns the stale target"
        )
        check(
            controller.hoverMemoMisses == missesAfterFirst + 1,
            "hover memo: the generation bump re-resolved exactly once"
        )

        controller.noteExternalFrameChange(11)
        let hitsBeforeEvidence = controller.hoverMemoHits
        _ = controller.hoverTarget(at: pointer)
        check(
            controller.hoverMemoHits == hitsBeforeEvidence
                && controller.hoverMemoMisses == missesAfterFirst + 2,
            "hover memo: a fresh external frame note re-resolves"
        )
    }

    mutating func borderRingDecisionRules() {
        check(
            ActiveBorderController.ringTarget(hovered: 5, focused: 9) == 5,
            "ring target: the hovered window outranks the focused window"
        )
        check(
            ActiveBorderController.ringTarget(hovered: nil, focused: 9) == 9,
            "ring target: no hover falls back to AX focus (pointer on empty desktop)"
        )
        check(
            ActiveBorderController.ringTarget(hovered: nil, focused: nil) == nil,
            "ring target: nothing to track means no ring"
        )
    }

    mutating func activeBorderReplyGateRules() {
        check(
            ActiveBorderController.replyPlacesRing(
                stopped: false, targetIsCurrent: true, trackable: true
            ),
            "reply: a current, trackable target places the ring while running"
        )
        check(
            !ActiveBorderController.replyPlacesRing(
                stopped: false, targetIsCurrent: false, trackable: true
            ),
            "reply: a window that is no longer the target never places"
        )
        check(
            !ActiveBorderController.replyPlacesRing(
                stopped: false, targetIsCurrent: true, trackable: false
            ),
            "reply: an untrackable target never places (overview, maximize, zen, foreign)"
        )
        check(
            !ActiveBorderController.replyPlacesRing(
                stopped: true, targetIsCurrent: true, trackable: true
            ),
            "reply: a stopped controller's reply never places the ring"
        )
    }

    mutating func activeBorderPlacementFrameRules() {
        let queried = Box(x: 10, y: 10, width: 400, height: 700)
        let layout = Box(x: 0, y: 0, width: 500, height: 800)
        let engineFrame = Box(x: 200, y: 10, width: 400, height: 700)

        check(
            ActiveBorderController.placementFrame(
                queried: queried, engineOwnsMotion: false, engineFrame: nil,
                targetChanged: false, layout: layout
            ) == queried,
            "placement: the steady state keeps the queried frame"
        )
        check(
            ActiveBorderController.placementFrame(
                queried: nil, engineOwnsMotion: false, engineFrame: nil,
                targetChanged: true, layout: layout
            ) == layout,
            "placement: a fresh target stands in at the layout box"
        )
        check(
            ActiveBorderController.placementFrame(
                queried: nil, engineOwnsMotion: false, engineFrame: nil,
                targetChanged: false, layout: layout
            ) == nil,
            "placement: an unchanged target never substitutes the layout box"
        )
        check(
            ActiveBorderController.placementFrame(
                queried: queried, engineOwnsMotion: true, engineFrame: engineFrame,
                targetChanged: false, layout: layout
            ) == engineFrame,
            "placement: engine-owned motion places the dispatched frame"
        )
        check(
            ActiveBorderController.placementFrame(
                queried: queried, engineOwnsMotion: true, engineFrame: nil,
                targetChanged: false, layout: layout
            ) == queried,
            "placement: engine-owned motion with no dispatched frame falls to the query, not a re-query"
        )
        check(
            ActiveBorderController.placementFrame(
                queried: queried, engineOwnsMotion: false, engineFrame: engineFrame,
                targetChanged: false, layout: layout
            ) == queried,
            "placement: foreign motion tracks the async query — never a synchronous refresh on main"
        )
        check(
            ActiveBorderController.placementFrame(
                queried: nil, engineOwnsMotion: false, engineFrame: engineFrame,
                targetChanged: true, layout: layout
            ) == layout,
            "placement: a failed query stands in at the layout box instead of hiding"
        )
    }

    mutating func overviewSidebarRules() {
        let a = Self.isolatedDisplay(901, x: 0)
        let b = Self.isolatedDisplay(902, x: 2_000)
        let c = Self.isolatedDisplay(903, x: 3_000)
        let layout = OverviewModel.sidebarLayout(
            panelWidth: 1_000,
            panelHeight: 800,
            sidebarFraction: 0.3,
            presented: a.id,
            monitors: [a, b, c]
        )
        check(
            layout.main == Box(x: 0, y: 0, width: 700, height: 800),
            "sidebar: the presented stack keeps the left region"
        )
        check(
            layout.slices.map { $0.monitor.id } == [b.id, c.id],
            "sidebar: every OTHER display gets a slice, in store order"
        )
        let first = layout.slices[0]
        check(
            first.frame.x >= 700 && first.frame.width <= 300,
            "sidebar: slices live inside the sidebar column"
        )
        check(
            abs(first.mini.width / first.mini.height - 1_000.0 / 800.0) < 0.01,
            "sidebar: a mini preserves its display's aspect ratio"
        )
        check(
            first.mini.width <= first.frame.width && first.mini.height <= first.frame.height,
            "sidebar: minis fit their slice"
        )
        let mappedMini = OverviewModel.sidebarRectFromLocal(
            Box(x: 0, y: 0, width: 1_000, height: 800), slice: first
        )
        check(
            abs(mappedMini.x - first.mini.x) < 0.5 && abs(mappedMini.y - first.mini.y) < 0.5
                && abs(mappedMini.width - first.mini.width) < 0.5
                && abs(mappedMini.height - first.mini.height) < 0.5,
            "sidebar: the display's full frame maps exactly onto its mini"
        )
        let back = OverviewModel.sidebarPointToLocal(
            Point(x: first.mini.x + first.mini.width / 2, y: first.mini.y + first.mini.height / 2),
            slice: first
        )
        check(
            back != nil && abs(back!.x - 500) < 1 && abs(back!.y - 400) < 1,
            "sidebar: point mapping round-trips to the display's center"
        )
        check(
            OverviewModel.sidebarPointToLocal(Point(x: 5, y: 5), slice: first) == nil,
            "sidebar: points outside the mini map to nothing"
        )
        let single = OverviewModel.sidebarLayout(
            panelWidth: 1_000,
            panelHeight: 800,
            sidebarFraction: 0.3,
            presented: a.id,
            monitors: [a]
        )
        check(
            single.slices.isEmpty && single.main.width == 1_000,
            "sidebar: a single-monitor session has no sidebar"
        )

        let withSlices = OverviewModel.sidebarLayout(
            panelWidth: 1_000,
            panelHeight: 800,
            sidebarFraction: 0.3,
            presented: a.id,
            monitors: [a, b]
        )
        let miniCenter = withSlices.slices[0].mini
        check(
            OverviewCoordinator.scrollTargetMonitor(
                at: Point(x: miniCenter.x + miniCenter.width / 2, y: miniCenter.y + miniCenter.height / 2),
                in: withSlices.slices,
                panel: a.id,
                presenting: true
            ) == b.id,
            "sidebar: scrolling over a mini browses that display's stack"
        )
        check(
            OverviewCoordinator.scrollTargetMonitor(
                at: Point(x: 100, y: 100),
                in: withSlices.slices,
                panel: a.id,
                presenting: true
            ) == a.id,
            "sidebar: scrolling over the main stack keeps the panel's stack"
        )
    }

    mutating func overviewSingleMonitorRules() {
        let a = Self.isolatedDisplay(901, x: 0)
        let b = Self.isolatedDisplay(902, x: 2_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.store.activeWorkspace(for: a.id)!.state.columns = [[10]]
        engine.store.activeWorkspace(for: b.id)!.state.columns = [[20]]
        engine.lastLayoutBoxes = [
            10: Box(x: 8, y: 8, width: 484, height: 784),
            20: Box(x: 2_008, y: 8, width: 484, height: 784),
        ]
        engine.catalog.register(Self.isolatedRecord(10, on: a, space: 7))
        engine.catalog.register(Self.isolatedRecord(20, on: b, space: 8))

        engine.setOverview(open: true, monitorID: b.id)
        check(
            engine.overviewOpen(on: b.id),
            "overview: the triggering monitor presents the overview"
        )
        check(
            !engine.overviewOpen(on: a.id),
            "overview: the non-triggering monitor keeps its desktop (no extra borders)"
        )
        check(
            engine.focusWindow(at: Point(x: 100, y: 400), surfaces: { [] }) == 10,
            "overview: follow-mouse still focuses windows on the monitor without the overview"
        )
        check(
            ActiveBorderController.shouldTrack(
                focused: 10,
                isManaged: true,
                overviewOpen: engine.overviewOpen(on: a.id),
                borderSize: 2
            ),
            "overview: the ring keeps drawing on the monitor without the overview"
        )
        engine.setOverview(open: false, monitorID: nil)
        check(
            !engine.overviewOpen(on: b.id),
            "overview: closing clears the presentation"
        )

        check(
            OverviewCoordinator.presentedMonitor(trigger: b.id, available: [a.id, b.id]) == b.id,
            "overview: the trigger monitor is the presenter"
        )
        check(
            OverviewCoordinator.presentedMonitor(trigger: nil, available: [a.id, b.id]) == a.id,
            "overview: an unresolved trigger falls back to the first monitor"
        )
        check(
            OverviewCoordinator.presentedMonitor(trigger: 999, available: [a.id, b.id]) == a.id,
            "overview: a detached trigger monitor falls back instead of vanishing"
        )
    }

    mutating func overviewActivePreviewRules() {
        check(
            OverviewCoordinator.activePreviewDecision(
                pointerOnMonitor: true, hovered: 7, monitorActiveFocused: 9, globalFocused: 10
            ) == 7,
            "overview: the pointed monitor lights the hovered preview, not the global focus"
        )
        check(
            OverviewCoordinator.activePreviewDecision(
                pointerOnMonitor: true, hovered: nil, monitorActiveFocused: 9, globalFocused: 10
            ) == 9,
            "overview: pointer over the card background falls back to the monitor's own focus"
        )
        check(
            OverviewCoordinator.activePreviewDecision(
                pointerOnMonitor: false, hovered: nil, monitorActiveFocused: 9, globalFocused: 10
            ) == 9,
            "overview: a monitor without the pointer lights its own focus — never another monitor's window"
        )
        check(
            OverviewCoordinator.activePreviewDecision(
                pointerOnMonitor: false, hovered: nil, monitorActiveFocused: nil, globalFocused: 10
            ) == nil,
            "overview: an empty active workspace lights nothing"
        )
    }
}

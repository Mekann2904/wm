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
            !engine.decorationFacts(for: 10).overviewOpen,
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

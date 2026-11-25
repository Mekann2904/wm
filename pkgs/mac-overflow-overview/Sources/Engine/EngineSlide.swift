import Foundation

extension Engine {
    var slideInFlight: Bool {
        animator.hasActiveAnimations || workspaceSlideProxy.isActive
    }

    func slideInFlight(on monitor: MonitorId) -> Bool {
        animator.hasActiveAnimations(on: monitor) || workspaceSlideProxy.isActive(on: monitor)
    }

    func slideInFlight(forWindow id: WindowId) -> Bool {
        guard let record = catalog.records[id], let monitor = spaceMonitor(for: record)?.id else { return false }
        return slideInFlight(on: monitor)
    }

    func inFlightAppliedFrame(_ id: WindowId) -> Box? {
        guard slideInFlight(forWindow: id) else { return nil }
        return lastApplied[id]
    }

    func lastAppliedFrame(_ id: WindowId) -> Box? {
        lastApplied[id]
    }

    enum PanSlideSide {
        case left, right
    }

    struct PanSlidePlan {
        struct Step {
            let id: WindowId
            let from: Box
            let to: Box
        }

        var stages: [WindowId: Box] = [:]
        var snaps: [WindowId: Box] = [:]
        var steps: [Step] = []
    }

    static func panEdgeFrame(side: PanSlideSide, box: Box, screen: Box) -> Box {
        switch side {
        case .left:
            return Box(x: screen.x - box.width + 1, y: box.y, width: box.width, height: box.height)
        case .right:
            return Box(x: screen.x + screen.width - 1, y: box.y, width: box.width, height: box.height)
        }
    }

    static func parkedSide(_ frame: Box, area: Box) -> PanSlideSide {
        if frame.x + frame.width <= area.x + 2 { return .left }
        if frame.x >= area.x + area.width - 2 { return .right }
        return frame.x + frame.width / 2 < area.x + area.width / 2 ? .left : .right
    }

    static func panSlidePlan(
        targets: [WindowId: Box],
        current: [WindowId: Box],
        area: Box,
        screen: Box,
        dockOnRight: Bool,
        panDirection: Int = 0,
        isParked: (Box) -> Bool
    ) -> PanSlidePlan {
        var plan = PanSlidePlan()
        var entering: [PanSlidePlan.Step] = []
        var sliding: [PanSlidePlan.Step] = []
        var exiting: [PanSlidePlan.Step] = []
        for (id, target) in targets {
            guard let from = current[id] else {
                plan.snaps[id] = target
                continue
            }
            let fromParked = isParked(from)
            let toParked = isParked(target)
            if fromParked, toParked {
                plan.snaps[id] = target
            } else if toParked {
                let side: PanSlideSide = panDirection > 0 ? .left
                    : panDirection < 0 ? .right : Engine.parkedSide(target, area: area)
                if dockOnRight, side == .right {
                    plan.snaps[id] = target
                } else {
                    let strip = Engine.panEdgeFrame(side: side, box: from, screen: screen)
                    exiting.append(.init(id: id, from: from, to: strip))
                }
            } else if fromParked {
                let side: PanSlideSide = panDirection > 0 ? .right
                    : panDirection < 0 ? .left : Engine.parkedSide(from, area: area)
                if dockOnRight, side == .right {
                    plan.snaps[id] = target
                } else {
                    let staged = Engine.panEdgeFrame(side: side, box: target, screen: screen)
                    plan.stages[id] = staged
                    entering.append(.init(id: id, from: staged, to: target))
                }
            } else {
                sliding.append(.init(id: id, from: from, to: target))
            }
        }
        plan.steps = entering + sliding + exiting
        return plan
    }
}

extension Engine {
    private func supersedePublication(on monitor: MonitorId) {
        publicationCoordinator.reset(on: monitor)
        if animator.hasActiveAnimations(on: monitor) { animator.finishAllNow(on: monitor) }
    }

    func landCover(on monitor: MonitorId) {
        guard workspaceSlideProxy.isActive(on: monitor) else { return }
        Trace.log("cover landed by publication monitor=\(monitor)")
        workspaceSlideProxy.finishNow(on: monitor)
    }

    func publishBoxes(
        monitor: MonitorInfo,
        animated: Bool,
        snap: Set<WindowId> = [],
        panDirection: Int = 0
    ) -> [WindowId: Box] {
        guard !suspendedDisplays.contains(monitor.id) else { return [:] }
        landCover(on: monitor.id)
        let index = store.activeWorkspaceIndex(for: monitor.id)
        guard animated, !animator.instant else {
            supersedePublication(on: monitor.id)
            parkPending(on: monitor.id)
            drainPendingAdoptions(on: monitor.id)
            supersedePublication(on: monitor.id)
            let boxes = resolveTargetBoxes(monitor: monitor, workspaceIndex: index)
            for (id, box) in boxes {
                applyFrame(id, box, on: monitor.id)
            }
            applyFloating(for: monitor, workspaceIndex: index)
            notePublishedBoxes(boxes, for: monitor)
            if deferred.prunes.remove(monitor.id) != nil {
                pruneEmptyInactiveWorkspaces(on: monitor.id)
            }
            return boxes
        }
        let boxes = resolveTargetBoxes(monitor: monitor, workspaceIndex: index)
        let snapNow = Engine.relayoutSnapSplit(ids: Array(boxes.keys), animated: animated, snap: snap)
        for id in snapNow {
            guard let box = boxes[id] else { continue }
            applyFrame(id, box, on: monitor.id)
        }
        animator.finishForeignAnimations(kind: .glide, on: monitor.id)
        var current: [WindowId: Box] = [:]
        for id in boxes.keys where !snapNow.contains(id) {
            current[id] = lastApplied[id] ?? catalog.records[id]?.frame
        }
        let plan = Engine.panSlidePlan(
            targets: boxes,
            current: current,
            area: tilingArea(for: monitor),
            screen: monitor.frame,
            dockOnRight: panelReservesWidth(on: monitor),
            panDirection: panDirection,
            isParked: { frame in
                parker.isParked(frame, monitors: store.monitors)
            }
        )
        for (id, frame) in plan.stages {
            applyFrame(id, frame, on: monitor.id)
        }
        var entries: [Animator.Entry] = []
        for step in plan.steps {
            guard let record = catalog.records[step.id] else { continue }
            entries.append(
                Animator.Entry(id: step.id, element: record.element, from: step.from, to: step.to, monitor: monitor.id)
            )
        }
        animator.animate(entries: entries, kind: .glide, generation: publicationCoordinator.begin(on: monitor.id), on: monitor.id)
        for (id, frame) in plan.snaps {
            applyFrame(id, frame, on: monitor.id)
        }
        applyFloating(for: monitor, workspaceIndex: index)
        notePublishedBoxes(boxes, for: monitor)
        return boxes
    }
}

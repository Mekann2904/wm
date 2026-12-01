import Foundation
import WmCore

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

    func crosses(_ others: [Box]) -> Bool {
        steps.contains { step in others.contains { $0.overlaps(step.from) || $0.overlaps(step.to) } }
    }

    mutating func snapCrossingSteps(targets: [WindowId: Box], avoiding others: [Box]) -> Int {
        guard !others.isEmpty else { return 0 }
        var kept: [Step] = []
        var snapped = 0
        for step in steps {
            let crossing = others.contains { $0.overlaps(step.from) || $0.overlaps(step.to) }
            if crossing, let target = targets[step.id] {
                snaps[step.id] = target
                snapped += 1
            } else {
                kept.append(step)
            }
        }
        steps = kept
        return snapped
    }
}

enum TransitionPlan {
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

    static func glide(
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
                    : panDirection < 0 ? .right : parkedSide(target, area: area)
                if dockOnRight, side == .right {
                    plan.snaps[id] = target
                } else {
                    let strip = panEdgeFrame(side: side, box: from, screen: screen)
                    exiting.append(.init(id: id, from: from, to: strip))
                }
            } else if fromParked {
                let side: PanSlideSide = panDirection > 0 ? .right
                    : panDirection < 0 ? .left : parkedSide(from, area: area)
                if dockOnRight, side == .right {
                    plan.snaps[id] = target
                } else {
                    let entry = Box(x: target.x, y: target.y, width: from.width, height: from.height)
                    let staged = panEdgeFrame(side: side, box: entry, screen: screen)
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

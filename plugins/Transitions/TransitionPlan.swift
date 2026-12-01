import Foundation
import WmCore

enum PanSlideSide {
    case left, right
}

struct PanSlidePlan {
    enum Edge {
        case entering, sliding, exiting
    }

    struct Step {
        let id: WindowId
        let from: Box
        let to: Box
        let edge: Edge
    }

    var stages: [WindowId: Box] = [:]
    var snaps: [WindowId: Box] = [:]
    var arrivals: [WindowId: Box] = [:]
    var steps: [Step] = []

    mutating func settleEdges(targets: [WindowId: Box]) -> Int {
        var kept: [Step] = []
        var settled = 0
        for step in steps {
            guard let target = targets[step.id] else {
                kept.append(step)
                continue
            }
            switch step.edge {
            case .entering:
                arrivals[step.id] = target
                settled += 1
            case .exiting:
                snaps[step.id] = target
                settled += 1
            case .sliding:
                kept.append(step)
            }
        }
        steps = kept
        return settled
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

    static func abutsHorizontally(_ screen: Box, others: [Box]) -> Bool {
        others.contains { other in
            other.y < screen.y + screen.height && screen.y < other.y + other.height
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
                    exiting.append(.init(id: id, from: from, to: strip, edge: .exiting))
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
                    entering.append(.init(id: id, from: staged, to: target, edge: .entering))
                }
            } else {
                sliding.append(.init(id: id, from: from, to: target, edge: .sliding))
            }
        }
        plan.steps = entering + sliding + exiting
        return plan
    }
}

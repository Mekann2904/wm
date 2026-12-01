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

    static func belowFrame(box: Box, screen: Box) -> Box {
        Box(x: box.x, y: screen.y + screen.height - 1, width: box.width, height: box.height)
    }

    static func aboveFrame(box: Box, screen: Box) -> Box {
        Box(x: box.x, y: screen.y - box.height + 1, width: box.width, height: box.height)
    }

    static func approachFrame(box: Box, screen: Box, side: PanSlideSide, otherMonitors: [Box]) -> Box? {
        [panEdgeFrame(side: side, box: box, screen: screen), belowFrame(box: box, screen: screen), aboveFrame(box: box, screen: screen)]
            .first { candidate in !otherMonitors.contains { candidate.overlaps($0) } }
    }

    static func glide(
        targets: [WindowId: Box],
        current: [WindowId: Box],
        area: Box,
        screen: Box,
        dockOnRight: Bool,
        panDirection: Int = 0,
        otherMonitors: [Box] = [],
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
                } else if let strip = approachFrame(box: from, screen: screen, side: side, otherMonitors: otherMonitors) {
                    exiting.append(.init(id: id, from: from, to: strip))
                } else {
                    plan.snaps[id] = target
                }
            } else if fromParked {
                let side: PanSlideSide = panDirection > 0 ? .right
                    : panDirection < 0 ? .left : parkedSide(from, area: area)
                if dockOnRight, side == .right {
                    plan.snaps[id] = target
                } else if let staged = approachFrame(box: target, screen: screen, side: side, otherMonitors: otherMonitors) {
                    plan.stages[id] = staged
                    entering.append(.init(id: id, from: staged, to: target))
                } else {
                    plan.snaps[id] = target
                }
            } else {
                sliding.append(.init(id: id, from: from, to: target))
            }
        }
        plan.steps = entering + sliding + exiting
        return plan
    }
}

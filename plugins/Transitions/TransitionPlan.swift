import Foundation
import WmCore

enum PanSlideSide {
    case left, right
}

struct PanSlidePlan {
    enum Edge {
        case entering(PanSlideSide)
        case sliding
        case exiting(PanSlideSide)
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
    var approaches: [WindowId: Box] = [:]
    var covers: [WindowId: [WindowId]] = [:]
    var steps: [Step] = []

    mutating func settleEdges(targets: [WindowId: Box], blocked: Set<PanSlideSide>) -> Int {
        var kept: [Step] = []
        var settled = 0
        for step in steps {
            guard let target = targets[step.id] else {
                kept.append(step)
                continue
            }
            switch step.edge {
            case let .entering(side) where blocked.contains(side):
                arrivals[step.id] = target
                approaches[step.id] = Box(
                    x: side == .right ? target.x + target.width - step.from.width : target.x,
                    y: target.y,
                    width: step.from.width,
                    height: step.from.height
                )
                // Only a column that still glides over the slot uncovers it gradually.
                // The entering window cannot cover itself, and a snapped exit is already gone.
                covers[step.id] = steps.compactMap { other in
                    guard other.from.overlaps(target) else { return nil }
                    switch other.edge {
                    case .sliding:
                        return other.id
                    case let .exiting(side) where !blocked.contains(side):
                        return other.id
                    case .entering, .exiting:
                        return nil
                    }
                }
                settled += 1
            case let .exiting(side) where blocked.contains(side):
                snaps[step.id] = target
                settled += 1
            case .entering, .exiting, .sliding:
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

    static func blockedSides(of screen: Box, others: [Box]) -> Set<PanSlideSide> {
        var blocked: Set<PanSlideSide> = []
        for other in others {
            guard other.y < screen.y + screen.height, screen.y < other.y + other.height else { continue }
            if other.x + other.width <= screen.x + 2 { blocked.insert(.left) }
            if other.x >= screen.x + screen.width - 2 { blocked.insert(.right) }
        }
        return blocked
    }

    static func parkedSide(_ frame: Box, area: Box) -> PanSlideSide {
        if frame.x + frame.width <= area.x + 2 { return .left }
        if frame.x >= area.x + area.width - 2 { return .right }
        return frame.x + frame.width / 2 < area.x + area.width / 2 ? .left : .right
    }

    /// How far the windows visible in both frames move, nil when none does.
    static func contentTravel(
        targets: [WindowId: Box],
        current: [WindowId: Box],
        isParked: (Box) -> Bool
    ) -> Double? {
        for (id, target) in targets {
            guard let from = current[id], !isParked(from), !isParked(target), from.x != target.x else { continue }
            return abs(target.x - from.x)
        }
        return nil
    }

    /// Where an entering window starts its glide: its target shifted back by the
    /// content's travel, and never inside the screen.
    static func entryStage(side: PanSlideSide, entry: Box, by travel: Double, screen: Box) -> Box {
        switch side {
        case .left:
            return Box(x: min(entry.x - travel, screen.x - entry.width), y: entry.y, width: entry.width, height: entry.height)
        case .right:
            return Box(x: max(entry.x + travel, screen.x + screen.width), y: entry.y, width: entry.width, height: entry.height)
        }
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
        let travel = contentTravel(targets: targets, current: current, isParked: isParked)
        func side(entering: Bool, frame: Box) -> PanSlideSide {
            if panDirection > 0 { return entering ? .right : .left }
            if panDirection < 0 { return entering ? .left : .right }
            return parkedSide(frame, area: area)
        }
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
                let side = side(entering: false, frame: target)
                if dockOnRight, side == .right {
                    plan.snaps[id] = target
                } else {
                    let strip = panEdgeFrame(side: side, box: from, screen: screen)
                    exiting.append(.init(id: id, from: from, to: strip, edge: .exiting(side)))
                }
            } else if fromParked {
                let side = side(entering: true, frame: from)
                if dockOnRight, side == .right {
                    plan.snaps[id] = target
                } else {
                    let entry = Box(x: target.x, y: target.y, width: from.width, height: from.height)
                    let staged = entryStage(side: side, entry: entry, by: travel ?? area.width, screen: screen)
                    plan.stages[id] = staged
                    entering.append(.init(id: id, from: staged, to: target, edge: .entering(side)))
                }
            } else {
                sliding.append(.init(id: id, from: from, to: target, edge: .sliding))
            }
        }
        plan.steps = entering + sliding + exiting
        return plan
    }
}

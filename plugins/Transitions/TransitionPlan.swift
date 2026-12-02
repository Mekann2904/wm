import Foundation
import WmCore

enum PanSlideSide: Equatable {
    case left, right
}

struct PanSlidePlan {
    enum Edge: Equatable {
        case entering(PanSlideSide)
        case sliding
        case exiting(PanSlideSide)

    }

    /// How a window meets a display edge. The window server moves a window
    /// whose origin lies beyond a shared edge onto the neighbour display, drags
    /// a fully hidden one back until a slice of it shows, and AppKit fits a
    /// window taller than the neighbour display to that display's height while
    /// more than half of it lies there, keeping that height afterwards. A glide
    /// writes no frame the first two would change, and writes the size again
    /// where the third may have struck.
    enum Limit: Equatable {
        /// Entering: the window waits at `x`, one pixel showing, until the
        /// camera reaches it; the size is written again once most of the window
        /// is on its own display, at `refitAt`.
        case waits(atX: Double, refitAt: Double)
        /// Exiting: the window lands at `landing`, its park, once the edge of
        /// it nearest the display's edge reaches `hiddenAtX`, one pixel showing.
        case lands(_ landing: Box, hiddenAtX: Double)
    }

    struct Step: Equatable {
        let id: WindowId
        /// The camera's first frame; what the window server sees is `written(_:)` of it.
        let from: Box
        /// The camera's last frame.
        let glideTo: Box
        let edge: Edge
        let limit: Limit?

        init(id: WindowId, from: Box, to: Box, edge: Edge, limit: Limit? = nil) {
            self.id = id
            self.from = from
            glideTo = to
            self.edge = edge
            self.limit = limit
        }

        /// Where the window lands: the parked frame for an exit, the camera's
        /// last frame otherwise.
        var landing: Box {
            if case let .lands(box, _)? = limit { return box }
            return glideTo
        }

        var parks: Bool {
            if case .lands? = limit { return true }
            return false
        }

        /// Whether a gliding frame is written with its size from here on: an
        /// entering window has most of it on its own display again.
        func needsSize(_ frame: Box) -> Bool {
            switch (edge, limit) {
            case (.entering(.right), .waits(_, let refitAt)):
                return frame.x < refitAt
            case (.entering(.left), .waits(_, let refitAt)):
                return frame.x > refitAt
            default:
                return false
            }
        }

        /// The frame to write for a camera frame, nil once the window is hidden
        /// and the landing applies.
        func written(_ frame: Box) -> Box? {
            guard let limit else { return frame }
            switch (limit, edge) {
            case let (.waits(atX, _), .entering(.right)):
                return frame.x > atX ? Box(x: atX, y: frame.y, width: frame.width, height: frame.height) : frame
            case let (.waits(atX, _), .entering(.left)):
                return frame.x < atX ? Box(x: atX, y: frame.y, width: frame.width, height: frame.height) : frame
            case let (.lands(_, hiddenAtX), .exiting(.right)):
                return frame.x >= hiddenAtX ? nil : frame
            case let (.lands(_, hiddenAtX), .exiting(.left)):
                return frame.x + frame.width <= hiddenAtX ? nil : frame
            default:
                return frame
            }
        }
    }

    var stages: [WindowId: Box] = [:]
    var snaps: [WindowId: Box] = [:]
    var steps: [Step] = []

}

enum TransitionPlan {

    static func parkedSide(_ frame: Box, area: Box) -> PanSlideSide {
        if frame.x + frame.width <= area.x + 2 { return .left }
        if frame.x >= area.x + area.width - 2 { return .right }
        return frame.x + frame.width / 2 < area.x + area.width / 2 ? .left : .right
    }

    /// How far the windows visible in both frames move, nil when none does. A window in
    /// `opening` is new and glides in from where its app opened it: a distance of its own,
    /// which says nothing about the content.
    static func contentTravel(
        targets: [WindowId: Box],
        current: [WindowId: Box],
        opening: Set<WindowId>,
        isParked: (Box) -> Bool
    ) -> Double? {
        for (id, target) in targets {
            guard !opening.contains(id),
                let from = current[id], !isParked(from), !isParked(target), from.x != target.x else { continue }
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

    /// Where an entering window waits for the camera: one pixel showing, the
    /// last frame the window server leaves alone on either kind of edge.
    static func waitX(entering side: PanSlideSide, width: Double, screen: Box) -> Double {
        switch side {
        case .left: return screen.x - width + 1
        case .right: return screen.x + screen.width - 1
        }
    }

    /// The x from which an entering window has most of it on its own display
    /// again, where AppKit leaves its height alone.
    static func refitAt(entering side: PanSlideSide, width: Double, screen: Box) -> Double {
        switch side {
        case .left: return screen.x - width / 2
        case .right: return screen.x + screen.width - width / 2
        }
    }

    /// The x of the last frame before a window leaving `screen` toward `side`
    /// lands at its park: one pixel of it still showing. A window's origin
    /// never leaves the display, where the window server would move it onto
    /// the neighbour display and stall the glide while it does.
    static func hiddenAtX(leaving screen: Box, toward side: PanSlideSide) -> Double {
        switch side {
        case .right: return screen.x + screen.width - 1
        case .left: return screen.x + 1
        }
    }

    static func glide(
        targets: [WindowId: Box],
        current: [WindowId: Box],
        opening: Set<WindowId> = [],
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
        let travel = contentTravel(targets: targets, current: current, opening: opening, isParked: isParked)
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
                    // Every window travels the content's distance: the leaving column
                    // goes where the camera sends it, off the display, not merely to its edge.
                    let displacement = (travel ?? area.width) * (side == .right ? 1 : -1)
                    let camera = Box(x: from.x + displacement, y: from.y, width: from.width, height: from.height)
                    let limit = PanSlidePlan.Limit.lands(
                        target, hiddenAtX: hiddenAtX(leaving: screen, toward: side))
                    exiting.append(.init(id: id, from: from, to: camera, edge: .exiting(side), limit: limit))
                }
            } else if fromParked {
                let side = side(entering: true, frame: from)
                if dockOnRight, side == .right {
                    plan.snaps[id] = target
                } else {
                    let entry = Box(x: target.x, y: target.y, width: from.width, height: from.height)
                    let staged = entryStage(side: side, entry: entry, by: travel ?? area.width, screen: screen)
                    let limit = PanSlidePlan.Limit.waits(
                        atX: waitX(entering: side, width: from.width, screen: screen),
                        refitAt: refitAt(entering: side, width: from.width, screen: screen))
                    let step = PanSlidePlan.Step(id: id, from: staged, to: target, edge: .entering(side), limit: limit)
                    plan.stages[id] = step.written(staged)
                    entering.append(step)
                }
            } else {
                sliding.append(.init(id: id, from: from, to: target, edge: .sliding))
            }
        }
        plan.steps = entering + sliding + exiting
        return plan
    }
}

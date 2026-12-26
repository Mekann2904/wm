import Foundation
import WmCore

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
    /// Windows that stay put under the page, each with the windows that must
    /// be in front of it: those whose slot lies over its frame when it is
    /// covered, those whose frame lies over its slot when it is revealed. A
    /// shared display edge is not crossed; the page slides over the window or
    /// away from it.
    var covers: [WindowId: Set<WindowId>] = [:]
    var steps: [Step] = []

}

enum TransitionPlan {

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

    /// The last origin an exiting window's glide must reach for its `.lands`
    /// limit to fire inside the glide rather than at the settle: one pixel of
    /// the window still shows there, and `written` is nil from it on.
    static func exitReach(leaving screen: Box, toward side: PanSlideSide, width: Double) -> Double {
        let hidden = hiddenAtX(leaving: screen, toward: side)
        return side == .right ? hidden : hidden - width
    }

    /// The frame a new window starts from when it keeps its app's frame: that
    /// frame with its origin kept inside the display and one pixel of it
    /// showing. A frame whose origin lies beyond a shared edge is moved onto
    /// the neighbour display, and a fully hidden one is dragged back until a
    /// slice shows.
    static func openingStart(_ opening: Box, screen: Box) -> Box {
        Box(
            x: min(max(opening.x, screen.x + 1 - opening.width), screen.x + screen.width - 1),
            y: opening.y, width: opening.width, height: opening.height
        )
    }

    /// A window that joins the page from off it, parked or new: it waits one
    /// pixel outside the edge the content arrives from, keeps the size it
    /// arrives with until most of it is back on this display, then lands on
    /// its target. The frame it arrives in contributes its size and nothing
    /// else.
    static func entryStep(
        id: WindowId, from arriving: Box, target: Box, motion: PageMotion, screen: Box
    ) -> PanSlidePlan.Step {
        let side = motion.entrySide(for: target)
        let entry = Box(x: target.x, y: target.y, width: arriving.width, height: arriving.height)
        let staged = entryStage(side: side, entry: entry, by: motion.travel, screen: screen)
        let limit = PanSlidePlan.Limit.waits(
            atX: waitX(entering: side, width: arriving.width, screen: screen),
            refitAt: refitAt(entering: side, width: arriving.width, screen: screen)
        )
        return PanSlidePlan.Step(id: id, from: staged, to: target, edge: .entering(side), limit: limit)
    }

    /// A window that was visible now parks. It travels with the content and
    /// leaves through the edge the page moves toward, at least as far as it
    /// takes to be hidden, so its park is written while it is out of view,
    /// whatever corner that park is in.
    static func exitStep(
        id: WindowId, from frame: Box, park: Box, motion: PageMotion, screen: Box
    ) -> PanSlidePlan.Step {
        let side = motion.exitSide(for: frame)
        let reach = exitReach(leaving: screen, toward: side, width: frame.width)
        let carried = frame.x + side.advance * motion.travel
        let x = side == .right ? max(carried, reach) : min(carried, reach)
        let limit = PanSlidePlan.Limit.lands(park, hiddenAtX: hiddenAtX(leaving: screen, toward: side))
        return PanSlidePlan.Step(
            id: id, from: frame, to: Box(x: x, y: frame.y, width: frame.width, height: frame.height),
            edge: .exiting(side), limit: limit
        )
    }

    /// The sides of `monitor` a neighbour display touches, so a window crossing
    /// them would show up on that display. Edges within 2 points count as
    /// touching; a neighbour that only shares a corner does not.
    static func sharedEdges(of monitor: MonitorInfo, among monitors: [MonitorInfo]) -> Set<PanSlideSide> {
        var edges: Set<PanSlideSide> = []
        for other in monitors where other.id != monitor.id {
            let sharesHeight = other.frame.y < monitor.frame.y + monitor.frame.height - 2
                && other.frame.y + other.frame.height > monitor.frame.y + 2
            guard sharesHeight else { continue }
            if abs(other.frame.x + other.frame.width - monitor.frame.x) <= 2 { edges.insert(.left) }
            if abs(other.frame.x - (monitor.frame.x + monitor.frame.width)) <= 2 { edges.insert(.right) }
        }
        return edges
    }

    /// Builds one publication's frames and their order.
    ///
    /// One `PageMotion` decides every side. Invariants, for every plan returned:
    /// - Every exiting or entering step moves toward the motion's side, or not
    ///   at all: each is built from `PanSlideSide.advance`.
    /// - A new window starts at its app's frame only when that frame reaches
    ///   its slot from the side the content arrives from; otherwise it joins
    ///   at that edge and never crosses another column on its way in.
    /// - Every `.entering` step has a stage equal to its one-pixel wait frame,
    ///   and every `.exiting` step reaches its hidden point inside its glide.
    /// - A window's park never decides a side; it is a landing or a size.
    /// - A window never crosses a side in `shared`: it stays, the page slides
    ///   over it (`covers`) or away from it (`snaps` and `covers`).
    /// - The plan is independent of the order `targets` yields its keys.
    static func glide(
        targets: [WindowId: Box],
        current: [WindowId: Box],
        opening: Set<WindowId> = [],
        area: Box,
        screen: Box,
        dockOnRight: Bool,
        panDirection: Int = 0,
        shared: Set<PanSlideSide> = [],
        isParked: (Box) -> Bool
    ) -> PanSlidePlan {
        var plan = PanSlidePlan()
        var entering: [PanSlidePlan.Step] = []
        var sliding: [PanSlidePlan.Step] = []
        var exiting: [PanSlidePlan.Step] = []
        func blocked(_ side: PanSlideSide) -> Bool { dockOnRight && side == .right }
        var ordered: [(WindowId, Box)] = []
        ordered.reserveCapacity(targets.count)
        for (id, box) in targets { ordered.append((id, box)) }
        ordered.sort { $0.0 < $1.0 }
        var shifts: [PageMotion.Shift] = []
        var leaving: [Box] = []
        for (id, target) in ordered {
            guard let from = current[id] else {
                plan.snaps[id] = target
                continue
            }
            let fromParked = isParked(from), toParked = isParked(target)
            if toParked {
                if !fromParked { leaving.append(from) }
            } else if !fromParked, !opening.contains(id) {
                shifts.append(.init(from: from, to: target))
            }
        }
        let motion = PageMotion.of(.init(sliding: shifts, leaving: leaving, direction: panDirection, area: area))
        func cover(_ id: WindowId, box: Box, byFrames useTargets: Bool) {
            var covered = Set<WindowId>()
            for entry in ordered {
                guard entry.0 != id, let frame = useTargets ? entry.1 : current[entry.0] else { continue }
                if !isParked(frame), frame.overlaps(box) {
                    covered.insert(entry.0)
                }
            }
            plan.covers[id] = covered
        }
        for (id, target) in ordered {
            guard let from = current[id] else { continue }
            let fromParked = isParked(from), toParked = isParked(target)
            let isNew = opening.contains(id)
            func join() {
                let side = motion.entrySide(for: target)
                if blocked(side) {
                    plan.snaps[id] = target
                } else if shared.contains(side) {
                    plan.snaps[id] = target
                    cover(id, box: target, byFrames: false)
                } else {
                    let step = entryStep(id: id, from: from, target: target, motion: motion, screen: screen)
                    plan.stages[id] = step.written(step.from)
                    entering.append(step)
                }
            }
            if fromParked, toParked {
                plan.snaps[id] = target
            } else if toParked {
                let side = motion.exitSide(for: from)
                if blocked(side) {
                    plan.snaps[id] = target
                } else if shared.contains(side) {
                    cover(id, box: from, byFrames: true)
                } else {
                    exiting.append(exitStep(id: id, from: from, park: target, motion: motion, screen: screen))
                }
            } else if fromParked {
                join()
            } else if isNew, !motion.joinsFromOpening(from, target: target) {
                join()
            } else {
                sliding.append(.init(
                    id: id, from: isNew ? openingStart(from, screen: screen) : from, to: target, edge: .sliding
                ))
            }
        }
        plan.steps = entering + sliding + exiting
        return plan
    }
}

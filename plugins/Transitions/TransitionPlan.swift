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

        /// The part of the step's sweep that lies beyond `screen`, nil when the
        /// step stays inside it.
        func outside(step: Step, screen: Box) -> Box? {
            let side: PanSlideSide
            switch self {
            case let .entering(value), let .exiting(value): side = value
            case .sliding: return nil
            }
            return Self.outside(step: step, screen: screen, side: side)
        }

        static func outside(step: Step, screen: Box, side: PanSlideSide) -> Box? {
            guard let start = step.written(step.from) else { return nil }
            let x0 = min(start.x, step.glideTo.x)
            let x1 = max(start.x + start.width, step.glideTo.x + step.glideTo.width)
            let y0 = min(start.y, step.glideTo.y)
            let y1 = max(start.y + start.height, step.glideTo.y + step.glideTo.height)
            let beyond = side == .right ? (screen.x + screen.width, x1) : (x0, screen.x)
            guard beyond.1 > beyond.0 else { return nil }
            return Box(x: beyond.0, y: y0, width: beyond.1 - beyond.0, height: y1 - y0)
        }
    }

    /// How a window meets a display edge another display shares: the window
    /// server pulls a window onto whichever display holds most of it and
    /// reshapes it to that display, so a glide never writes such a frame.
    enum Limit: Equatable {
        /// Entering: the window waits just inside the display at `x` until the
        /// camera reaches it.
        case waits(atX: Double)
        /// Exiting: the window lands at `landing` once its edge nearest the
        /// display's reaches `hiddenAtX`, hidden under the covers by then.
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

        /// Where the window lands: the parked frame for an exit through a shared
        /// edge, the camera's last frame otherwise.
        var landing: Box {
            if case let .lands(box, _)? = limit { return box }
            return glideTo
        }

        /// The frame to write for a camera frame, nil once the window is hidden
        /// and the landing applies.
        func written(_ frame: Box) -> Box? {
            guard let limit else { return frame }
            switch (limit, edge) {
            case let (.waits(atX), .entering(.right)):
                return frame.x > atX ? Box(x: atX, y: frame.y, width: frame.width, height: frame.height) : frame
            case let (.waits(atX), .entering(.left)):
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

    /// The windows whose sweep leaves the display on a side another display
    /// shares: they pass under that display's windows once those are raised.
    func crossing(_ blocked: Set<PanSlideSide>, of screen: Box) -> [Step] {
        steps.filter { step in
            switch step.edge {
            case let .entering(side), let .exiting(side):
                return blocked.contains(side) && step.edge.outside(step: step, screen: screen) != nil
            case .sliding: return false
            }
        }
    }

}

enum TransitionPlan {

    /// The windows beyond `screen` that `crossing` sweeps over. Raised above
    /// the glide, they hide the part of each window that leaves the display.
    static func neighbourCovers(
        _ crossing: [PanSlidePlan.Step], of screen: Box, records: [WindowId: WindowRecord], isParked: (Box) -> Bool
    ) -> [WindowId] {
        let moving = Set(crossing.map(\.id))
        let bands = crossing.compactMap { $0.edge.outside(step: $0, screen: screen) }
        return records.filter { id, record in
            !moving.contains(id) && !isParked(record.frame) && bands.contains { record.frame.overlaps($0) }
        }.map(\.key).sorted()
    }

    /// Where an opaque panel must sit while `crossing` moves: the band beyond the
    /// shared edge, behind the raised neighbour windows, and the strip of the
    /// display's own edge the exits disappear under, behind the key window.
    static func coverFrames(_ crossing: [PanSlidePlan.Step], of screen: Box) -> (neighbour: Box?, edge: Box?) {
        var neighbour: Box?
        var edge: Box?
        func cover(_ box: Box?, _ other: Box) -> Box {
            let x0 = min(box?.x ?? other.x, other.x), y0 = min(box?.y ?? other.y, other.y)
            let x1 = max(box.map { $0.x + $0.width } ?? other.x + other.width, other.x + other.width)
            let y1 = max(box.map { $0.y + $0.height } ?? other.y + other.height, other.y + other.height)
            return Box(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        for step in crossing {
            guard let band = step.edge.outside(step: step, screen: screen) else { continue }
            neighbour = neighbour.map { cover($0, band) } ?? band
            guard case let .lands(_, hiddenAtX) = step.limit else { continue }
            let width: Double
            let x: Double
            if case .exiting(.right) = step.edge {
                width = screen.x + screen.width - hiddenAtX
                x = hiddenAtX
            } else {
                width = hiddenAtX - screen.x
                x = screen.x
            }
            let strip = Box(x: x, y: band.y, width: width, height: band.height)
            edge = edge.map { cover($0, strip) } ?? strip
        }
        return (neighbour, edge)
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

    /// The last frame the window server leaves alone for a window leaving
    /// `screen` toward `side`: until then it keeps most of the window here.
    static func hiddenAtX(leaving screen: Box, toward side: PanSlideSide, width: Double) -> Double {
        switch side {
        case .right: return screen.x + screen.width - width / 2
        case .left: return screen.x + width / 2
        }
    }

    static func glide(
        targets: [WindowId: Box],
        current: [WindowId: Box],
        area: Box,
        screen: Box,
        dockOnRight: Bool,
        panDirection: Int = 0,
        blocked: Set<PanSlideSide> = [],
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
                    // Every window travels the content's distance: the leaving column
                    // goes where the camera sends it, off the display, not merely to its edge.
                    let displacement = (travel ?? area.width) * (side == .right ? 1 : -1)
                    let camera = Box(x: from.x + displacement, y: from.y, width: from.width, height: from.height)
                    let limit: PanSlidePlan.Limit? = blocked.contains(side)
                        ? .lands(target, hiddenAtX: hiddenAtX(leaving: screen, toward: side, width: from.width))
                        : nil
                    exiting.append(.init(id: id, from: from, to: camera, edge: .exiting(side), limit: limit))
                }
            } else if fromParked {
                let side = side(entering: true, frame: from)
                if dockOnRight, side == .right {
                    plan.snaps[id] = target
                } else {
                    let entry = Box(x: target.x, y: target.y, width: from.width, height: from.height)
                    let staged = entryStage(side: side, entry: entry, by: travel ?? area.width, screen: screen)
                    var limit: PanSlidePlan.Limit?
                    if blocked.contains(side) {
                        // A shared edge is no place to wait: the window sits just inside
                        // the display, under the key window, until the camera reaches it.
                        let waitX = side == .right ? screen.x + screen.width - from.width : screen.x
                        limit = .waits(atX: waitX)
                    }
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

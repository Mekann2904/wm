import Foundation
import WmCore

/// Which side of the tiling area a window meets: the side the content travels
/// toward, the side it leaves by, or the side it arrives from.
enum PanSlideSide: Equatable {
    case left
    case right
}

extension PanSlideSide {
    /// The other side. Content that leaves through one edge arrives through the
    /// other: one motion, seen from both ends of the page.
    var opposite: PanSlideSide { self == .left ? .right : .left }

    /// The horizontal direction a window moving toward this side advances in.
    /// Every displacement multiplies by it, so no formula repeats a sign.
    var advance: Double { self == .left ? -1 : 1 }

    /// Which side of `area` the frame lies nearest: the side it already lies
    /// beyond (a park, an edge strip), else the side of the area's midpoint its
    /// own midpoint falls on. Ties go left, so the answer never depends on the
    /// order windows arrive in.
    ///
    /// The only rule that reads one frame on its own. It is used when a
    /// publication has no shared motion, and only then.
    static func nearest(to frame: Box, in area: Box) -> PanSlideSide {
        if frame.x + frame.width <= area.x + 2 { return .left }
        if frame.x >= area.x + area.width - 2 { return .right }
        return frame.x + frame.width / 2 <= area.x + area.width / 2 ? .left : .right
    }
}

/// How the page's content travels during one publication: which way it moves on
/// screen, and how far. One value per publication. Every window that leaves,
/// arrives, or is new takes its direction from it; nothing else decides a side.
///
/// The content moves for exactly two reasons, and they are the same motion: the
/// camera moved (the engine's `direction`, the viewport's change), or the layout
/// changed under a still camera (a column inserted, so the slots shift). Both are
/// derived here, once, from the boxes the publication carries. No park is an
/// input: a park is where a hidden window rests, never which edge a visible one
/// crosses.
struct PageMotion: Equatable {
    /// Which evidence fixed the side. Recorded for the trace and the self-tests;
    /// no step branches on it.
    enum Source: Equatable {
        /// `direction` was not zero: the engine knows the viewport moved.
        case camera
        /// A window was visible in both frames and moved: the slots shifted.
        case layout
        /// Nothing moved and the camera did not: each window uses the edge its
        /// own slot lies nearest.
        case edge
    }

    /// A window visible in both frames and the distance it moved.
    struct Shift: Equatable {
        let from: Box
        let to: Box
    }

    /// The geometry one publication offers, already partitioned by the plan.
    /// Frames only: no window id, no park, no publication.
    struct Evidence: Equatable {
        /// Windows visible in both frames, new windows and parks excluded: the
        /// only frames that can witness how far, and which way, the content moved.
        var sliding: [Shift] = []
        /// Current frames of the windows whose target is a park: the columns
        /// retreating off-screen.
        var leaving: [Box] = []
        /// `TransitionPublication.direction`; `+1` is the content moving left.
        var direction: Int = 0
        /// The tiling area: the reference for the per-window fallback, and the
        /// distance used when no frame measured one.
        var area: Box = Box()
    }

    /// The side the content travels toward, when the evidence gave one. Nil when
    /// it did not; then every caller goes through `exitSide(for:)` or
    /// `entrySide(for:)`.
    private let shared: PanSlideSide?
    /// How far content attached to the page travels: the smallest measured
    /// displacement, else the area's width, which always carries a window past
    /// an edge.
    let travel: Double
    let source: Source
    private let area: Box

    /// The one derivation.
    ///
    /// 1. `direction != 0`: the engine knows the page moved, so it fixes the
    ///    side, `+1` being the content moving left. The distance still comes
    ///    from a measurement, because the camera carries no distance.
    /// 2. `direction == 0` and a window moved: the layout moved the content. The
    ///    side is the sign of the smallest measured displacement, the distance is
    ///    that displacement.
    /// 3. `direction == 0`, nothing moved, a window leaves: the frame pushed
    ///    furthest from the area's midpoint decides the side; a tie goes to the
    ///    frame further right.
    /// 4. `direction == 0`, nothing moved, nothing leaves: no shared motion; the
    ///    per-window functions answer.
    static func of(_ evidence: Evidence) -> PageMotion {
        let measured = evidence.sliding.map { $0.to.x - $0.from.x }.filter { abs($0) > 0.5 }
        let step = measured.map { abs($0) }.min()
        let shared: PanSlideSide?
        let source: Source
        if evidence.direction != 0 {
            shared = evidence.direction > 0 ? .left : .right
            source = .camera
        } else if let step {
            let witness = measured.first { $0 == step } ?? measured.first { abs($0) == step }!
            shared = witness > 0 ? .right : .left
            source = .layout
        } else if let furthest = evidence.leaving.max(by: { a, b in
            let mid = evidence.area.x + evidence.area.width / 2
            let (da, db) = (abs(a.x + a.width / 2 - mid), abs(b.x + b.width / 2 - mid))
            return da == db ? a.x < b.x : da < db
        }) {
            shared = PanSlideSide.nearest(to: furthest, in: evidence.area)
            source = .edge
        } else {
            shared = nil
            source = .edge
        }
        return PageMotion(shared: shared, travel: step ?? evidence.area.width, source: source, area: evidence.area)
    }

    /// The edge a window leaving the page goes out by. `frame` is its current
    /// frame, never its park: a leaving window goes out the side the page is
    /// moving toward, and with no shared motion out the side it already lies on.
    func exitSide(for frame: Box) -> PanSlideSide {
        shared ?? .nearest(to: frame, in: area)
    }

    /// The edge a window arriving from off-screen comes in by: the shared side's
    /// opposite; with no shared motion, the side its own slot lies on.
    func entrySide(for target: Box) -> PanSlideSide {
        shared?.opposite ?? .nearest(to: target, in: area)
    }

    /// Whether a new window can keep the frame its app opened it in. It can when
    /// that frame overlaps its slot or lies on the entry side of it, so that its
    /// motion runs with the page. False only when the whole frame lies past the
    /// slot on the side the content leaves by: keeping it would swim against the
    /// page, and the window joins at the entry edge instead.
    func joinsFromOpening(_ opening: Box, target: Box) -> Bool {
        let side = entrySide(for: target)
        let openingEnd = side == .right ? opening.x + opening.width : opening.x
        let slotStart = side == .right ? target.x : target.x + target.width
        return (openingEnd - slotStart) * side.advance >= 0
    }
}

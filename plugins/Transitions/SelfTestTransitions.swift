import CoreGraphics
import Foundation
import WmCore
import WmSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in animatorTickRules(&test) },
        { test in animatorSupersedeRules(&test) },
        { test in panSpringTiming(&test) },
        { test in panSlidePlanRules(&test) },
        { test in coverDecisionRules(&test) },
        { test in sharedEdgeControllerRules(&test) },
        { test in landingRules(&test) },
        { test in freeEdgeStagingRule(&test) },
        { test in slideCacheEligibility(&test) },
    ]
}

private func isSliding(_ step: PanSlidePlan.Step) -> Bool {
    if case .sliding = step.edge { return true }
    return false
}

private func isExiting(_ step: PanSlidePlan.Step) -> Bool {
    if case .exiting = step.edge { return true }
    return false
}

private func enteringSide(_ step: PanSlidePlan.Step) -> PanSlideSide? {
    if case let .entering(side) = step.edge { return side }
    return nil
}

private func exitingSide(_ step: PanSlidePlan.Step) -> PanSlideSide? {
    if case let .exiting(side) = step.edge { return side }
    return nil
}

private final class Applied {
    var frames: [(WindowId, Box)] = []
}

private func fixtureAnimator(_ applied: Applied) -> Animator {
    Animator(duration: 0.5, easing: BezierCurve.default()) { entry, frame, _ in
        applied.frames.append((entry.id, frame))
        return true
    }
}

private func fixtureEntry(_ id: WindowId, from: Box, to: Box) -> Animator.Entry {
    Animator.Entry(TransitionEntry(id: id, from: from, to: to))
}

private let fixtureMonitor: MonitorId = 1

private func springSettleTime(travel: Double, velocity: Double = 0) -> Double? {
    for step in 0...2000 {
        let elapsed = Double(step) / 1000
        let progress = Animator.Spring.progress(elapsed: elapsed, velocity: velocity)
        let speed = Animator.Spring.velocity(elapsed: elapsed, velocity: velocity)
        if Animator.Spring.settled(progress: progress, velocity: speed, travel: travel) {
            return elapsed
        }
    }
    return nil
}

func animatorTickRules(_ test: inout SelfTest) {
    let applied = Applied()
    var settled: [Bool] = []
    let animator = fixtureAnimator(applied)
    animator.animate(
        entries: [fixtureEntry(7, from: Box(x: 0, y: 0, width: 10, height: 10), to: Box(x: 100, y: 0, width: 10, height: 10))],
        kind: .glide, on: fixtureMonitor
    ) { settled.append($0) }
    test.check(animator.inFlight(on: fixtureMonitor) && animator.inFlight(on: nil), "a glide starts in flight on its monitor")
    animator.tick()
    animator.lastTickAt = 0
    animator.tick()
    test.check(applied.frames.count == 2, "ticks apply frames regardless of pending cross-app writes")
    test.check(
        applied.frames.allSatisfy { abs($0.1.x - 0) > 0.001 || abs($0.1.x - 100) < 0.001 },
        "applied frames stay on the easing path"
    )
    test.check(
        Animator.tickAllowed(now: 10.0, lastTickAt: nil),
        "the first fire writes"
    )
    test.check(
        Animator.tickAllowed(now: 10.0, lastTickAt: 9.983),
        "a fire 2 ms after the last one writes"
    )
    test.check(
        Animator.tickAllowed(now: 10.0, lastTickAt: 9.998)
            && !Animator.tickAllowed(now: 10.0, lastTickAt: 9.9995),
        "a fire half a step after the last one is skipped"
    )
    animator.finishAllNow()
    test.check(!animator.inFlight(on: nil) && settled.isEmpty, "finishAllNow ends the motion before its settle arrives")
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    test.check(settled == [true], "a motion cut short settles as cancelled")
}

func animatorSupersedeRules(_ test: inout SelfTest) {
    let applied = Applied()
    let animator = fixtureAnimator(applied)
    let start = Box(x: 0, y: 0, width: 10, height: 10)
    let end = Box(x: 100, y: 0, width: 10, height: 10)
    animator.animate(entries: [fixtureEntry(7, from: start, to: end)], kind: .glide, on: fixtureMonitor)
    applied.frames.removeAll()
    animator.animate(
        entries: [fixtureEntry(7, from: Box(x: 40, y: 0, width: 10, height: 10), to: Box(x: 200, y: 0, width: 10, height: 10))],
        kind: .glide, on: fixtureMonitor
    )
    test.check(
        !applied.frames.contains { $0.0 == 7 && abs($0.1.x - 100) < 0.001 },
        "supersede must not snap carried windows to the old target"
    )

    applied.frames.removeAll()
    animator.animate(entries: [fixtureEntry(7, from: start, to: end)], kind: .glide, on: fixtureMonitor)
    applied.frames.removeAll()
    animator.finishOtherKinds(than: .workspaceSlide, on: fixtureMonitor)
    test.check(
        applied.frames.contains { $0.0 == 7 && abs($0.1.x - 100) < 0.001 },
        "cross-kind pre-snap lands the old animation's target"
    )
    animator.animate(
        entries: [fixtureEntry(7, from: end, to: Box(x: 100, y: 800, width: 10, height: 10))],
        kind: .workspaceSlide, on: fixtureMonitor
    )
    applied.frames.removeAll()
    animator.animate(
        entries: [fixtureEntry(7, from: Box(x: 100, y: 400, width: 10, height: 10), to: end)],
        kind: .workspaceSlide, on: fixtureMonitor
    )
    test.check(
        !applied.frames.contains { $0.0 == 7 && abs($0.1.y - 800) < 0.001 },
        "same-kind supersede keeps the carried-window contract"
    )

    applied.frames.removeAll()
    animator.animate(
        entries: [fixtureEntry(7, from: Box(x: 0, y: 400, width: 10, height: 10), to: Box(x: 200, y: 400, width: 10, height: 10))],
        kind: .glide, on: fixtureMonitor
    )
    test.check(
        applied.frames.contains { $0.0 == 7 && abs($0.1.y - 0) < 0.001 },
        "cross-kind supersede inside animate snaps the old target too"
    )
    animator.finishAllNow()

    let instant = Animator(duration: 0, easing: .default()) { _, _, _ in true }
    test.check(instant.instant, "a zero duration is instant")
    var landed = false
    instant.animate(entries: [fixtureEntry(8, from: start, to: end)], kind: .glide, on: fixtureMonitor) { landed = !$0 }
    test.check(!instant.inFlight(on: fixtureMonitor), "an instant motion is never in flight")
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    test.check(landed, "an instant motion settles as committed")
}

func panSpringTiming(_ test: inout SelfTest) {
    let firstFrame = Animator.Spring.progress(elapsed: 0.0167, velocity: 0)
    let hundred = Animator.Spring.progress(elapsed: 0.1, velocity: 0)
    test.check(firstFrame < 0.1, "a pan from rest has moved under 10% after one frame")
    test.check((0.7...0.85).contains(hundred), "a pan from rest has covered 70 to 85% at 100 ms")
    test.check(
        Animator.Spring.progress(elapsed: 0.17, velocity: 0) >= 0.95,
        "a pan from rest has covered at least 95% at 170 ms"
    )
    var previous = -Double.infinity
    var monotone = true
    var peak = 0.0
    for step in 0...2000 {
        let progress = Animator.Spring.progress(elapsed: Double(step) / 1000, velocity: 0)
        monotone = monotone && progress >= previous
        peak = max(peak, progress)
        previous = progress
    }
    test.check(monotone && peak <= 1, "a pan from rest never backs up and never overshoots")

    test.check(
        springSettleTime(travel: 1920).map { (0.29...0.36).contains($0) } ?? false,
        "a full-width pan settles between 290 and 360 ms"
    )
    test.check(
        springSettleTime(travel: 850).map { (0.27...0.33).contains($0) } ?? false,
        "a narrow pan settles between 270 and 330 ms"
    )
    test.check(
        [1920.0, 850].allSatisfy { travel in
            let last = springSettleTime(travel: travel) ?? 0
            let before = Animator.Spring.progress(elapsed: last - 0.0167, velocity: 0)
            return (1 - before) * travel <= 2 * Animator.Spring.tolerance
        },
        "the frame before a pan settles moves no more than two pixels"
    )
    test.check(
        [1920.0, 850].allSatisfy { travel in
            !Animator.Spring.settled(
                progress: Animator.Spring.progress(elapsed: 0.2, velocity: 0),
                velocity: Animator.Spring.velocity(elapsed: 0.2, velocity: 0),
                travel: travel
            )
        },
        "neither pan has settled at 200 ms"
    )

    test.check(
        Animator.Spring.carriedVelocity(4, from: 500, to: 500) == 4,
        "a retarget that keeps its travel carries the same velocity"
    )
    test.check(
        Animator.Spring.carriedVelocity(4, from: 500, to: -250) == -8,
        "a reversal onto half the travel carries twice the velocity the other way"
    )
    test.check(
        Animator.Spring.carriedVelocity(4, from: 500, to: 0) == 0,
        "a retarget that ends where it started carries no velocity"
    )

    var dipped = false
    var returned = false
    var overshoot = 0.0
    for step in 0...2000 {
        let progress = Animator.Spring.progress(elapsed: Double(step) / 1000, velocity: -10)
        dipped = dipped || progress < 0
        returned = returned || (dipped && progress > 0)
        overshoot = max(overshoot, progress)
    }
    test.check(
        dipped && returned && overshoot <= 1,
        "a reversed pan dips behind its start, comes back, and never overshoots"
    )
    test.check(
        springSettleTime(travel: 850, velocity: -10).map { $0 < 1 } ?? false,
        "a reversed pan settles"
    )

    let applied = Applied()
    var clock: CFTimeInterval = 1000
    let animator = Animator(duration: 0.1, easing: .default(), now: { clock }) { entry, frame, _ in
        applied.frames.append((entry.id, frame))
        return true
    }
    animator.animate(
        entries: [fixtureEntry(11, from: Box(x: 0, y: 0, width: 10, height: 10), to: Box(x: 100, y: 0, width: 10, height: 10))],
        kind: .glide, on: fixtureMonitor, timing: .spring
    )
    clock += 0.05
    animator.lastTickAt = nil
    animator.tick()
    let firstX = applied.frames.last.map { $0.1.x } ?? -1
    test.check(
        abs(firstX - 100 * Animator.Spring.progress(elapsed: 0.05, velocity: 0)) < 0.01,
        "an injected clock puts a gliding window on the spring's own position"
    )
    animator.animate(
        entries: [
            fixtureEntry(11, from: Box(x: firstX, y: 0, width: 10, height: 10), to: Box(x: 200, y: 0, width: 10, height: 10))
        ],
        kind: .glide, on: fixtureMonitor, timing: .spring
    )
    clock += 0.02
    animator.lastTickAt = nil
    animator.tick()
    let carriedX = applied.frames.last.map { $0.1.x } ?? -1
    let coldX = firstX + (200 - firstX) * Animator.Spring.progress(elapsed: 0.02, velocity: 0)
    test.check(carriedX > coldX, "a pan retargeted mid-flight keeps its momentum")
    animator.finishAllNow()
    animator.lastTickAt = nil
    animator.tick()
}

func panSlidePlanRules(_ test: inout SelfTest) {
    let area = Box(x: 0, y: 0, width: 1000, height: 800)
    let parked: (Box) -> Bool = { frame in
        frame.y >= area.y + area.height - 30
            && (frame.x + frame.width <= area.x + 2 || frame.x >= area.x + area.width - 2)
    }
    let slot0 = Box(x: 0, y: 0, width: 500, height: 800)
    let slot1 = Box(x: 500, y: 0, width: 500, height: 800)
    let cornerLeft = Box(x: -499, y: 799, width: 500, height: 800)
    let cornerRight = Box(x: 999, y: 799, width: 500, height: 800)

    for corner in [cornerLeft, cornerRight] {
        for direction in [-1, 1] {
            let right = direction > 0
            let plan = TransitionPlan.glide(
                targets: [1: corner, 2: right ? slot0 : slot1, 3: right ? slot1 : slot0],
                current: [1: right ? slot0 : slot1, 2: right ? slot1 : slot0, 3: corner],
                area: area, screen: area, dockOnRight: false,
                panDirection: direction, isParked: parked
            )
            test.check(plan.steps.count == 3, "safe-corner pan plans all three windows")
            test.check(plan.steps.allSatisfy { ($0.glideTo.x - $0.from.x) * Double(direction) < 0 },
                  "safe-corner pan: entering and exiting windows follow visible motion (direction=\(direction), corner=\(corner.x))")
            let jump = TransitionPlan.glide(
                targets: [1: corner, 3: slot0], current: [1: slot0, 3: corner],
                area: area, screen: area, dockOnRight: false,
                panDirection: direction, isParked: parked
            )
            test.check(jump.steps.count == 2 && jump.steps.allSatisfy {
                ($0.glideTo.x - $0.from.x) * Double(direction) < 0
            }, "safe-corner pan: full-page jumps preserve direction")
            let dock = TransitionPlan.glide(
                targets: [1: corner, 3: right ? slot1 : slot0],
                current: [1: right ? slot0 : slot1, 3: corner],
                area: area, screen: area, dockOnRight: true,
                panDirection: direction, isParked: parked
            )
            test.check(dock.snaps[right ? 3 : 1] != nil && dock.steps.count == 1,
                      "safe-corner pan: right-side traffic snaps behind dock regardless of parking corner")
        }
    }

    let planRight = TransitionPlan.glide(
        targets: [1: cornerLeft, 2: slot0, 3: slot1],
        current: [1: slot0, 2: slot1, 3: cornerRight],
        area: area,
        screen: area,
        dockOnRight: false,
        isParked: parked
    )
    test.check(planRight.steps.count == 3, "pan plan: every moved window plans a step")
    test.check(
        planRight.steps.map(\.id) == [3, 2, 1],
        "pan plan: entering first, plain slides second, exits last"
    )
    guard let enter = planRight.steps.first(where: { $0.id == 3 }) else {
        test.check(false, "pan plan: entering step present")
        return
    }
    test.check(
        planRight.stages[3] == Box(x: 1000, y: 0, width: 500, height: 800)
            && enter.from == planRight.stages[3] && enter.glideTo == slot1,
        "pan plan: entering column starts one travel beyond the right edge and slides in lockstep"
    )
    test.check(
        planRight.steps.first(where: { $0.id == 2 })?.from == slot1
            && planRight.steps.first(where: { $0.id == 2 })?.glideTo == slot0,
        "pan plan: visible column interpolates between slots"
    )
    let exit = planRight.steps.first(where: { $0.id == 1 })
    test.check(
        exit?.glideTo == Box(x: -500, y: 0, width: 500, height: 800) && exit?.from == slot0,
        "pan plan: the exiting column glides the content's distance off the display, not to the corner"
    )
    test.check(planRight.snaps.isEmpty, "pan plan: no snaps when every endpoint is visible")

    let planLeft = TransitionPlan.glide(
        targets: [1: slot0, 2: slot1, 3: cornerRight],
        current: [1: cornerLeft, 2: slot0, 3: slot1],
        area: area,
        screen: area,
        dockOnRight: false,
        isParked: parked
    )
    test.check(
        planLeft.stages[1] == Box(x: -500, y: 0, width: 500, height: 800),
        "pan plan: left pan starts the entering column one travel beyond the left edge"
    )
    test.check(
        planLeft.steps.first(where: { $0.id == 3 })?.glideTo
            == Box(x: 1000, y: 0, width: 500, height: 800),
        "pan plan: left pan sends the rightmost column one travel beyond the right edge"
    )

    let planStay = TransitionPlan.glide(
        targets: [4: cornerLeft],
        current: [4: cornerRight],
        area: area,
        screen: area,
        dockOnRight: false,
        isParked: parked
    )
    test.check(
        planStay.snaps[4] == cornerLeft && planStay.steps.isEmpty && planStay.stages.isEmpty,
        "pan plan: park-to-park moves snap directly"
    )

    let strip = Box(x: -499, y: 0, width: 500, height: 800)
    let planResume = TransitionPlan.glide(
        targets: [1: cornerLeft],
        current: [1: strip],
        area: area,
        screen: area,
        dockOnRight: false,
        isParked: parked
    )
    test.check(
        planResume.steps.first(where: { $0.id == 1 })?.glideTo
            == Box(x: -1499, y: 0, width: 500, height: 800),
        "pan plan: a window already at the edge strip glides a screen further out until the settle parks it"
    )

    let planMixed = TransitionPlan.glide(
        targets: [5: slot0, 6: slot1],
        current: [5: cornerLeft, 6: cornerRight],
        area: area,
        screen: area,
        dockOnRight: false,
        isParked: parked
    )
    test.check(
        planMixed.stages[5] == Box(x: -1000, y: 0, width: 500, height: 800)
            && planMixed.stages[6] == Box(x: 1500, y: 0, width: 500, height: 800),
        "pan plan: without visible motion, entrances take their own corner's side one screen beyond"
    )

    let dockArea = Box(x: 0, y: 0, width: 742, height: 800)
    let screen = Box(x: 0, y: 0, width: 1000, height: 800)
    let planDockClosed = TransitionPlan.glide(
        targets: [6: Box(x: 242, y: 0, width: 500, height: 800)],
        current: [6: cornerRight],
        area: dockArea,
        screen: screen,
        dockOnRight: false,
        isParked: parked
    )
    test.check(
        planDockClosed.stages[6] == Box(x: 1000, y: 0, width: 500, height: 800),
        "pan plan: dock closed, an entering column starts beyond the MONITOR edge, not the tiling-area edge"
    )

    let slot = Box(x: 242, y: 0, width: 500, height: 800)
    let planDockEnter = TransitionPlan.glide(
        targets: [6: slot],
        current: [6: cornerRight],
        area: dockArea,
        screen: screen,
        dockOnRight: true,
        isParked: parked
    )
    test.check(
        planDockEnter.snaps[6] == slot && planDockEnter.stages.isEmpty
            && planDockEnter.steps.isEmpty,
        "pan plan: dock open, a right-affinity entering column lands at its slot (no sweep across the dock)"
    )
    let planDockExit = TransitionPlan.glide(
        targets: [6: cornerRight],
        current: [6: slot],
        area: dockArea,
        screen: screen,
        dockOnRight: true,
        isParked: parked
    )
    test.check(
        planDockExit.snaps[6] == cornerRight && planDockExit.steps.isEmpty
            && planDockExit.stages.isEmpty,
        "pan plan: dock open, a right-affinity exiting column snaps to its corner park (no sweep across the dock)"
    )
    let planDockLeft = TransitionPlan.glide(
        targets: [5: slot0],
        current: [5: cornerLeft],
        area: dockArea,
        screen: screen,
        dockOnRight: true,
        isParked: parked
    )
    test.check(
        planDockLeft.stages[5] == Box(x: -742, y: 0, width: 500, height: 800)
            && !planDockLeft.steps.isEmpty,
        "pan plan: dock open, LEFT-affinity traffic keeps its glide from beyond the edge"
    )

    let wideParked = Box(x: -749, y: cornerLeft.y, width: 750, height: slot0.height)
    let resizeOnEntry = TransitionPlan.glide(
        targets: [9: slot0], current: [9: wideParked], area: area, screen: screen,
        dockOnRight: false, isParked: parked
    )
    let wideStrip = Box(x: -1000, y: slot0.y, width: 750, height: slot0.height)
    test.check(
        resizeOnEntry.stages[9] == wideStrip && resizeOnEntry.steps.first?.from == wideStrip
            && resizeOnEntry.steps.first?.glideTo == slot0,
        "glide: an entering window moves out of parking at its original size beyond the edge and resizes during the glide"
    )

    test.check(
        TransitionPlan.glide(targets: [9: slot0], current: [:], area: area, screen: area, dockOnRight: false, isParked: parked)
            .snaps == [9: slot0],
        "pan plan: a window without a current frame snaps to its target"
    )
}

func coverDecisionRules(_ test: inout SelfTest) {
    let area = Box(x: 0, y: 0, width: 1000, height: 800)
    let parked: (Box) -> Bool = { frame in
        frame.y >= area.y + area.height - 30
            && (frame.x + frame.width <= area.x + 2 || frame.x >= area.x + area.width - 2)
    }
    let slot0 = Box(x: 0, y: 0, width: 500, height: 800)
    let slot1 = Box(x: 500, y: 0, width: 500, height: 800)
    let cornerLeft = Box(x: -499, y: 799, width: 500, height: 800)
    let cornerRight = Box(x: 999, y: 799, width: 500, height: 800)
    let left = Box(x: -1000, y: 0, width: 1000, height: 800)
    let right = Box(x: 1000, y: 0, width: 1000, height: 800)
    let below = Box(x: 0, y: 800, width: 1000, height: 800)
    let above = Box(x: 0, y: -800, width: 1000, height: 800)
    func plan(direction: Int, dockOnRight: Bool = false, blocked: Set<PanSlideSide> = []) -> PanSlidePlan {
        let forward = direction > 0
        return TransitionPlan.glide(
            targets: [1: forward ? cornerLeft : slot0, 2: forward ? slot0 : slot1, 3: forward ? slot1 : cornerRight],
            current: [1: forward ? slot0 : cornerLeft, 2: forward ? slot1 : slot0, 3: forward ? cornerRight : slot1],
            area: area, screen: area, dockOnRight: dockOnRight,
            panDirection: direction, blocked: blocked, isParked: parked
        )
    }
    test.check(
        TransitionPlan.blockedSides(of: area, others: [left]) == [.left],
        "blocked sides: a display on the left blocks the left edge only"
    )
    test.check(
        TransitionPlan.blockedSides(of: area, others: [right]) == [.right],
        "blocked sides: a display on the right blocks the right edge only"
    )
    test.check(
        TransitionPlan.blockedSides(of: area, others: [left, right]) == [.left, .right],
        "blocked sides: displays on both sides block both edges"
    )
    test.check(
        TransitionPlan.blockedSides(of: area, others: [above, below]).isEmpty,
        "blocked sides: displays above or below block nothing"
    )
    test.check(
        TransitionPlan.blockedSides(of: area, others: []).isEmpty,
        "blocked sides: no other display blocks nothing"
    )
    test.check(
        TransitionPlan.blockedSides(of: area, others: [Box(x: 1000, y: 800, width: 1000, height: 800)]).isEmpty,
        "blocked sides: a display to the right without vertical overlap blocks nothing"
    )
    let bothSides: Set<PanSlideSide> = [.left, .right]
    let forwardPlan = plan(direction: 1, blocked: bothSides)
    let backwardPlan = plan(direction: -1, blocked: bothSides)
    test.check(
        forwardPlan.crossing(bothSides, of: area).count == 1 && backwardPlan.crossing(bothSides, of: area).count == 1,
        "pan symmetry: both pan directions cross the same number of shared edges"
    )
    test.check(
        forwardPlan.steps.count == 3 && backwardPlan.steps.count == 3 && forwardPlan.snaps.isEmpty
            && backwardPlan.snaps.isEmpty && forwardPlan.stages.count == 1 && backwardPlan.stages.count == 1,
        "pan symmetry: with displays on both sides every column glides, the entering one from its stage"
    )
    test.check(
        forwardPlan.crossing(bothSides, of: area).compactMap(exitingSide) == [.left]
            && backwardPlan.crossing(bothSides, of: area).compactMap(exitingSide) == [.right]
            && forwardPlan.crossing(bothSides, of: area).compactMap(enteringSide).isEmpty,
        "pan symmetry: only the leaving column crosses; the entering one waits inside the display"
    )
    let waiting = forwardPlan.steps.first { $0.id == 3 }
    test.check(
        waiting?.limit == .waits(atX: 500) && waiting?.from == Box(x: 1000, y: 0, width: 500, height: 800)
            && waiting?.glideTo == slot1 && forwardPlan.stages[3] == slot1,
        "a shared edge is no place to wait: the entering column is staged just inside it and the camera frames clamp there"
    )
    test.check(
        waiting?.written(Box(x: 1200, y: 0, width: 500, height: 800)) == slot1
            && waiting?.written(Box(x: 300, y: 0, width: 500, height: 800)) == Box(x: 300, y: 0, width: 500, height: 800),
        "an entering column stays at the edge until the camera reaches it, then follows the camera"
    )
    let leftExit = forwardPlan.steps.first { $0.id == 1 }
    test.check(
        leftExit?.limit == .lands(cornerLeft, hiddenAtX: 250) && leftExit?.landing == cornerLeft
            && leftExit?.glideTo == Box(x: -500, y: 0, width: 500, height: 800),
        "a column leaving through a shared edge lands at its park, not at the camera's end"
    )
    test.check(
        leftExit?.written(Box(x: -249, y: 0, width: 500, height: 800)) != nil
            && leftExit?.written(Box(x: -250, y: 0, width: 500, height: 800)) == nil,
        "the leaving column is hidden once its inner edge passes the display's outer half"
    )
    let rightExitPlan = plan(direction: -1, blocked: [.right])
    let rightExit = rightExitPlan.steps.first { $0.id == 3 }
    test.check(
        rightExit?.limit == .lands(cornerRight, hiddenAtX: 750)
            && rightExit?.written(Box(x: 749, y: 0, width: 500, height: 800)) != nil
            && rightExit?.written(Box(x: 750, y: 0, width: 500, height: 800)) == nil,
        "the window server pulls a window onto the display holding most of it: the last frame stays this side"
    )
    test.check(
        rightExitPlan.crossing([.right], of: area).map(\.id) == [3] && rightExitPlan.steps.count == 3,
        "a shared right edge: a backward pan crosses with its right exit only"
    )
    let frames = TransitionPlan.coverFrames(rightExitPlan.crossing([.right], of: area), of: area)
    test.check(
        frames.neighbour == Box(x: 1000, y: 0, width: 500, height: 800)
            && frames.edge == Box(x: 750, y: 0, width: 250, height: 800),
        "the covers: the neighbour display's band behind its raised windows, the display's own outer half"
    )
    test.check(
        TransitionPlan.coverFrames(forwardPlan.crossing(bothSides, of: area), of: area).edge == Box(x: 0, y: 0, width: 250, height: 800)
            && TransitionPlan.coverFrames(forwardPlan.crossing(bothSides, of: area), of: area).neighbour
                == Box(x: -500, y: 0, width: 500, height: 800),
        "the mirrored exit covers the left half of the display and the left neighbour's band"
    )
    let forwardRight = plan(direction: 1, blocked: [.right])
    test.check(
        forwardRight.crossing([.right], of: area).isEmpty && forwardRight.steps.first { $0.id == 2 }.map(isSliding) == true
            && forwardRight.steps.first { $0.id == 1 }?.limit == nil
            && forwardRight.steps.first { $0.id == 1 }?.glideTo == Box(x: -500, y: 0, width: 500, height: 800),
        "a right neighbour leaves the forward pan's free left exit alone and crosses nothing"
    )
    let vacatedSlot = TransitionPlan.glide(
        targets: [1: cornerLeft, 3: slot1], current: [1: slot1, 3: cornerRight],
        area: area, screen: area, dockOnRight: false, panDirection: 1, blocked: bothSides, isParked: parked
    )
    test.check(
        vacatedSlot.crossing(bothSides, of: area).map(\.id) == [1]
            && vacatedSlot.steps.first { $0.id == 1 }.flatMap(exitingSide) == .left,
        "a column gliding out of the entering slot crosses the edge it leaves through"
    )

    let neighbourWindows = FakePluginHost()
    for (id, frame) in [
        (WindowId(7), Box(x: 1000, y: 0, width: 600, height: 800)), (WindowId(8), Box(x: 1600, y: 0, width: 400, height: 800)),
        (WindowId(9), cornerRight), (WindowId(10), Box(x: -1000, y: 0, width: 1000, height: 800)),
    ] {
        neighbourWindows.register(window: id, frame: frame)
    }
    let neighbour = neighbourWindows.records
    test.check(
        TransitionPlan.neighbourCovers(
            plan(direction: -1, blocked: [.right]).crossing([.right], of: area), of: area, records: neighbour, isParked: parked
        ) == [7],
        "the windows of the neighbour display that the crossing sweep reaches are its covers"
    )
    test.check(
        TransitionPlan.neighbourCovers(
            plan(direction: 1, blocked: bothSides).crossing(bothSides, of: area), of: area, records: neighbour, isParked: parked
        ) == [10],
        "a sweep through the left shared edge takes the left neighbour's covers"
    )
    test.check(
        TransitionPlan.neighbourCovers(
            [], of: area, records: neighbour, isParked: parked
        ).isEmpty,
        "a glide that stays inside the display raises nothing"
    )

    let docked = plan(direction: 1, dockOnRight: true, blocked: bothSides)
    test.check(
        docked.snaps.count == 1 && docked.steps.count == 2
            && docked.steps.filter(isExiting).count == 1,
        "pan symmetry: the column entering behind the dock lands without animating"
    )
}

func slideCacheEligibility(_ test: inout SelfTest) {
    let viewport = Box(x: 0, y: 0, width: 1000, height: 800)
    let onScreen = TransitionEntry(
        id: 5,
        from: Box(x: 100, y: 100, width: 400, height: 600),
        to: Box(x: 100, y: -900, width: 400, height: 600)
    )
    let offScreen = TransitionEntry(
        id: 6,
        from: Box(x: 100, y: 1700, width: 400, height: 600),
        to: Box(x: 100, y: 100, width: 400, height: 600)
    )
    test.check(
        !WorkspaceSlide.cacheEligible(entry: onScreen, viewport: viewport),
        "an on-screen window captures live, not from the cache"
    )
    test.check(
        WorkspaceSlide.cacheEligible(entry: offScreen, viewport: viewport),
        "an off-screen (incoming) window accepts the cached image"
    )
}

private final class RecordingCovers: EdgeCovering {
    var shown: [(frame: Box, display: MonitorId, key: WindowId?)] = []
    var hidden = 0

    func show(_ frame: Box, on screen: MonitorId, below key: WindowId?, image: CGImage?) {
        shown.append((frame, screen, key))
    }

    func hide() { hidden += 1 }
}

/// The display holding `box` in the two-display fixture: 1 for the pan display,
/// 2 for the one to its right, 3 for the one to its left.
private func fixtureDisplay(_ box: Box) -> MonitorId? {
    if box.x >= 1000 { return MonitorId(2) }
    if box.x + box.width <= 0 { return MonitorId(3) }
    return FakePluginHost.fixtureMonitor.id
}

private func sharedEdgeFixture() -> (host: FakePluginHost, covers: RecordingCovers, controller: TransitionController) {
    let monitor = FakePluginHost.fixtureMonitor
    let area = monitor.frame
    let host = FakePluginHost()
    host.monitors = [monitor]
    host.decorations.parked = { frame in
        frame.y >= area.y + area.height - 30
            && (frame.x + frame.width <= area.x + 2 || frame.x >= area.x + area.width - 2)
    }
    for (id, frame) in [
        (WindowId(1), Box(x: 0, y: 0, width: 500, height: 800)), (WindowId(2), Box(x: 500, y: 0, width: 500, height: 800)),
        (WindowId(3), Box(x: 999, y: 799, width: 500, height: 800)), (WindowId(7), Box(x: 1000, y: 0, width: 600, height: 800)),
    ] {
        host.register(window: id, frame: frame)
    }
    let covers = RecordingCovers()
    let controller = TransitionController(
        host: host, duration: 0.5, easing: .default(), covers: covers, displayContaining: fixtureDisplay)
    return (host, covers, controller)
}

func sharedEdgeControllerRules(_ test: inout SelfTest) {
    let monitor = FakePluginHost.fixtureMonitor
    let neighbour = Box(x: 1000, y: 0, width: 1000, height: 800)
    let slot0 = Box(x: 0, y: 0, width: 500, height: 800)
    let slot1 = Box(x: 500, y: 0, width: 500, height: 800)
    let cornerLeft = Box(x: -499, y: 799, width: 500, height: 800)
    let cornerRight = Box(x: 999, y: 799, width: 500, height: 800)
    let (host, covers, controller) = sharedEdgeFixture()
    func publish(_ targets: [WindowId: Box], direction: Int) {
        controller.publish(
            TransitionPublication(
                monitor: monitor, targets: targets, snap: [], direction: direction, area: monitor.frame,
                dockOnRight: false, otherMonitors: [neighbour], settled: { _ in }))
    }
    host.holdsRaises = true
    host.focusedWindowID = 3
    publish([1: cornerRight, 2: slot1, 3: slot0], direction: -1)
    test.check(
        covers.shown.count == 2
            && covers.shown[0].display == MonitorId(2)
            && covers.shown[0].frame == Box(x: 1000, y: 0, width: 500, height: 800)
            && covers.shown[1].display == monitor.id
            && covers.shown[1].frame == Box(x: 750, y: 0, width: 250, height: 800)
            && covers.shown.allSatisfy { $0.key == 3 },
        "an exit through a shared edge covers the neighbour's band and the display's outer half with wallpaper panels, under the key window"
    )
    test.check(
        host.raises.count == 1 && host.raises.first?.windows == [7] && host.raises.first?.subjects == [1]
            && host.raises.first?.monitor == monitor.id
            && !host.appliedFrames.contains { $0.id == 1 },
        "a column leaving through a shared edge raises the neighbour's windows first, without moving anything"
    )
    test.check(
        !controller.inFlight(on: monitor.id),
        "the glide waits for the neighbour's windows to be raised"
    )
    host.heldRaise?()
    test.check(
        controller.inFlight(on: monitor.id),
        "the glide starts once they are"
    )
    controller.cancel(on: nil, except: [])
    test.check(covers.hidden == 2, "a cancelled glide hides its panels")
    test.check(
        host.appliedFrames.last { $0.id == 1 }?.frame == cornerRight,
        "cut short, the leaving column lands at its park"
    )

    publish([1: cornerRight, 2: slot1, 3: slot0], direction: -1)
    let waiting = host.heldRaise
    controller.cancel(on: monitor.id, except: [])
    waiting?()
    test.check(
        !controller.inFlight(on: monitor.id),
        "a glide cancelled while its raise waits never starts"
    )
    test.check(covers.hidden == 4, "cancelling while waiting hides the panels too")

    for (id, frame) in [(WindowId(1), slot0), (WindowId(2), slot1), (WindowId(3), cornerRight)] {
        host.register(window: id, frame: frame)
    }
    let raisesBefore = host.raises.count
    let shownBefore = covers.shown.count
    let appliedBefore = host.appliedFrames.count
    publish([1: cornerLeft, 2: slot0, 3: slot1], direction: 1)
    test.check(
        host.raises.count == raisesBefore && covers.shown.count == shownBefore && controller.inFlight(on: monitor.id)
            && host.dispatchedFrames.contains { $0.id == 3 && $0.frame == slot1 }
            && !host.appliedFrames[appliedBefore...].contains { $0.id == 3 },
        "an entering column through a shared edge is staged just inside it and glides at once: nothing crosses, nothing is raised"
    )
    controller.cancel(on: nil, except: [])
}

func landingRules(_ test: inout SelfTest) {
    let applied = Applied()
    let animator = fixtureAnimator(applied)
    let park = Box(x: -499, y: 799, width: 500, height: 800)
    let step = PanSlidePlan.Step(
        id: 1, from: Box(x: 500, y: 0, width: 500, height: 800),
        to: Box(x: 1500, y: 0, width: 500, height: 800), edge: .exiting(.right),
        limit: .lands(park, hiddenAtX: 750))
    animator.animate(entries: [Animator.Entry(step)], kind: .glide, on: fixtureMonitor)
    Thread.sleep(forTimeInterval: 0.3)
    animator.lastTickAt = 0
    animator.tick()
    test.check(
        applied.frames.last?.0 == 1 && applied.frames.last?.1 == park && animator.inFlight(on: fixtureMonitor)
            && applied.frames.count == 1,
        "a leaving column lands at its park from the first frame that would hide it, never past the display's outer half"
    )
    Thread.sleep(forTimeInterval: 0.3)
    animator.lastTickAt = 0
    animator.tick()
    test.check(
        !animator.inFlight(on: fixtureMonitor) && applied.frames.count == 1,
        "a landed column is written once; later ticks leave it alone"
    )
    animator.finishAllNow()
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))

    let waiting = Applied()
    let waitingAnimator = fixtureAnimator(waiting)
    let enter = PanSlidePlan.Step(
        id: 3, from: Box(x: 1000, y: 0, width: 500, height: 800), to: Box(x: 500, y: 0, width: 500, height: 800),
        edge: .entering(.right), limit: .waits(atX: 500))
    waitingAnimator.animate(entries: [Animator.Entry(enter)], kind: .glide, on: fixtureMonitor)
    waitingAnimator.lastTickAt = 0
    waitingAnimator.tick()
    test.check(
        waiting.frames.last?.1 == Box(x: 500, y: 0, width: 500, height: 800),
        "an entering column through a shared edge writes its wait frame, not the camera's first frame"
    )
    waitingAnimator.finishAllNow()
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
}

func freeEdgeStagingRule(_ test: inout SelfTest) {
    let monitor = FakePluginHost.fixtureMonitor
    let area = monitor.frame
    let slot1 = Box(x: 500, y: 0, width: 500, height: 800)
    let cornerRight = Box(x: 999, y: 799, width: 500, height: 800)
    let stage = Box(x: 1500, y: 0, width: 500, height: 800)
    let host = FakePluginHost()
    host.monitors = [monitor]
    host.decorations.parked = { frame in
        frame.y >= area.y + area.height - 30
            && (frame.x + frame.width <= area.x + 2 || frame.x >= area.x + area.width - 2)
    }
    for (id, frame) in [(WindowId(3), cornerRight)] {
        host.register(window: id, frame: frame)
    }
    let covers = RecordingCovers()
    let controller = TransitionController(
        host: host, duration: 0.5, easing: .default(), covers: covers, displayContaining: fixtureDisplay)
    controller.publish(
        TransitionPublication(
            monitor: monitor,
            targets: [3: slot1],
            snap: [],
            direction: 1,
            area: area,
            dockOnRight: false,
            otherMonitors: [],
            settled: { _ in }
        ))
    test.check(
        host.raises.isEmpty && covers.shown.isEmpty
            && host.dispatchedFrames.contains { $0.id == 3 && $0.frame == stage },
        "a free right edge stages the entering column beyond it at once, unread, with nothing to raise or cover"
    )
    controller.cancel(on: nil, except: [])
}

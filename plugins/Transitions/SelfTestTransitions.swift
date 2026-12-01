import Foundation
import WmCore
import WmSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in animatorTickRules(&test) },
        { test in animatorSupersedeRules(&test) },
        { test in panSpringTiming(&test) },
        { test in panEdgeSlideRules(&test) },
        { test in panSlidePlanRules(&test) },
        { test in coverDecisionRules(&test) },
        { test in revealControllerRules(&test) },
        { test in exitingColumnRevealRule(&test) },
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
        "a 60 Hz display link (16.6 ms) always writes"
    )
    test.check(
        !Animator.tickAllowed(now: 10.0, lastTickAt: 9.996),
        "the second fire of a 120 Hz pair is skipped"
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

func panEdgeSlideRules(_ test: inout SelfTest) {
    let viewport = Box(x: 8, y: 65, width: 2544, height: 1591)
    let staged = Box(x: 2560, y: 65, width: 843, height: 1591)
    let target = Box(x: 1709, y: 65, width: 843, height: 1591)
    let bounds = CGRect(x: 0, y: 0, width: viewport.width, height: viewport.height)
    let entry = TransitionEntry(id: 1, from: staged, to: target)
    var clock: Double = 1
    var live: [Box] = []
    var pictures: [Box] = []
    let animator = Animator(duration: 0.1, easing: .default(), now: { clock }) { _, frame, _ in
        live.append(frame)
        return true
    }
    animator.animate(
        entries: [Animator.Entry(entry), Animator.Entry(entry, draw: { pictures.append($0) })],
        kind: .glide, on: fixtureMonitor, timing: .spring
    )
    clock += 0.10
    animator.tick()
    let start = PanEdgeSlide.localFrame(staged, in: viewport).intersection(bounds)
    let middle = pictures.first.map { PanEdgeSlide.localFrame($0, in: viewport).intersection(bounds).width }
    test.check(start.isNull && middle.map { $0 > 0 && $0 < 843 } == true,
               "an edge image starts outside the display and slides through the clip")
    test.check(live == pictures && pictures.count == 1, "the edge image and real windows use the same spring tick")
    let neighbor = TransitionEntry(
        id: 2,
        from: Box(x: 1709, y: 65, width: 843, height: 1591),
        to: Box(x: 8, y: 65, width: 843, height: 1591)
    )
    let steps: [PanSlidePlan.Step] = [
        .init(id: neighbor.id, from: neighbor.from, to: neighbor.to, edge: .sliding),
        .init(id: entry.id, from: entry.from, to: entry.to, edge: .entering(.right)),
    ]
    let travel = PanEdgeSlide.travel(of: steps)
    let scene = PanEdgeSlide.sceneEntries(steps, travel: travel ?? 0)
    test.check(
        travel == -1701 && scene[1].from.x == 3410 && scene[1].to == target
            && scene[1].from.x - scene[0].from.x == scene[1].to.x - scene[0].to.x,
        "entering and visible columns share one displacement without changing their spacing"
    )
    let rounded: [PanSlidePlan.Step] = [
        .init(id: 2, from: target, to: Box(x: 859, y: 65, width: 843, height: 1591), edge: .sliding),
        .init(id: 3, from: Box(x: 859, y: 65, width: 843, height: 1591), to: neighbor.to, edge: .sliding),
    ]
    test.check(PanEdgeSlide.travel(of: rounded) != nil,
               "a one-column pan remains a shared slide when rounded distances differ by one point")
    animator.finishAllNow()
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
            test.check(plan.steps.allSatisfy { ($0.to.x - $0.from.x) * Double(direction) < 0 },
                  "safe-corner pan: entering and exiting windows follow visible motion (direction=\(direction), corner=\(corner.x))")
            let jump = TransitionPlan.glide(
                targets: [1: corner, 3: slot0], current: [1: slot0, 3: corner],
                area: area, screen: area, dockOnRight: false,
                panDirection: direction, isParked: parked
            )
            test.check(jump.steps.count == 2 && jump.steps.allSatisfy {
                ($0.to.x - $0.from.x) * Double(direction) < 0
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
            && enter.from == planRight.stages[3] && enter.to == slot1,
        "pan plan: entering column starts one travel beyond the right edge and slides in lockstep"
    )
    test.check(
        planRight.steps.first(where: { $0.id == 2 })?.from == slot1
            && planRight.steps.first(where: { $0.id == 2 })?.to == slot0,
        "pan plan: visible column interpolates between slots"
    )
    let exit = planRight.steps.first(where: { $0.id == 1 })
    test.check(
        exit?.to == Box(x: -499, y: 0, width: 500, height: 800) && exit?.from == slot0,
        "pan plan: exiting column glides to the LEFT edge strip, not the corner"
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
        planLeft.steps.first(where: { $0.id == 3 })?.to
            == Box(x: 999, y: 0, width: 500, height: 800),
        "pan plan: left pan exits the rightmost column through the right edge"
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
        planResume.steps.first(where: { $0.id == 1 })?.to == strip,
        "pan plan: a window already at the edge strip holds it until the settle parks"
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
            && resizeOnEntry.steps.first?.to == slot0,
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
    func plan(direction: Int, dockOnRight: Bool = false) -> PanSlidePlan {
        let forward = direction > 0
        return TransitionPlan.glide(
            targets: [1: forward ? cornerLeft : slot0, 2: forward ? slot0 : slot1, 3: forward ? slot1 : cornerRight],
            current: [1: forward ? slot0 : cornerLeft, 2: forward ? slot1 : slot0, 3: forward ? cornerRight : slot1],
            area: area, screen: area, dockOnRight: dockOnRight,
            panDirection: direction, isParked: parked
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
    var forwardPlan = plan(direction: 1)
    var backwardPlan = plan(direction: -1)
    let bothSides: Set<PanSlideSide> = [.left, .right]
    let forwardSettled = forwardPlan.settleEdges(targets: [1: cornerLeft, 2: slot0, 3: slot1], blocked: bothSides)
    let backwardSettled = backwardPlan.settleEdges(
        targets: [1: slot0, 2: slot1, 3: cornerRight], blocked: bothSides)
    test.check(
        forwardSettled == 2 && backwardSettled == 2,
        "pan symmetry: both pan directions settle the same number of edges"
    )
    test.check(
        forwardPlan.steps.count == 1 && backwardPlan.steps.count == 1
            && forwardPlan.steps.allSatisfy(isSliding),
        "pan symmetry: only the columns that stay on the screen animate"
    )
    test.check(
        forwardPlan.snaps.count == 1 && forwardPlan.arrivals.count == 1
            && backwardPlan.snaps.count == 1 && backwardPlan.arrivals.count == 1,
        "pan symmetry: the leaving column parks at once and the entering one lands before the glide"
    )
    test.check(
        forwardPlan.covers[3] == [2] && backwardPlan.covers[1] == [2],
        "pan symmetry: the entering column is revealed under the column that covers its slot"
    )

    var forwardRight = plan(direction: 1)
    let forwardRightSettled = forwardRight.settleEdges(
        targets: [1: cornerLeft, 2: slot0, 3: slot1], blocked: [.right])
    let rightExit = forwardRight.steps.first(where: { $0.id == 1 })
    test.check(
        forwardRightSettled == 1 && forwardRight.steps.count == 2
            && forwardRight.steps.first(where: { $0.id == 2 }).map(isSliding) == true
            && rightExit?.to == Box(x: -499, y: 0, width: 500, height: 800)
            && rightExit.flatMap(exitingSide) == .left,
        "a right neighbour keeps the sliding column and the left exit gliding"
    )
    test.check(
        forwardRight.arrivals[3] == slot1 && forwardRight.approaches[3] == slot1
            && forwardRight.covers[3] == [2] && forwardRight.snaps.isEmpty,
        "a right neighbour lands the entering column in its slot under the sliding column"
    )

    var backwardRight = plan(direction: -1)
    let backwardRightSettled = backwardRight.settleEdges(
        targets: [1: slot0, 2: slot1, 3: cornerRight], blocked: [.right])
    let leftEntry = backwardRight.steps.first(where: { $0.id == 1 })
    test.check(
        backwardRightSettled == 1 && backwardRight.steps.count == 2
            && leftEntry.flatMap(enteringSide) == .left
            && leftEntry?.from == Box(x: -500, y: 0, width: 500, height: 800),
        "a right neighbour still glides the column entering from the free left edge"
    )
    test.check(
        backwardRight.snaps[3] == cornerRight && backwardRight.arrivals.isEmpty,
        "a right neighbour lands the column leaving through the blocked edge at once"
    )

    var vacatedSlot = TransitionPlan.glide(
        targets: [1: cornerLeft, 3: slot1], current: [1: slot1, 3: cornerRight],
        area: area, screen: area, dockOnRight: false, panDirection: 1, isParked: parked
    )
    let vacatedSettled = vacatedSlot.settleEdges(
        targets: [1: cornerLeft, 3: slot1], blocked: [.right])
    test.check(
        vacatedSettled == 1 && vacatedSlot.steps.map(\.id) == [1]
            && vacatedSlot.steps.first.flatMap(exitingSide) == .left
            && vacatedSlot.arrivals[3] == slot1 && vacatedSlot.covers[3] == [1],
        "a column gliding out of the entering slot covers it, not only a sliding column"
    )

    var mirrorVacated = TransitionPlan.glide(
        targets: [2: cornerRight, 4: slot0], current: [2: slot0, 4: cornerLeft],
        area: area, screen: area, dockOnRight: false, panDirection: -1, isParked: parked
    )
    _ = mirrorVacated.settleEdges(targets: [2: cornerRight, 4: slot0], blocked: [.left])
    test.check(
        mirrorVacated.steps.first(where: { $0.id == 2 }).flatMap(exitingSide) == .right
            && mirrorVacated.arrivals[4] == slot0 && mirrorVacated.covers[4] == [2],
        "the mirrored edge reveals it the same way through the free right edge"
    )

    var snappedExit = TransitionPlan.glide(
        targets: [1: cornerLeft, 3: slot1], current: [1: slot1, 3: cornerRight],
        area: area, screen: area, dockOnRight: false, panDirection: 1, isParked: parked
    )
    _ = snappedExit.settleEdges(targets: [1: cornerLeft, 3: slot1], blocked: [.left, .right])
    test.check(
        snappedExit.snaps[1] == cornerLeft && snappedExit.arrivals[3] == slot1
            && snappedExit.covers[3]?.isEmpty == true,
        "a column that snaps out through a blocked edge never covers the entering one"
    )

    let wideParkedRight = Box(x: 999, y: cornerRight.y, width: 750, height: slot1.height)
    var wideEntering = TransitionPlan.glide(
        targets: [9: slot1], current: [9: wideParkedRight], area: area, screen: area,
        dockOnRight: false, panDirection: 1, isParked: parked
    )
    _ = wideEntering.settleEdges(targets: [9: slot1], blocked: [.right])
    test.check(
        wideEntering.approaches[9] == Box(x: 250, y: 0, width: 750, height: 800),
        "a parked 750 wide column lands at its parked size, anchored on the blocked edge"
    )

    let leftCornerEntry = TransitionPlan.glide(
        targets: [1: cornerLeft, 2: slot0, 3: slot1], current: [1: slot0, 2: slot1, 3: cornerLeft],
        area: area, screen: area, dockOnRight: false, panDirection: 1, isParked: parked
    )
    test.check(
        leftCornerEntry.steps.first(where: { $0.id == 3 }).flatMap(enteringSide) == .right
            && leftCornerEntry.stages[3] == Box(x: 1000, y: 0, width: 500, height: 800)
            && leftCornerEntry.steps.first(where: { $0.id == 1 }).flatMap(exitingSide) == .left,
        "the content direction, not the parking corner, decides the edge a window enters and leaves through"
    )

    var loneEntering = TransitionPlan.glide(
        targets: [3: slot1], current: [3: cornerRight], area: area, screen: area,
        dockOnRight: false, isParked: parked
    )
    _ = loneEntering.settleEdges(targets: [3: slot1], blocked: [.right])
    test.check(
        loneEntering.covers[3]?.isEmpty == true,
        "an entering column no sliding column covers is revealed without a raise"
    )
    let docked = plan(direction: 1, dockOnRight: true)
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

func revealControllerRules(_ test: inout SelfTest) {
    let monitor = FakePluginHost.fixtureMonitor
    let area = monitor.frame
    let slot0 = Box(x: 0, y: 0, width: 500, height: 800)
    let slot1 = Box(x: 500, y: 0, width: 500, height: 800)
    let cornerLeft = Box(x: -499, y: 799, width: 500, height: 800)
    let cornerRight = Box(x: 999, y: 799, width: 500, height: 800)
    let host = FakePluginHost()
    host.monitors = [monitor]
    host.decorations.parked = { frame in
        frame.y >= area.y + area.height - 30
            && (frame.x + frame.width <= area.x + 2 || frame.x >= area.x + area.width - 2)
    }
    for (id, frame) in [(WindowId(1), slot0), (WindowId(2), slot1), (WindowId(3), cornerRight)] {
        host.register(window: id, frame: frame)
    }
    host.holdsReveals = true
    let controller = TransitionController(host: host, duration: 0.5, easing: .default())
    controller.publish(
        TransitionPublication(
            monitor: monitor,
            targets: [1: cornerLeft, 2: slot0, 3: slot1],
            snap: [],
            direction: 1,
            area: area,
            dockOnRight: false,
            otherMonitors: [Box(x: 1000, y: 0, width: 1000, height: 800)],
            settled: { _ in }
        ))
    test.check(
        host.reveals.count == 1 && host.reveals.first?.id == 3
            && host.reveals.first?.covers == [2] && host.reveals.first?.target == slot1,
        "a blocked right edge hands the entering column to the reveal, under the column covering it"
    )
    test.check(
        !controller.inFlight(on: monitor.id),
        "the glide waits for the reveal to drain"
    )
    host.heldReveal?()
    test.check(
        controller.inFlight(on: monitor.id),
        "the glide starts once the reveal drains"
    )
    controller.cancel(on: nil, except: [])
    controller.publish(
        TransitionPublication(
            monitor: monitor,
            targets: [1: cornerLeft, 2: slot0, 3: slot1],
            snap: [],
            direction: 1,
            area: area,
            dockOnRight: false,
            otherMonitors: [Box(x: 1000, y: 0, width: 1000, height: 800)],
            settled: { _ in }
        ))
    let waiting = host.heldReveal
    controller.cancel(on: monitor.id, except: [])
    waiting?()
    test.check(
        !controller.inFlight(on: monitor.id),
        "a glide cancelled while its reveal waits never starts"
    )
}

func exitingColumnRevealRule(_ test: inout SelfTest) {
    let monitor = FakePluginHost.fixtureMonitor
    let area = monitor.frame
    let slot1 = Box(x: 500, y: 0, width: 500, height: 800)
    let cornerLeft = Box(x: -499, y: 799, width: 500, height: 800)
    let cornerRight = Box(x: 999, y: 799, width: 500, height: 800)
    let host = FakePluginHost()
    host.monitors = [monitor]
    host.decorations.parked = { frame in
        frame.y >= area.y + area.height - 30
            && (frame.x + frame.width <= area.x + 2 || frame.x >= area.x + area.width - 2)
    }
    for (id, frame) in [(WindowId(1), slot1), (WindowId(3), cornerRight)] {
        host.register(window: id, frame: frame)
    }
    let controller = TransitionController(host: host, duration: 0.5, easing: .default())
    controller.publish(
        TransitionPublication(
            monitor: monitor,
            targets: [1: cornerLeft, 3: slot1],
            snap: [],
            direction: 1,
            area: area,
            dockOnRight: false,
            otherMonitors: [Box(x: 1000, y: 0, width: 1000, height: 800)],
            settled: { _ in }
        ))
    test.check(
        host.reveals.count == 1 && host.reveals.first?.id == 3
            && host.reveals.first?.covers == [1] && host.reveals.first?.target == slot1,
        "a blocked right edge reveals the entering column under the column gliding out of its slot"
    )
    test.check(
        controller.inFlight(on: monitor.id),
        "the glide runs once the exiting column has been raised over the entering one"
    )
    controller.cancel(on: nil, except: [])
}

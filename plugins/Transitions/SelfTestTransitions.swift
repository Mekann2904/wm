import Foundation
import WmCore
import WmSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in animatorTickRules(&test) },
        { test in animatorSupersedeRules(&test) },
        { test in panSlidePlanRules(&test) },
        { test in neighbourEdgeGlideRules(&test) },
        { test in slideCacheEligibility(&test) },
    ]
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
        planRight.stages[3] == Box(x: 999, y: 0, width: 500, height: 800)
            && enter.from == planRight.stages[3] && enter.to == slot1,
        "pan plan: entering column stages at the right edge and slides in"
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
        planLeft.stages[1] == Box(x: -499, y: 0, width: 500, height: 800),
        "pan plan: left pan stages the entering column at the left edge"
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
        planMixed.stages[5] == Box(x: -499, y: 0, width: 500, height: 800)
            && planMixed.stages[6] == Box(x: 999, y: 0, width: 500, height: 800),
        "pan plan: mixed-affinity entrances stage on their own corner's side"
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
        planDockClosed.stages[6] == Box(x: 999, y: 0, width: 500, height: 800),
        "pan plan: dock closed, an entering column stages at the MONITOR edge, not the tiling-area edge"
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
        planDockLeft.stages[5] == Box(x: -499, y: 0, width: 500, height: 800)
            && !planDockLeft.steps.isEmpty,
        "pan plan: dock open, LEFT-affinity traffic keeps its edge sweep"
    )

    test.check(
        TransitionPlan.glide(targets: [9: slot0], current: [:], area: area, screen: area, dockOnRight: false, isParked: parked)
            .snaps == [9: slot0],
        "pan plan: a window without a current frame snaps to its target"
    )
}

func neighbourEdgeGlideRules(_ test: inout SelfTest) {
    let area = Box(x: 0, y: 0, width: 1000, height: 800)
    let screen = area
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
    let belowSlot0 = Box(x: 0, y: 799, width: 500, height: 800)
    let aboveSlot0 = Box(x: 0, y: -799, width: 500, height: 800)
    let rightStrip = Box(x: 999, y: 0, width: 500, height: 800)
    let leftStrip = Box(x: -499, y: 0, width: 500, height: 800)

    let planLeft = TransitionPlan.glide(
        targets: [1: cornerLeft, 2: slot0, 3: slot1],
        current: [1: slot0, 2: slot1, 3: cornerRight],
        area: area, screen: screen, dockOnRight: false,
        panDirection: 1, otherMonitors: [left], isParked: parked
    )
    test.check(
        planLeft.steps.first(where: { $0.id == 1 })?.from == slot0
            && planLeft.steps.first(where: { $0.id == 1 })?.to == belowSlot0
            && belowSlot0.x == slot0.x && belowSlot0.y == screen.y + screen.height - 1,
        "neighbour edge: pan +1 with a monitor on the left, the exiting column drops below its own slot instead of the left strip"
    )
    test.check(
        planLeft.stages[3] == rightStrip
            && planLeft.steps.first(where: { $0.id == 3 })?.from == rightStrip,
        "neighbour edge: pan +1 with a monitor on the left, the entering column still stages at the right strip"
    )
    test.check(planLeft.snaps.isEmpty && planLeft.steps.count == 3, "neighbour edge: below is free, so nothing snaps")

    let planBelow = TransitionPlan.glide(
        targets: [1: cornerLeft, 2: slot0, 3: slot1],
        current: [1: slot0, 2: slot1, 3: cornerRight],
        area: area, screen: screen, dockOnRight: false,
        panDirection: 1, otherMonitors: [left, below], isParked: parked
    )
    test.check(
        planBelow.steps.first(where: { $0.id == 1 })?.to == aboveSlot0,
        "neighbour edge: with monitors on the left and below, the exiting column approaches from above"
    )
    test.check(
        planBelow.stages[3] == rightStrip,
        "neighbour edge: the right strip still serves the entering column"
    )

    let planBoxed = TransitionPlan.glide(
        targets: [1: cornerLeft, 2: slot0, 3: slot1],
        current: [1: slot0, 2: slot1, 3: cornerRight],
        area: area, screen: screen, dockOnRight: false,
        panDirection: 1, otherMonitors: [left, below, right, above], isParked: parked
    )
    test.check(
        planBoxed.snaps == [1: cornerLeft, 3: slot1] && planBoxed.stages.isEmpty && planBoxed.steps.map(\.id) == [2],
        "neighbour edge: monitors on all four sides, the exiting and the entering column snap and only the slide glides"
    )

    let planRight = TransitionPlan.glide(
        targets: [1: slot0, 2: slot1, 3: cornerRight],
        current: [1: cornerLeft, 2: slot0, 3: slot1],
        area: area, screen: screen, dockOnRight: false,
        panDirection: -1, otherMonitors: [right], isParked: parked
    )
    test.check(
        planRight.steps.first(where: { $0.id == 3 })?.from == slot1
            && planRight.steps.first(where: { $0.id == 3 })?.to == Box(x: 500, y: 799, width: 500, height: 800),
        "neighbour edge: pan -1 with a monitor on the right, the exiting column drops below its own slot instead of the right strip"
    )
    test.check(
        planRight.stages[1] == leftStrip,
        "neighbour edge: pan -1 with a monitor on the right, the entering column still stages at the left strip"
    )

    let planEnterBelow = TransitionPlan.glide(
        targets: [1: slot0, 2: slot1, 3: cornerRight],
        current: [1: cornerLeft, 2: slot0, 3: slot1],
        area: area, screen: screen, dockOnRight: false,
        panDirection: -1, otherMonitors: [left], isParked: parked
    )
    test.check(
        planEnterBelow.stages[1] == belowSlot0
            && planEnterBelow.steps.first(where: { $0.id == 1 })?.from == belowSlot0
            && planEnterBelow.steps.first(where: { $0.id == 1 })?.to == slot0,
        "neighbour edge: pan -1 with a monitor on the left, the entering column stages below its target and rises in"
    )
    test.check(
        planEnterBelow.steps.first(where: { $0.id == 3 })?.to == rightStrip,
        "neighbour edge: the right strip still serves the exiting column"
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

@testable import Transitions
import CoreGraphics
import Foundation
import WmCore
import WmSelfTests
@preconcurrency import ScreenCaptureKit

extension Feature: PluginSelfTests {
    public static let benches: [PluginBench] = [
        PluginBench("--bench-slide-content", BenchSlideContent.run),
        PluginBench("--bench-slide-ask", BenchSlideAsk.run)
    ]

    public static let selfTests: [SelfTestSuite] = [
        { test in animatorTickRules(&test) },
        { test in animatorSupersedeRules(&test) },
        { test in panSpringTiming(&test) },
        { test in panSlidePlanRules(&test) },
        { test in edgeLimitRules(&test) },
        { test in sharedEdgeGlideRules(&test) },
        { test in windowsMoveRules(&test) },
        { test in landingRules(&test) },
        { test in freeEdgeStagingRule(&test) },
        { test in openingTravelRules(&test) },
        { test in pageMotionRules(&test) },
        { test in motionEdgeRules(&test) },
        { test in newcomerStartRules(&test) },
        { test in recordedMotionRules(&test) },
        { test in sharedEdgeRules(&test) },
        { test in sharedEdgeCoverRevealRules(&test) },
        { test in slideCacheEligibility(&test) },
        { test in slideSnapshotOrder(&test) },
        { test in deadlineRaceRules(&test) },
        { test in slideProxyRules(&test) },
        { test in slideCropEdgeRules(&test) },
        { test in slideSnapshotCacheOrder(&test) },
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

/// A transition operation for the fixture host: it asks the host for its frames, as the
/// kernel's operation asks the engine, and stays live until the test ends it.
private final class FixtureOperation: TransitionOperation {
    private static var nextID: UInt64 = 1
    let id: UInt64
    let monitor: MonitorId
    var isLive = true
    private weak var host: FakePluginHost?

    init(_ host: FakePluginHost) {
        self.host = host
        id = FixtureOperation.nextID
        FixtureOperation.nextID += 1
        monitor = FakePluginHost.fixtureMonitor.id
    }

    func applyFrame(_ window: WindowId, _ frame: Box, forceSize: Bool) {
        guard isLive else { return }
        host?.applyFrame(window, frame, on: monitor, forceSize: forceSize)
    }

    func dispatchFrame(_ window: WindowId, _ frame: Box, forceSize: Bool) -> Bool {
        guard isLive else { return false }
        return host?.dispatchFrame(window, frame, on: monitor, forceSize: forceSize) ?? false
    }

    func raise(_ windows: [WindowId]) {
        guard isLive else { return }
        host?.raise(windows)
    }
}

private final class Applied {
    var frames: [(WindowId, Box)] = []
}

private func fixtureAnimator(
    _ applied: Applied, now: @escaping () -> CFAbsoluteTime = CFAbsoluteTimeGetCurrent
) -> Animator {
    Animator(duration: 0.5, easing: BezierCurve.default(), now: now) { entry, frame, _ in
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
    let sizeOnly = fixtureEntry(
        8,
        from: Box(x: 0, y: 0, width: 500, height: 800),
        to: Box(x: 0, y: 0, width: 250, height: 800)
    )
    test.check(
        sizeOnly.travel == 250
            && !Animator.Spring.settled(progress: 0, velocity: 0, travel: sizeOnly.travel),
        "a size-only resize has non-zero spring travel so column 0 glides instead of snapping"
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
    SelfTest.drainMainQueue()
    test.check(settled == [true], "a motion cut short settles as cancelled, got \(settled)")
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
    SelfTest.drainMainQueue()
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
        planRight.stages[3] == Box(x: 999, y: 0, width: 500, height: 800)
            && enter.from == Box(x: 1000, y: 0, width: 500, height: 800) && enter.glideTo == slot1
            && enter.limit == .waits(atX: 999, refitAt: 750)
            && enter.written(Box(x: 1300, y: 0, width: 500, height: 800)) == planRight.stages[3],
        "pan plan: entering column waits with one pixel showing for the camera, then slides in lockstep"
    )
    test.check(
        planRight.steps.first(where: { $0.id == 2 })?.from == slot1
            && planRight.steps.first(where: { $0.id == 2 })?.glideTo == slot0,
        "pan plan: visible column interpolates between slots"
    )
    let exit = planRight.steps.first(where: { $0.id == 1 })
    test.check(
        exit?.glideTo == Box(x: -500, y: 0, width: 500, height: 800) && exit?.from == slot0
            && exit?.limit == .lands(cornerLeft, hiddenAtX: 1),
        "pan plan: the exiting column glides the content's distance and lands once one pixel of it shows"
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
        "pan plan: left pan waits the entering column one pixel outside the left edge"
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
        planMixed.stages[5] == Box(x: -499, y: 0, width: 500, height: 800)
            && planMixed.stages[6] == Box(x: 999, y: 0, width: 500, height: 800),
        "pan plan: without visible motion, entrances wait one pixel outside their own corner's edge"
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
        "pan plan: dock closed, an entering column waits outside the MONITOR edge, not the tiling-area edge"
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
        "pan plan: dock open, LEFT-affinity traffic keeps its glide from beyond the edge"
    )

    let wideParked = Box(x: -749, y: cornerLeft.y, width: 750, height: slot0.height)
    let resizeOnEntry = TransitionPlan.glide(
        targets: [9: slot0], current: [9: wideParked], area: area, screen: screen,
        dockOnRight: false, isParked: parked
    )
    let wideStrip = Box(x: -749, y: slot0.y, width: 750, height: slot0.height)
    test.check(
        resizeOnEntry.stages[9] == wideStrip
            && resizeOnEntry.steps.first?.from == Box(x: -1000, y: slot0.y, width: 750, height: slot0.height)
            && resizeOnEntry.steps.first?.glideTo == slot0,
        "glide: an entering window waits one pixel outside at its original size and resizes during the glide"
    )

    test.check(
        TransitionPlan.glide(targets: [9: slot0], current: [:], area: area, screen: area, dockOnRight: false, isParked: parked)
            .snaps == [9: slot0],
        "pan plan: a window without a current frame snaps to its target"
    )
}

func edgeLimitRules(_ test: inout SelfTest) {
    let area = Box(x: 0, y: 0, width: 1000, height: 800)
    let parked: (Box) -> Bool = { frame in
        frame.y >= area.y + area.height - 30
            && (frame.x + frame.width <= area.x + 2 || frame.x >= area.x + area.width - 2)
    }
    let slot0 = Box(x: 0, y: 0, width: 500, height: 800)
    let slot1 = Box(x: 500, y: 0, width: 500, height: 800)
    let cornerLeft = Box(x: -499, y: 799, width: 500, height: 800)
    let cornerRight = Box(x: 999, y: 799, width: 500, height: 800)
    func plan(direction: Int, dockOnRight: Bool = false) -> PanSlidePlan {
        let forward = direction > 0
        return TransitionPlan.glide(
            targets: [1: forward ? cornerLeft : slot0, 2: forward ? slot0 : slot1, 3: forward ? slot1 : cornerRight],
            current: [1: forward ? slot0 : cornerLeft, 2: forward ? slot1 : slot0, 3: forward ? cornerRight : slot1],
            area: area, screen: area, dockOnRight: dockOnRight,
            panDirection: direction, isParked: parked
        )
    }
    let forwardPlan = plan(direction: 1)
    let backwardPlan = plan(direction: -1)
    test.check(
        forwardPlan.steps.count == 3 && backwardPlan.steps.count == 3 && forwardPlan.snaps.isEmpty
            && backwardPlan.snaps.isEmpty && forwardPlan.stages.count == 1 && backwardPlan.stages.count == 1,
        "pan symmetry: every column glides, the entering one from its stage"
    )
    test.check(
        forwardPlan.steps.compactMap(exitingSide) == [.left] && backwardPlan.steps.compactMap(exitingSide) == [.right]
            && forwardPlan.steps.compactMap(enteringSide) == [.right] && backwardPlan.steps.compactMap(enteringSide) == [.left],
        "pan symmetry: each direction leaves through one shared edge and enters through the other"
    )
    let waiting = forwardPlan.steps.first { $0.id == 3 }
    let onePixel = Box(x: 999, y: 0, width: 500, height: 800)
    test.check(
        waiting?.limit == .waits(atX: 999, refitAt: 750) && waiting?.from == Box(x: 1000, y: 0, width: 500, height: 800)
            && waiting?.glideTo == slot1 && forwardPlan.stages[3] == onePixel,
        "the entering column is staged with one pixel showing, the last frame the window server leaves alone on any edge"
    )
    test.check(
        waiting?.written(Box(x: 1200, y: 0, width: 500, height: 800)) == onePixel
            && waiting?.written(Box(x: 300, y: 0, width: 500, height: 800)) == Box(x: 300, y: 0, width: 500, height: 800),
        "an entering column stays at the edge until the camera reaches it, then follows the camera"
    )
    test.check(
        waiting?.needsSize(Box(x: 750, y: 0, width: 500, height: 800)) == false
            && waiting?.needsSize(Box(x: 749, y: 0, width: 500, height: 800)) == true,
        "AppKit fits a window to the neighbour display while more than half of it lies there: the size is written again once most of the column is back"
    )
    let leftExit = forwardPlan.steps.first { $0.id == 1 }
    test.check(
        leftExit?.limit == .lands(cornerLeft, hiddenAtX: 1) && leftExit?.landing == cornerLeft
            && leftExit?.glideTo == Box(x: -500, y: 0, width: 500, height: 800),
        "a column leaving through a shared edge lands at its park, not at the camera's end"
    )
    test.check(
        leftExit?.written(Box(x: -498, y: 0, width: 500, height: 800)) != nil
            && leftExit?.written(Box(x: -499, y: 0, width: 500, height: 800)) == nil,
        "the leaving column is hidden once one pixel of it shows"
    )
    let rightExitPlan = plan(direction: -1)
    let rightExit = rightExitPlan.steps.first { $0.id == 3 }
    test.check(
        rightExit?.limit == .lands(cornerRight, hiddenAtX: 999)
            && rightExit?.written(Box(x: 998, y: 0, width: 500, height: 800)) != nil
            && rightExit?.written(Box(x: 999, y: 0, width: 500, height: 800)) == nil,
        "the last frame stays this side of the edge"
    )
    test.check(
        rightExit?.needsSize(cornerRight) == false && rightExit?.parks == true
            && forwardPlan.steps.first { $0.id == 2 }?.needsSize(slot0) == false && forwardPlan.steps.first { $0.id == 2 }?.parks == false,
        "a leaving column parks, where its size is written again; a sliding one never needs it"
    )
    func staysInside(_ plan: PanSlidePlan) -> Bool {
        plan.steps.allSatisfy { step in
            stride(from: step.from.x, through: step.glideTo.x, by: (step.glideTo.x - step.from.x).sign == .minus ? -50 : 50)
                .map { step.written(Box(x: $0, y: step.from.y, width: step.from.width, height: step.from.height)) }
                .compactMap { $0 }
                .allSatisfy { $0.x + $0.width >= area.x + 1 && $0.x <= area.x + area.width - 1 }
        }
    }
    test.check(
        staysInside(forwardPlan) && staysInside(backwardPlan) && staysInside(rightExitPlan),
        "no frame a glide writes reaches into a neighbour display, whatever the camera does"
    )
    let forwardRight = plan(direction: 1)
    test.check(
        forwardRight.steps.first { $0.id == 2 }.map(isSliding) == true
            && forwardRight.steps.first { $0.id == 1 }?.limit == .lands(cornerLeft, hiddenAtX: 1)
            && forwardRight.steps.first { $0.id == 1 }?.glideTo == Box(x: -500, y: 0, width: 500, height: 800),
        "a right neighbour leaves the forward pan's free left exit alone"
    )
    let vacatedSlot = TransitionPlan.glide(
        targets: [1: cornerLeft, 3: slot1], current: [1: slot1, 3: cornerRight],
        area: area, screen: area, dockOnRight: false, panDirection: 1, isParked: parked
    )
    test.check(
        vacatedSlot.steps.count == 2 && vacatedSlot.steps.first { $0.id == 1 }.flatMap(exitingSide) == .left
            && vacatedSlot.steps.first { $0.id == 3 }.flatMap(enteringSide) == .right,
        "a column gliding out of the entering slot leaves through the edge it came in by"
    )

    let docked = plan(direction: 1, dockOnRight: true)
    test.check(
        docked.snaps.count == 1 && docked.steps.count == 2
            && docked.steps.filter(isExiting).count == 1,
        "pan symmetry: the column entering behind the dock lands without animating"
    )
}

/// The crop of a window from the display's capture: a window that ends within a pixel of the
/// display's edge is cropped (the integral rounding asked for a pixel the image has not), and one
/// that hangs off the display by more than that is left for its own capture.
func slideCropEdgeRules(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 77, workArea: Box(x: 1000, y: 0, width: 100, height: 100),
        frame: Box(x: 1000, y: 0, width: 100, height: 100))
    let context = CGContext(
        data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 0.4, green: 0.6, blue: 0.2, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
    let image = context.makeImage()!
    func entry(_ id: WindowId, _ frame: Box) -> TransitionEntry {
        TransitionEntry(id: id, from: frame, to: frame)
    }
    let inside = entry(880_101, Box(x: 1010, y: 10, width: 40, height: 40))
    let withinAPixel = entry(880_102, Box(x: 1050.6, y: 10, width: 49.5, height: 40))
    let offTheEdge = entry(880_103, Box(x: 1080, y: 10, width: 40, height: 40))
    let cropped = WorkspaceSlide.captureFromDisplay(
        [inside, withinAPixel, offTheEdge], monitor: monitor, image: image)
    test.check(
        cropped.map { $0.0.id } == [880_101, 880_102] && cropped.last?.1.width == 50,
        "a window that ends within a pixel of the display's edge is cropped from the display, and one that hangs off by more is left for its own capture (cropped \(cropped.map { $0.0.id }), width \(cropped.last?.1.width ?? 0))"
    )
    if let firstCrop = cropped.first?.1 {
        test.check(
            firstCrop.width == 40 && firstCrop.height == 40
                && firstCrop.bytesPerRow < image.bytesPerRow,
            "a cropped slide snapshot is detached from the full-display backing store (bytesPerRow \(firstCrop.bytesPerRow) vs \(image.bytesPerRow))"
        )
    }
}

/// The snapshot cache keeps what was stored or read longest ago first: a snapshot stored again
/// is the newest, where it stayed the oldest and was the first to go.
func slideSnapshotCacheOrder(_ test: inout SelfTest) {
    let savedCap = WorkspaceSlide.snapshotByteCap
    defer {
        WorkspaceSlide.snapshotByteCap = 0
        WorkspaceSlide.storeSnapshot(id: WindowId(880_999), size: nil, image: image(2))
        WorkspaceSlide.snapshotByteCap = savedCap
    }
    func image(_ side: Int) -> CGImage {
        CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!.makeImage()!
    }
    let a = WindowId(880_201), b = WindowId(880_202), c = WindowId(880_203)
    let size = CGSize(width: 4, height: 4)
    WorkspaceSlide.snapshotByteCap = 2 * image(4).bytesPerRow * 4
    WorkspaceSlide.storeSnapshot(id: a, size: size, image: image(4))
    WorkspaceSlide.storeSnapshot(id: b, size: size, image: image(4))
    WorkspaceSlide.storeSnapshot(id: a, size: size, image: image(4))
    WorkspaceSlide.storeSnapshot(id: c, size: size, image: image(4))
    test.check(
        WorkspaceSlide.cachedSnapshot(for: a, current: size) != nil
            && WorkspaceSlide.cachedSnapshot(for: b, current: size) == nil,
        "the snapshot stored again is the newest: the one before it goes first (a kept \(WorkspaceSlide.cachedSnapshot(for: a, current: size) != nil), b kept \(WorkspaceSlide.cachedSnapshot(for: b, current: size) != nil))"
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
    test.check(
        WorkspaceSlide.readsDisplayFirst(entry: onScreen, viewport: viewport)
            && !WorkspaceSlide.readsDisplayFirst(entry: offScreen, viewport: viewport)
            && !WorkspaceSlide.readsDisplayFirst(entry: onScreen, viewport: nil),
        "an on-screen window is cropped from the display's capture, which leaves this process's overlays out"
    )
    let crop = WorkspaceSlide.croppedSize(onScreen)
    test.check(crop.width == 400 && crop.height == 600, "a crop is kept at the frame it cut, not at the list's frame of the window")
    let picture = WorkspaceSlide.capturedSize(pixelsWide: 800, pixelsHigh: 1200, scale: 2)
    test.check(picture.width == 400 && picture.height == 600, "a capture is kept at the size its picture shows, in points")
}

/// The cover stacks its pictures in the order the snapshots come back in, and a float must lie
/// over the tiles it covers, as it does on screen.
private func slideSnapshotOrder(_ test: inout SelfTest) {
    let tile = TransitionEntry(id: 7, from: Box(x: 0, y: 0, width: 400, height: 600), to: Box())
    let float = TransitionEntry(id: 8, from: Box(x: 100, y: 100, width: 200, height: 200), to: Box())
    func image(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return context.makeImage()!
    }
    let wide = image(width: 2, height: 2)
    let narrow = image(width: 1, height: 1)
    // The float came from the cache first; the tile was captured last.
    let ordered = WorkspaceSlide.snapshotsInEntryOrder(images: [float.id: narrow, tile.id: wide], entries: [tile, float])
    test.check(ordered.map(\.0.id) == [tile.id, float.id] && ordered.map(\.1.width) == [2, 1],
        "the snapshots are stacked in the entries' order, not in the order the captures landed")
    test.check(WorkspaceSlide.snapshotsInEntryOrder(images: [float.id: narrow], entries: [tile, float]).map(\.0.id)
        == [float.id],
        "an entry without a picture takes no place in the stack")
}

private func sharedEdgeFixture() -> (host: FakePluginHost, controller: TransitionController) {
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
    let controller = TransitionController(host: host, duration: 0.5, easing: .default(), windowsMove: true)
    return (host, controller)
}

func sharedEdgeGlideRules(_ test: inout SelfTest) {
    let monitor = FakePluginHost.fixtureMonitor
    let slot0 = Box(x: 0, y: 0, width: 500, height: 800)
    let slot1 = Box(x: 500, y: 0, width: 500, height: 800)
    let cornerLeft = Box(x: -499, y: 799, width: 500, height: 800)
    let cornerRight = Box(x: 999, y: 799, width: 500, height: 800)
    let (host, controller) = sharedEdgeFixture()
    func publish(_ targets: [WindowId: Box], direction: Int) {
        controller.publish(
            TransitionPublication(
                operation: FixtureOperation(host),
                monitor: monitor, targets: targets, snap: [], direction: direction, area: monitor.frame,
                dockOnRight: false, settled: { _ in }))
    }
    host.focusedWindowID = 3
    publish([1: cornerRight, 2: slot1, 3: slot0], direction: -1)
    test.check(
        controller.inFlight(on: monitor.id) && !host.appliedFrames.contains { $0.id == 1 },
        "a column leaving through the edge glides at once: nothing applied yet"
    )
    controller.cancel(on: nil, except: [])
    test.check(
        host.appliedFrames.last { $0.id == 1 }?.frame == cornerRight && !controller.inFlight(on: monitor.id),
        "cut short, the leaving column lands at its park"
    )

    for (id, frame) in [(WindowId(1), slot0), (WindowId(2), slot1), (WindowId(3), cornerRight)] {
        host.register(window: id, frame: frame)
    }
    let appliedBefore = host.appliedFrames.count
    publish([1: cornerLeft, 2: slot0, 3: slot1], direction: 1)
    test.check(
        controller.inFlight(on: monitor.id)
            && host.dispatchedFrames.contains { $0.id == 3 && $0.frame == Box(x: 999, y: 0, width: 500, height: 800) && !$0.forceSize }
            && !host.appliedFrames[appliedBefore...].contains { $0.id == 3 },
        "an entering column is staged with one pixel showing and glides at once"
    )
    controller.cancel(on: nil, except: [])
}

func windowsMoveRules(_ test: inout SelfTest) {
    let monitor = FakePluginHost.fixtureMonitor
    let host = FakePluginHost()
    host.monitors = [monitor]
    let slot0 = Box(x: 0, y: 0, width: 500, height: 800)
    let slot1 = Box(x: 500, y: 0, width: 500, height: 800)
    let slot2 = Box(x: 1000, y: 0, width: 500, height: 800)
    host.register(window: WindowId(1), frame: slot0)
    host.register(window: WindowId(2), frame: slot1)
    let controller = TransitionController(host: host, duration: 0.5, easing: .default(), windowsMove: false)
    test.check(
        controller.glidesInstant && !controller.slidesInstant,
        "windows-move off lands the glides at once and keeps the switch's duration"
    )
    var settled: [Bool] = []
    controller.publish(
        TransitionPublication(
            operation: FixtureOperation(host),
            monitor: monitor, targets: [WindowId(1): slot1, WindowId(2): slot2], snap: [], direction: 1,
            area: monitor.frame, dockOnRight: false, settled: { settled.append($0) }))
    test.check(
        Set(host.appliedFrames.map(\.id)) == [WindowId(1), WindowId(2)]
            && host.appliedFrames.allSatisfy { $0.frame == ($0.id == WindowId(1) ? slot1 : slot2) }
            && !controller.inFlight(on: monitor.id),
        "a publication with windows-move off lands every target at once"
    )
    SelfTest.drainMainQueue()
    test.check(settled == [false], "the landed publication settles as committed")

    controller.slide(
        [TransitionEntry(id: WindowId(1), from: slot0, to: slot1)], operation: FixtureOperation(host)
    ) { _ in }
    test.check(controller.inFlight(on: monitor.id), "a switch still moves with windows-move off")
    controller.cancel(on: nil, except: [])

    controller.reload(duration: 0.5, easing: .default(), windowsMove: true)
    test.check(!controller.glidesInstant && !controller.slidesInstant, "reload reads windows-move again")
}

func landingRules(_ test: inout SelfTest) {
    let applied = Applied()
    var now: CFAbsoluteTime = 100
    let animator = fixtureAnimator(applied, now: { now })
    let park = Box(x: -499, y: 799, width: 500, height: 800)
    let step = PanSlidePlan.Step(
        id: 1, from: Box(x: 500, y: 0, width: 500, height: 800),
        to: Box(x: 1500, y: 0, width: 500, height: 800), edge: .exiting(.right),
        limit: .lands(park, hiddenAtX: 999))
    animator.animate(entries: [Animator.Entry(step)], kind: .glide, on: fixtureMonitor)
    now += 0.3
    animator.lastTickAt = 0
    animator.tick()
    test.check(
        applied.frames.last?.0 == 1 && applied.frames.last?.1 == park && animator.inFlight(on: fixtureMonitor)
            && applied.frames.count == 1,
        "a leaving column lands at its park from the first frame that would hide it, never past the display's edge"
    )
    now += 0.3
    animator.lastTickAt = 0
    animator.tick()
    test.check(
        !animator.inFlight(on: fixtureMonitor) && applied.frames.count == 1,
        "a landed column is written once; later ticks leave it alone"
    )
    animator.finishAllNow()
    SelfTest.drainMainQueue()

    let waiting = Applied()
    let waitingAnimator = fixtureAnimator(waiting)
    let enter = PanSlidePlan.Step(
        id: 3, from: Box(x: 1400, y: 0, width: 500, height: 800), to: Box(x: 500, y: 0, width: 500, height: 800),
        edge: .entering(.right), limit: .waits(atX: 999, refitAt: 750))
    waitingAnimator.animate(entries: [Animator.Entry(enter)], kind: .glide, on: fixtureMonitor)
    waitingAnimator.lastTickAt = 0
    waitingAnimator.tick()
    test.check(
        waiting.frames.last?.1 == Box(x: 999, y: 0, width: 500, height: 800),
        "an entering column writes its wait frame, not the camera's first frame"
    )
    waitingAnimator.finishAllNow()
    test.check(
        !waitingAnimator.isTickerRunning,
        "finishAllNow stops the animator ticker immediately instead of waiting for another display-link tick"
    )
    SelfTest.drainMainQueue()
}

func freeEdgeStagingRule(_ test: inout SelfTest) {
    let monitor = FakePluginHost.fixtureMonitor
    let area = monitor.frame
    let slot1 = Box(x: 500, y: 0, width: 500, height: 800)
    let cornerRight = Box(x: 999, y: 799, width: 500, height: 800)
    let stage = Box(x: 999, y: 0, width: 500, height: 800)
    let host = FakePluginHost()
    host.monitors = [monitor]
    host.decorations.parked = { frame in
        frame.y >= area.y + area.height - 30
            && (frame.x + frame.width <= area.x + 2 || frame.x >= area.x + area.width - 2)
    }
    for (id, frame) in [(WindowId(3), cornerRight)] {
        host.register(window: id, frame: frame)
    }
    let controller = TransitionController(host: host, duration: 0.5, easing: .default(), windowsMove: true)
    controller.publish(
        TransitionPublication(
            operation: FixtureOperation(host),
            monitor: monitor,
            targets: [3: slot1],
            snap: [],
            direction: 1,
            area: area,
            dockOnRight: false,
            settled: { _ in }
        ))
    test.check(
        controller.inFlight(on: monitor.id)
            && host.dispatchedFrames.contains { $0.id == 3 && $0.frame == stage }
            && host.appliedFrames.isEmpty,
        "an entering column waits with one pixel showing at a free edge too, unread"
    )
    controller.cancel(on: nil, except: [])
}

func openingTravelRules(_ test: inout SelfTest) {
    let area = Box(x: 0, y: 0, width: 1000, height: 800)
    let parked: (Box) -> Bool = { frame in
        frame.y >= area.y + area.height - 30
            && (frame.x + frame.width <= area.x + 2 || frame.x >= area.x + area.width - 2)
    }
    let slot0 = Box(x: 0, y: 0, width: 500, height: 800)
    let slot1 = Box(x: 500, y: 0, width: 500, height: 800)
    let cornerLeft = Box(x: -499, y: 799, width: 500, height: 800)
    let opened = Box(x: 200, y: 100, width: 600, height: 700)
    // A window opens at the end of a full row: the first column leaves and the second takes its slot.
    // The leaving column travels as far as the content does (500), whatever the newcomer's own travel
    // (300) and whatever order the plan visits the windows. Each family is a fresh set of ids.
    for family in 0..<24 {
        let base = WindowId(1_000 + family * 10)
        let (leaving, staying, newcomer) = (base + 1, base + 2, base + 3)
        let plan = TransitionPlan.glide(
            targets: [leaving: cornerLeft, staying: slot0, newcomer: slot1],
            current: [leaving: slot0, staying: slot1, newcomer: opened],
            opening: [newcomer],
            area: area, screen: area, dockOnRight: false, panDirection: 1, isParked: parked
        )
        test.check(
            plan.steps.first { $0.id == leaving }?.glideTo == Box(x: -500, y: 0, width: 500, height: 800),
            "a column leaving for a new window travels the content's distance, not the newcomer's (family \(family))"
        )
        test.check(
            plan.steps.first { $0.id == newcomer }?.from == opened,
            "the new window glides from where its app opened it (family \(family))"
        )
    }
}

private func recordedFixture() -> (
    area: Box, screen: Box, parked: (Box) -> Bool, box: (Double) -> Box, park: () -> Box
) {
    let screen = Box(x: 0, y: 0, width: 2_560, height: 1_663)
    let area = Box(x: 8, y: 65, width: 2_544, height: 1_591)
    let parked: (Box) -> Bool = { frame in
        frame.y >= screen.height - 40
            && (frame.x + frame.width <= area.x + 2 || frame.x >= area.x + area.width - 2)
    }
    return (area, screen, parked, { Box(x: $0, y: 65, width: 843, height: 1_591) }, { Box(x: -842, y: 1_632, width: 843, height: 1_591) })
}

func pageMotionRules(_ test: inout SelfTest) {
    let area = Box(x: 8, y: 65, width: 2_544, height: 1_591)
    func shift(_ from: Double, _ to: Double, width: Double = 1_268) -> PageMotion.Shift {
        .init(from: Box(x: from, y: 65, width: width, height: 1_591), to: Box(x: to, y: 65, width: width, height: 1_591))
    }
    let any = Box(x: 8, y: 65, width: 843, height: 1_591)
    let camera = PageMotion.of(.init(sliding: [shift(1_284, 8)], direction: 1, area: area))
    test.check(
        camera.exitSide(for: any) == .left && camera.entrySide(for: any) == .right
            && camera.travel == 1_276 && camera.source == .camera,
        "page motion: the camera's +1 is the content moving left; a mover still measures the distance"
    )
    let cameraAgainst = PageMotion.of(.init(sliding: [shift(8, 1_284)], direction: 1, area: area))
    test.check(
        cameraAgainst.exitSide(for: any) == .left && cameraAgainst.travel == 1_276
            && PageMotion.of(.init(sliding: [shift(8, 1_284)], direction: -1, area: area)).exitSide(for: any) == .right,
        "page motion: the camera outranks a mover for the side; its -1 is the content moving right"
    )
    let layout = PageMotion.of(.init(sliding: [shift(859, 1_709, width: 843), shift(8, 8, width: 843)], area: area))
    test.check(
        layout.exitSide(for: any) == .right && layout.entrySide(for: any) == .left
            && layout.travel == 850 && layout.source == .layout,
        "page motion: the slots shifting right is the page moving right, camera or no camera"
    )
    let stepped = PageMotion.of(.init(sliding: [shift(8, 1_708, width: 843), shift(859, 1_709, width: 843)], area: area))
    test.check(stepped.travel == 850 && stepped.exitSide(for: any) == .right,
               "page motion: the travel is the smallest measured step, not the first window's")
    let edge = PageMotion.of(.init(leaving: [Box(x: 1_709, y: 65, width: 843, height: 1_591)], area: area))
    test.check(
        edge.exitSide(for: any) == .right && edge.entrySide(for: any) == .left
            && edge.travel == area.width && edge.source == .edge,
        "page motion: with nothing moving, the column pushed furthest out says where the page goes"
    )
    let still = PageMotion.of(.init(area: area))
    test.check(
        still.exitSide(for: Box(x: 1_709, y: 65, width: 843, height: 1_591)) == .right
            && still.exitSide(for: Box(x: 8, y: 65, width: 843, height: 1_591)) == .left
            && still.entrySide(for: Box(x: 8, y: 65, width: 843, height: 1_591)) == .left
            && still.source == .edge,
        "page motion: an inert page gives each window the edge its own slot lies nearest"
    )
    let leaving = [Box(x: 1_709, y: 65, width: 843, height: 1_591)]
    test.check(
        PageMotion.of(.init(sliding: [shift(8, 1_708, width: 843), shift(859, 1_709, width: 843)], leaving: leaving, area: area))
            == PageMotion.of(.init(sliding: [shift(859, 1_709, width: 843), shift(8, 1_708, width: 843)], leaving: leaving, area: area)),
        "page motion: the derivation does not depend on the order the windows arrive in"
    )
    let slotRight = Box(x: 1_284, y: 65, width: 1_268, height: 1_591)
    let openedLeft = Box(x: 340, y: 56, width: 843, height: 1_608)
    let openedRight = Box(x: 2_000, y: 56, width: 843, height: 1_608)
    let openedOverlapping = Box(x: 1_100, y: 56, width: 843, height: 1_608)
    test.check(
        !camera.joinsFromOpening(openedLeft, target: slotRight)
            && camera.joinsFromOpening(openedRight, target: slotRight)
            && camera.joinsFromOpening(openedOverlapping, target: slotRight),
        "page motion: content moving left, a new window keeps its opening frame when it reaches its slot from the right"
    )
    let slotMiddle = Box(x: 859, y: 65, width: 843, height: 1_591)
    test.check(
        layout.joinsFromOpening(openedLeft, target: slotMiddle)
            && !layout.joinsFromOpening(openedRight, target: slotMiddle),
        "page motion: content moving right, a new window keeps its opening frame when it reaches its slot from the left"
    )
}

func motionEdgeRules(_ test: inout SelfTest) {
    let area = Box(x: 0, y: 0, width: 1000, height: 800)
    let parked: (Box) -> Bool = { frame in
        frame.y >= area.y + area.height - 30
            && (frame.x + frame.width <= area.x + 2 || frame.x >= area.x + area.width - 2)
    }
    let cornerLeft = Box(x: -499, y: 799, width: 500, height: 800)
    let cornerRight = Box(x: 999, y: 799, width: 500, height: 800)
    func box(_ x: Double) -> Box { Box(x: x, y: 0, width: 500, height: 800) }

    // A reflow moves the content left by 300 and pushes the right column off the page.
    let exit = TransitionPlan.glide(
        targets: [1: box(0), 2: cornerRight], current: [1: box(300), 2: box(800)],
        area: area, screen: area, dockOnRight: false, isParked: parked
    )
    let leaving = exit.steps.first { $0.id == 2 }
    test.check(
        leaving.flatMap(exitingSide) == .left && leaving?.limit == .lands(cornerRight, hiddenAtX: 1)
            && leaving?.glideTo == Box(x: -499, y: 0, width: 500, height: 800)
            && leaving?.written(Box(x: -499, y: 0, width: 500, height: 800)) == nil,
        "reflow: a column pushed off the page leaves through the edge the content moves toward, parks on the far side while hidden, and reaches its hidden point although the content travels less"
    )
    test.check(
        exit.steps.first { $0.id == 1 }?.from == box(300) && exit.steps.first { $0.id == 1 }?.glideTo == box(0),
        "reflow: the surviving column slides to its slot"
    )

    // The same reflow brings a column back from the left park.
    let enter = TransitionPlan.glide(
        targets: [1: box(0), 3: box(500)], current: [1: box(300), 3: cornerLeft],
        area: area, screen: area, dockOnRight: false, isParked: parked
    )
    let arriving = enter.steps.first { $0.id == 3 }
    test.check(
        arriving.flatMap(enteringSide) == .right && arriving?.from == Box(x: 1000, y: 0, width: 500, height: 800)
            && enter.stages[3] == Box(x: 999, y: 0, width: 500, height: 800),
        "reflow: a column arriving from the far park enters through the edge the content arrives from"
    )
}

func newcomerStartRules(_ test: inout SelfTest) {
    let area = Box(x: 0, y: 0, width: 1000, height: 800)
    let parked: (Box) -> Bool = { frame in
        frame.y >= area.y + area.height - 30
            && (frame.x + frame.width <= area.x + 2 || frame.x >= area.x + area.width - 2)
    }
    func box(_ x: Double) -> Box { Box(x: x, y: 0, width: 500, height: 800) }
    func plan(_ opened: Box, direction: Int, dockOnRight: Bool = false) -> PanSlidePlan {
        TransitionPlan.glide(
            targets: [7: box(500)], current: [7: opened], opening: [7],
            area: area, screen: area, dockOnRight: dockOnRight, panDirection: direction, isParked: parked
        )
    }
    let ride = plan(Box(x: 200, y: 100, width: 600, height: 700), direction: 1)
    test.check(
        ride.steps.first.map(isSliding) == true
            && ride.steps.first?.from == Box(x: 200, y: 100, width: 600, height: 700)
            && ride.stages.isEmpty && ride.snaps.isEmpty,
        "newcomer: an opening frame that reaches its slot from the entry side is the glide's first frame; nothing is staged"
    )
    let join = plan(Box(x: 0, y: 0, width: 400, height: 800), direction: 1)
    let step = join.steps.first { $0.id == 7 }
    test.check(
        step.flatMap(enteringSide) == .right && step?.from == Box(x: 1500, y: 0, width: 400, height: 800)
            && join.stages[7] == Box(x: 999, y: 0, width: 400, height: 800)
            && step?.limit == .waits(atX: 999, refitAt: 800) && step?.glideTo == box(500),
        "newcomer: a frame past its slot on the leaving side joins at the entry edge, one pixel showing, and comes in with the camera"
    )
    let docked = plan(Box(x: 0, y: 0, width: 400, height: 800), direction: 1, dockOnRight: true)
    test.check(
        docked.snaps[7] == box(500) && docked.steps.isEmpty && docked.stages.isEmpty,
        "newcomer: with the dock on the entry edge the window lands at its slot"
    )
    let straddle = plan(Box(x: 900, y: 0, width: 400, height: 800), direction: -1)
    let offScreen = plan(Box(x: -450, y: 0, width: 400, height: 800), direction: -1)
    test.check(
        straddle.steps.first?.from == Box(x: 900, y: 0, width: 400, height: 800)
            && offScreen.steps.first?.from == Box(x: -399, y: 0, width: 400, height: 800),
        "newcomer: an opening frame beyond a display edge is pulled back until one pixel shows before it glides"
    )
}

func recordedMotionRules(_ test: inout SelfTest) {
    let fixture = recordedFixture()
    let area = fixture.area
    let screen = fixture.screen
    let parked = fixture.parked
    let box = fixture.box
    let park = fixture.park()
    let opened = Box(x: 340, y: 56, width: 843, height: 1_608)

    // after-6: a window inserted after the first of three columns; the last column is pushed off the page.
    let reflow = TransitionPlan.glide(
        targets: [21_162: box(8), 21_283: box(859), 21_079: box(1_709), 21_224: park, 9_684: park],
        current: [21_162: box(8), 21_079: box(859), 21_224: box(1_709), 9_684: park, 21_283: opened],
        opening: [21_283], area: area, screen: screen, dockOnRight: false, isParked: parked
    )
    func step(_ plan: PanSlidePlan, _ id: WindowId) -> PanSlidePlan.Step? { plan.steps.first { $0.id == id } }
    let exit = step(reflow, 21_224)
    let newcomer = step(reflow, 21_283)
    test.check(
        step(reflow, 21_079)?.from == box(859) && step(reflow, 21_079)?.glideTo == box(1_709)
            && newcomer.map(isSliding) == true && newcomer?.from == opened && newcomer?.glideTo == box(859),
        "after-6: the surviving column and the new window glide right, the new one from its opening frame"
    )
    test.check(
        exit.flatMap(exitingSide) == .right && exit?.glideTo == Box(x: 2_559, y: 65, width: 843, height: 1_591)
            && exit?.limit == .lands(park, hiddenAtX: 2_559)
            && exit?.written(Box(x: 2_559, y: 65, width: 843, height: 1_591)) == nil,
        "after-6: the column pushed off the right end leaves through the right edge and parks bottom-left while hidden"
    )
    test.check(
        reflow.snaps == [9_684: park] && reflow.stages.isEmpty
            && reflow.steps.allSatisfy { $0.glideTo.x >= $0.from.x },
        "after-6: nothing moves left while the page moves right"
    )

    // after-3: a window inserted at the end of a two-column page; the page shifts right by one slot.
    let wide = { (x: Double) in Box(x: x, y: 65, width: 1_268, height: 1_591) }
    let widePark = Box(x: -1_267, y: 1_636, width: 1_268, height: 1_591)
    let shift = TransitionPlan.glide(
        targets: [9_684: wide(8), 20_979: wide(1_284), 2_301: widePark, 20_978: Box(x: -1_267, y: 1_632, width: 1_268, height: 1_591)],
        current: [2_301: wide(8), 9_684: wide(1_284), 20_978: Box(x: -1_267, y: 1_632, width: 1_268, height: 1_591), 20_979: opened],
        opening: [20_979], area: area, screen: screen, dockOnRight: false, panDirection: 1, isParked: parked
    )
    let staged = step(shift, 20_979)
    test.check(
        step(shift, 9_684)?.from == wide(1_284) && step(shift, 9_684)?.glideTo == wide(8)
            && step(shift, 2_301).flatMap(exitingSide) == .left
            && step(shift, 2_301)?.glideTo == Box(x: -1_268, y: 65, width: 1_268, height: 1_591),
        "after-3: the camera carries the visible column left and the left column out through the left edge"
    )
    test.check(
        staged.flatMap(enteringSide) == .right && staged?.from == Box(x: 2_560, y: 65, width: 843, height: 1_608)
            && shift.stages[20_979] == Box(x: 2_559, y: 65, width: 843, height: 1_608)
            && staged?.limit == .waits(atX: 2_559, refitAt: 2_138.5) && staged?.glideTo == wide(1_284),
        "after-3: the new window waits at the right edge and comes in with the camera instead of crossing the page"
    )
    test.check(
        shift.steps.filter { $0.id != 20_979 }.allSatisfy { $0.glideTo.x <= $0.from.x }
            && (staged?.glideTo.x ?? 0) <= (staged?.from.x ?? 0),
        "after-3: nothing moves right while the page moves left"
    )
}

func sharedEdgeRules(_ test: inout SelfTest) {
    let monitor = MonitorInfo(id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800), frame: Box(x: 0, y: 0, width: 1000, height: 800))
    let right = MonitorInfo(id: 2, workArea: Box(x: 1000, y: -100, width: 1000, height: 900), frame: Box(x: 1000, y: -100, width: 1000, height: 900))
    let left = MonitorInfo(id: 3, workArea: Box(x: -1000, y: 0, width: 1000, height: 800), frame: Box(x: -1000, y: 0, width: 1000, height: 800))
    let corner = MonitorInfo(id: 4, workArea: Box(x: 1000, y: 800, width: 1000, height: 800), frame: Box(x: 1000, y: 800, width: 1000, height: 800))
    test.check(
        TransitionPlan.sharedEdges(of: monitor, among: [monitor, right]) == [.right]
            && TransitionPlan.sharedEdges(of: right, among: [monitor, right]) == [.left],
        "shared edges: a neighbour touching a side shares it, seen from both displays"
    )
    test.check(
        TransitionPlan.sharedEdges(of: monitor, among: [monitor, left, right]) == [.left, .right]
            && TransitionPlan.sharedEdges(of: monitor, among: [monitor, corner]).isEmpty,
        "shared edges: both sides at once; a neighbour that only shares a corner shares no edge"
    )

    let fixture = recordedFixture()
    let box = fixture.box
    let park = fixture.park()
    let opened = Box(x: 340, y: 56, width: 843, height: 1_608)
    func step(_ plan: PanSlidePlan, _ id: WindowId) -> PanSlidePlan.Step? { plan.steps.first { $0.id == id } }
    let reflow = TransitionPlan.glide(
        targets: [21_162: box(8), 21_283: box(859), 21_079: box(1_709), 21_224: park, 9_684: park],
        current: [21_162: box(8), 21_079: box(859), 21_224: box(1_709), 9_684: park, 21_283: opened],
        opening: [21_283], area: fixture.area, screen: fixture.screen, dockOnRight: false,
        shared: [.right], isParked: fixture.parked
    )
    test.check(
        step(reflow, 21_224) == nil && reflow.covers[21_224] == [21_079] && reflow.snaps == [9_684: park]
            && reflow.stages.isEmpty && step(reflow, 21_079)?.glideTo == box(1_709)
            && step(reflow, 21_283)?.from == opened && reflow.steps.count == 3,
        "after-6 with the right edge shared: the pushed-out column stays under the page and the neighbour slides over it"
    )
    let wide = { (x: Double) in Box(x: x, y: 65, width: 1_268, height: 1_591) }
    let shift = TransitionPlan.glide(
        targets: [9_684: wide(8), 20_979: wide(1_284), 2_301: Box(x: -1_267, y: 1_636, width: 1_268, height: 1_591), 20_978: Box(x: -1_267, y: 1_632, width: 1_268, height: 1_591)],
        current: [2_301: wide(8), 9_684: wide(1_284), 20_978: Box(x: -1_267, y: 1_632, width: 1_268, height: 1_591), 20_979: opened],
        opening: [20_979], area: fixture.area, screen: fixture.screen, dockOnRight: false, panDirection: 1,
        shared: [.right], isParked: fixture.parked
    )
    test.check(
        shift.snaps[20_979] == wide(1_284) && shift.covers[20_979] == [9_684] && step(shift, 20_979) == nil
            && shift.stages.isEmpty && step(shift, 2_301).flatMap(exitingSide) == .left
            && step(shift, 9_684)?.glideTo == wide(8),
        "after-3 with the right edge shared: the new window lands at its slot under the page; the free left edge keeps its glide"
    )

    let area = Box(x: 0, y: 0, width: 1000, height: 800)
    let parked: (Box) -> Bool = { frame in
        frame.y >= area.y + area.height - 30
            && (frame.x + frame.width <= area.x + 2 || frame.x >= area.x + area.width - 2)
    }
    let slot0 = Box(x: 0, y: 0, width: 500, height: 800)
    let slot1 = Box(x: 500, y: 0, width: 500, height: 800)
    let cornerLeft = Box(x: -499, y: 799, width: 500, height: 800)
    let cornerRight = Box(x: 999, y: 799, width: 500, height: 800)
    func pan(shared: Set<PanSlideSide>) -> PanSlidePlan {
        TransitionPlan.glide(
            targets: [1: cornerLeft, 2: slot0, 3: slot1], current: [1: slot0, 2: slot1, 3: cornerRight],
            area: area, screen: area, dockOnRight: false, panDirection: 1, shared: shared, isParked: parked
        )
    }
    let revealed = pan(shared: [.right])
    test.check(
        revealed.snaps[3] == slot1 && revealed.covers[3] == [2] && revealed.stages.isEmpty
            && revealed.steps.map(\.id) == [2, 1] && step(revealed, 1)?.limit == .lands(cornerLeft, hiddenAtX: 1),
        "a parked column entering through a shared edge lands at its slot beneath the page; the other edge keeps its exit"
    )
    let covered = pan(shared: [.left])
    test.check(
        covered.covers[1] == [2] && step(covered, 1) == nil && covered.stages[3] == Box(x: 999, y: 0, width: 500, height: 800)
            && covered.steps.map(\.id) == [3, 2],
        "a column leaving through a shared edge stays under the page; the free edge keeps its staged entry"
    )
    let newcomer = TransitionPlan.glide(
        targets: [7: slot1], current: [7: Box(x: 0, y: 0, width: 400, height: 800)], opening: [7],
        area: area, screen: area, dockOnRight: false, panDirection: 1, shared: [.right], isParked: parked
    )
    test.check(
        newcomer.snaps[7] == slot1 && newcomer.covers[7] == [] && newcomer.steps.isEmpty && newcomer.stages.isEmpty,
        "a new window joining through a shared edge lands at its slot beneath the page"
    )
}

func sharedEdgeCoverRevealRules(_ test: inout SelfTest) {
    let monitor = FakePluginHost.fixtureMonitor
    let neighbour = MonitorInfo(id: 2, workArea: Box(x: 1000, y: 0, width: 800, height: 600), frame: Box(x: 1000, y: 0, width: 800, height: 600))
    let slot0 = Box(x: 0, y: 0, width: 500, height: 800)
    let slot1 = Box(x: 500, y: 0, width: 500, height: 800)
    let cornerLeft = Box(x: -499, y: 799, width: 500, height: 800)
    let cornerRight = Box(x: 999, y: 799, width: 500, height: 800)
    let (host, controller) = sharedEdgeFixture()
    host.monitors = [monitor, neighbour]
    func publish(_ targets: [WindowId: Box], direction: Int) {
        controller.publish(
            TransitionPublication(
                operation: FixtureOperation(host),
                monitor: monitor, targets: targets, snap: [], direction: direction, area: monitor.frame,
                dockOnRight: false, settled: { _ in }))
    }
    for (id, frame) in [(WindowId(1), slot0), (WindowId(2), slot1), (WindowId(3), cornerRight)] {
        host.register(window: id, frame: frame)
    }
    publish([1: cornerLeft, 2: slot0, 3: slot1], direction: 1)
    test.check(
        host.raised.count == 1 && host.raised.first == [2]
            && host.appliedFrames.last { $0.id == 3 }?.frame == slot1 && !host.dispatchedFrames.contains { $0.id == 3 }
            && controller.inFlight(on: monitor.id),
        "a column entering through the shared edge is put beneath the windows over its slot, then lands there at once"
    )
    controller.cancel(on: nil, except: [])

    host.raised = []
    host.register(window: 1, frame: slot0)
    host.register(window: 2, frame: slot1)
    let appliedBefore = host.appliedFrames.count
    let dispatchedBefore = host.dispatchedFrames.count
    publish([1: slot1, 2: cornerRight], direction: 0)
    test.check(
        host.raised.count == 1 && host.raised.first == [1]
            && !host.appliedFrames[appliedBefore...].contains { $0.id == 2 }
            && !host.dispatchedFrames[dispatchedBefore...].contains { $0.id == 2 }
            && controller.inFlight(on: monitor.id),
        "a column pushed toward the shared edge stays where it is under the page; nothing is written for it until the settle"
    )
    controller.cancel(on: nil, except: [])
}

private func slideProxyRules(_ test: inout SelfTest) {
    let proxy = WorkspaceSlideProxy(desktopImage: { _ in nil })
    let monitor = MonitorInfo(
        id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800), frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
    let asks = DispatchQueue(label: "slide-proxy-asks", attributes: .concurrent)
    let group = DispatchGroup()
    // The Accessibility observer and the write lanes ask while main starts and ends slides.
    for _ in 0..<4 {
        group.enter()
        asks.async {
            for _ in 0..<20_000 {
                _ = proxy.isActive(on: nil)
                _ = proxy.isActive(on: monitor.id)
                _ = proxy.isPresenting(on: monitor.id)
            }
            group.leave()
        }
    }
    for _ in 0..<20_000 {
        proxy.animate(
            monitor: monitor, viewport: monitor.workArea, entries: [], duration: 0.2, overlayOpen: false,
            applyRealFrames: {}, completion: {}
        )
        proxy.prune(keeping: [])
    }
    group.wait()
    test.check(!proxy.isActive(on: nil) && !proxy.isPresenting(on: monitor.id),
        "a slide that starts and ends while other threads ask leaves no slide behind")

    let instantHost = FakePluginHost()
    let instantController = TransitionController(
        host: instantHost, duration: 0, easing: .default(), windowsMove: true
    )
    instantController.prewarm(monitors: [monitor])
    test.check(instantController.slidesInstant, "zero-duration transitions stay instant and skip slide prewarm")
}

private func deadlineRaceRules(_ test: inout SelfTest) {
    enum Failure: Error { case timeout }
    final class Outcome: @unchecked Sendable {
        var value: Int?
        var failure: Error?
        let done = DispatchSemaphore(value: 0)
    }
    func run(_ work: @escaping @Sendable () async throws -> Int, seconds: CFTimeInterval) -> Outcome {
        let outcome = Outcome()
        Task.detached {
            do {
                outcome.value = try await DeadlineRace<Int>().run(work, seconds: seconds, timeout: Failure.timeout)
            } catch {
                outcome.failure = error
            }
            outcome.done.signal()
        }
        _ = outcome.done.wait(timeout: .now() + 5)
        return outcome
    }
    let quick = run({ 7 }, seconds: 1)
    test.check(quick.value == 7 && quick.failure == nil, "an operation inside the deadline returns its value")
    let started = CFAbsoluteTimeGetCurrent()
    let slow = run({
        try await Task.sleep(nanoseconds: 600_000_000)
        return 1
    }, seconds: 0.05)
    let elapsed = CFAbsoluteTimeGetCurrent() - started
    test.check(slow.value == nil && (slow.failure as? Failure) == .timeout,
        "an operation past the deadline fails with the deadline error")
    test.check(elapsed < 0.4, "the deadline's error is out before the operation ends (\(elapsed * 1000) ms)")
    let thrown = run({ throw Failure.timeout }, seconds: 1)
    test.check(thrown.value == nil && thrown.failure != nil, "an operation's own error is reported")
}

final class SlideContentSamples {
    var displays: [Double] = []
    var windows: [Double] = []
    var both: [Double] = []
    var paired: [Double] = []
    var displayCounts: [Int] = []
    var windowCounts: [Int] = []
    var mismatches = 0
}

enum BenchSlideContent {
    static func run(_ arguments: [String]) -> Int32 {
        let runs = arguments.firstIndex(of: "--iterations")
            .flatMap { arguments.count > $0 + 1 ? Int(arguments[$0 + 1]) : nil }
            .flatMap { $0 > 0 ? $0 : nil } ?? 5
        let granted = CGPreflightScreenCaptureAccess()
        let samples = SlideContentSamples()
        let done = DispatchSemaphore(value: 0)
        Task(priority: .userInitiated) {
            for _ in 0..<runs {
                let bothStarted = CFAbsoluteTimeGetCurrent()
                do {
                    let first = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                    let displaysLanded = CFAbsoluteTimeGetCurrent()
                    let second = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                    let windowsLanded = CFAbsoluteTimeGetCurrent()
                    samples.displays.append((displaysLanded - bothStarted) * 1000)
                    samples.windows.append((windowsLanded - displaysLanded) * 1000)
                    samples.both.append((windowsLanded - bothStarted) * 1000)
                    samples.displayCounts.append(first.displays.count)
                    samples.windowCounts.append(second.windows.count)
                    if second.windows.isEmpty || first.displays.count != second.displays.count {
                        samples.mismatches += 1
                    }
                    let pairedStarted = CFAbsoluteTimeGetCurrent()
                    async let windowsList = SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                    let displaysList = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                    let pairedWindows = try await windowsList
                    samples.paired.append((CFAbsoluteTimeGetCurrent() - pairedStarted) * 1000)
                    if pairedWindows.windows.count != second.windows.count || displaysList.displays.count != first.displays.count {
                        samples.mismatches += 1
                    }
                } catch {
                    samples.mismatches += 1
                }
            }
            done.signal()
        }
        done.wait()
        func median(_ values: [Double]) -> Double {
            let ordered = values.sorted()
            return ordered.isEmpty ? 0 : ordered[ordered.count / 2]
        }
        print(
            String(
                format: "slide-content runs=%d granted=%d first-both=%.1fms displays-call=%.1fms windows-call=%.1fms both=%.1fms paired=%.1fms displays=%d windows=%d failures=%d",
                runs, granted ? 1 : 0, samples.both.first ?? 0, median(samples.displays), median(samples.windows),
                median(samples.both), median(samples.paired),
                samples.displayCounts.last ?? 0, samples.windowCounts.last ?? 0, samples.mismatches
            )
        )
        return samples.mismatches == 0 && granted ? 0 : 1
    }
}

/// The content asks of one slide on the slide's own path: captureDisplay asks for the shareable
/// content and takes the display's screenshot, captureSnapshots asks again when the content is not
/// held. The slide's own caches start cold in every process. Before the timing, one ask and one
/// screenshot of the display open the connections to the capture service, as the daemon's are open;
/// what is timed is what one slide costs on top. One sample a process;
/// tools/probes/v-plugins2/slide-ask.sh takes a median.
final class SlideAskResult {
    var status: Int32 = 1
}

enum BenchSlideAsk {
    static func run(_ arguments: [String]) -> Int32 {
        guard CGPreflightScreenCaptureAccess(), let monitor = MonitorInfo.all().first else {
            print("slide-ask: no display, or no screen recording grant")
            return 1
        }
        let result = SlideAskResult()
        let done = DispatchSemaphore(value: 0)
        Task(priority: .userInitiated) {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
                let screen = content.displays.first(where: { $0.displayID == monitor.id }),
                (try? await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(display: screen, excludingWindows: []), configuration: SCStreamConfiguration()
                )) != nil,
                let window = content.windows.first(where: { $0.frame.width >= 400 && $0.frame.height >= 300 })
            else {
                print("slide-ask: no window to snapshot on the first display")
                done.signal()
                return
            }
            // A shown window, cropped from the display, and a parked one that missed the cache,
            // captured on its own while the display is.
            let parked = content.windows.first {
                $0.windowID != window.windowID && $0.frame.width >= 400 && $0.frame.height >= 300
            }
            let entry = TransitionEntry(
                id: WindowId(window.windowID),
                from: Box(x: monitor.frame.x + 100, y: monitor.frame.y + 100, width: 400, height: 300),
                to: Box(x: monitor.frame.x + 500, y: monitor.frame.y + 100, width: 400, height: 300))
            var entries = [entry]
            if let parked {
                entries.append(TransitionEntry(
                    id: WindowId(parked.windowID),
                    from: Box(x: monitor.frame.x + 100, y: monitor.frame.y - 3_000, width: 400, height: 300),
                    to: Box(x: monitor.frame.x + 500, y: monitor.frame.y + 100, width: 400, height: 300)))
            }
            // A snapshot of the wrong size makes the parked entry a miss on every run.
            let stale = CGContext(
                data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!.makeImage()!
            WorkspaceSlide.storeSnapshot(
                id: WindowId(parked?.windowID ?? 0), size: CGSize(width: 1, height: 1), image: stale)
            let started = CFAbsoluteTimeGetCurrent()
            let displayImage = try? await WorkspaceSlide.captureDisplay(monitor)
            let displayAt = CFAbsoluteTimeGetCurrent()
            let snapshots = (try? await WorkspaceSlide.captureSnapshots(
                entries, viewport: monitor.frame, monitor: monitor))?.snapshots ?? []
            let ended = CFAbsoluteTimeGetCurrent()
            print(
                String(
                    format: "slide-ask display-capture=%.1fms snapshots=%.1fms total=%.1fms snapshots=%d parked=%d",
                    (displayAt - started) * 1000, (ended - displayAt) * 1000, (ended - started) * 1000,
                    snapshots.count, parked == nil ? 0 : 1
                ))
            result.status = displayImage != nil && snapshots.count == entries.count ? 0 : 1
            done.signal()
        }
        done.wait()
        return result.status
    }
}

@testable import ActiveBorder
import AppKit
import Foundation
import WmCore
import WmSelfTests

import WmWidgets
extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in pollRules(&test) },
        { test in tickerDisplayOnceRules(&test) },
        { test in visibilityRules(&test) },
        { test in hoverMemoRules(&test) },
        { test in ringDecisionRules(&test) },
        { test in replyGateRules(&test) },
        { test in placementFrameRules(&test) },
        { test in outsideFrameRules(&test) },
        { test in onScreenRules(&test) },
        { test in glowRules(&test) },
        { test in ringFrameRules(&test) },
        { test in occluderRules(&test) },
        { test in occlusionClipRules(&test) },
        { test in clipTargetRules(&test) },
        { test in stackingDueRules(&test) },
        { test in cornerMeasurementEstimates(&test) },
        { test in drawKeyRules(&test) },
        { test in ringClipRendering(&test) },
        { test in maskChainRules(&test) },
        { test in pauseRules(&test) },
        { test in tickerDisplayRules(&test) },
        { test in styleMemoRules(&test) },
        { test in ringReplayRules(&test) },
    ]

    public static let benches: [PluginBench] = [
        PluginBench("--bench-ring", BenchRing.run),
        PluginBench("--bench-ring-edge", BenchRing.run),
        PluginBench("--bench-ring-grow", BenchRing.run),
        PluginBench("--bench-ring-layers-bitmap", BenchRing.run),
        PluginBench("--bench-ring-layers", BenchRing.run),
        PluginBench("--bench-border-layout", BenchBorderLayout.run),
    ]
}

private func pauseRules(_ test: inout SelfTest) {
    test.check(RingEdge.exitStatus(failures: 0, checked: 0) == 2
               && RingEdge.exitStatus(failures: 0, checked: 1) == 0
               && RingEdge.exitStatus(failures: 1, checked: 0) == 1,
               "ring-edge needs a verified case before reporting success")
    let now: CFAbsoluteTime = 1000
    let a = WindowDecorationSnapshot(focusedWindowID: 7, layoutGeneration: 3, lastInputActivityAt: now)
    test.check(ActiveBorderController.sameMoment(a, a), "the same snapshot is the same moment")
    test.check(!ActiveBorderController.sameMoment(a, nil), "no earlier snapshot is a change")
    test.check(
        !ActiveBorderController.sameMoment(WindowDecorationSnapshot(focusedWindowID: 8, layoutGeneration: 3, lastInputActivityAt: now), a),
        "a focus change is a change")
    test.check(
        !ActiveBorderController.sameMoment(WindowDecorationSnapshot(focusedWindowID: 7, layoutGeneration: 4, lastInputActivityAt: now), a),
        "a published layout is a change")
    test.check(
        !ActiveBorderController.sameMoment(WindowDecorationSnapshot(focusedWindowID: 7, layoutGeneration: 3), a),
        "input activity is a change")
    test.check(
        !ActiveBorderController.sameMoment(
            WindowDecorationSnapshot(focusedWindowID: 7, overlayOpen: true, layoutGeneration: 3, lastInputActivityAt: now), a),
        "the overview opening is a change")
    test.check(
        ActiveBorderController.sameMoment(
            WindowDecorationSnapshot(
                monitors: [MonitorInfo(id: 1, workArea: Box(x: 0, y: 0, width: 10, height: 10), frame: Box(x: 0, y: 0, width: 10, height: 10))],
                focusedWindowID: 7, layoutGeneration: 3, lastInputActivityAt: now), a),
        "monitors take no part: a display change publishes a layout, which announces itself")

    var fired = 0
    let ticker = ActiveBorderTicker()
    ticker.setHandler { fired += 1 }
    ticker.start()
    test.check(!ticker.isPaused, "a started ticker runs")
    ticker.pause()
    test.check(ticker.isPaused, "pause pauses")
    ticker.start()
    test.check(ticker.isPaused, "start while paused stays paused")
    ticker.resume()
    test.check(!ticker.isPaused, "resume restarts")
    ticker.pause()
    ticker.stop()
    test.check(!ticker.isPaused, "stop clears a pause")
    _ = fired

    let hiddenDecorations = FixtureDecorations()
    hiddenDecorations.snapshotValue = WindowDecorationSnapshot(monitors: [], focusedWindowID: nil, layoutGeneration: 1)
    hiddenDecorations.factsValue = WindowDecorationFacts(isManaged: false)
    var zeroConfig = Config()
    zeroConfig.border.size = 0
    let hiddenController = ActiveBorderController(
        observations: hiddenDecorations, config: zeroConfig, settings: fixtureSettings())
    hiddenController.start()
    defer { hiddenController.stop() }
    for _ in 0..<605 {
        hiddenController.tick()
    }
    test.check(hiddenController.pauses > 0, "a hidden or disabled border pauses its ticker instead of spinning forever")
    test.check(
        ActiveBorderTicker.preferredFrameRateRange.maximum == 60
            && ActiveBorderController.pauseStableTicks == 180
            && ActiveBorderController.pauseAfter == 3,
        "active border caps display-link rate at 60 Hz and pauses after 3 s of stillness"
    )
}

/// A tick asks for the display the ticker keeps time with only when the ring's panel was placed:
/// the panel can cross to another display when it is placed, and every tick read it at the
/// ticker's rate, 60 to 120 times a second.
func tickerDisplayOnceRules(_ test: inout SelfTest) {
    let frame = Box(x: 100, y: 100, width: 400, height: 300)
    let decorations = FixtureDecorations()
    decorations.snapshotValue = WindowDecorationSnapshot(
        monitors: MonitorInfo.all(), focusedWindowID: 42, layoutGeneration: 1, layoutBoxes: [42: frame])
    decorations.factsValue = WindowDecorationFacts(isManaged: true, cornerRadius: 10, layoutBox: frame)
    decorations.frames = [42: frame]
    let controller = ActiveBorderController(
        observations: decorations, config: Config(), settings: fixtureSettings())
    controller.start()
    defer { controller.stop() }
    controller.tick()
    let placed = controller.displayAsks
    controller.tick()
    controller.tick()
    test.check(
        controller.displayAsks == placed,
        "a tick with the panel in place asks for no display (asks \(controller.displayAsks - placed))"
    )
}

func tickerDisplayRules(_ test: inout SelfTest) {
    let ticker = ActiveBorderTicker()
    var told: MonitorId? = 1
    ticker.displayID = { told }
    ticker.start()
    test.check(ticker.boundDisplayID == 1, "a ticker starting keeps time with the display it is told")
    told = 2
    ticker.start()
    test.check(ticker.boundDisplayID == 2,
               "a running ticker asked again follows the display it is now told (still \(String(describing: ticker.boundDisplayID)))")
    told = 3
    ticker.stop()
    ticker.start()
    test.check(ticker.boundDisplayID == 3, "a stopped ticker starting again keeps time with the display it is told")
    ticker.stop()
}

private func drawKeyRules(_ test: inout SelfTest) {
    let at = NSRect(x: 8, y: 100, width: 843, height: 1591)
    func key(_ rect: NSRect, radius: Double = 10, color: String = "") -> ActiveBorderController.DrawKey {
        ActiveBorderController.drawKey(
            screenRect: rect, radius: radius, glow: 10, glowColor: color,
            border: Config.BorderConfig()
        )
    }
    let drawn = key(at)
    test.check(!ActiveBorderController.redrawNeeded(drawn: drawn, now: drawn),
        "the ring that has not moved draws nothing")
    test.check(ActiveBorderController.redrawNeeded(drawn: nil, now: drawn),
        "a ring not drawn yet draws")
    test.check(!ActiveBorderController.redrawNeeded(
        drawn: drawn, now: key(at.offsetBy(dx: 137, dy: -64))),
        "a ring that only moved draws nothing")
    test.check(ActiveBorderController.redrawNeeded(
        drawn: drawn, now: key(NSRect(x: 8, y: 100, width: 851, height: 1591))),
        "a ring that got wider draws")
    test.check(ActiveBorderController.redrawNeeded(
        drawn: drawn, now: key(NSRect(x: 8, y: 100, width: 843, height: 1600))),
        "a ring that got taller draws")
    test.check(ActiveBorderController.redrawNeeded(
        drawn: drawn, now: key(at, radius: 12)),
        "a ring of another corner radius draws")
    var border = Config.BorderConfig()
    border.activeColor = "#ff0000"
    test.check(ActiveBorderController.redrawNeeded(
        drawn: drawn,
        now: .init(size: at.size, radius: 10, glow: 10, glowColor: "", border: border)),
        "a ring of another colour draws")
    test.check(ActiveBorderController.redrawNeeded(
        drawn: drawn, now: key(at, color: "#00ff00")),
        "a ring of another glow colour draws")
    test.check(ActiveBorderController.redrawNeeded(
        drawn: drawn,
        now: .init(
            size: at.size, radius: 10, glow: 10, glowColor: "", border: Config.BorderConfig(),
            occluders: [Box(x: 0, y: 0, width: 40, height: 40)]
        )),
        "a ring whose occluders changed draws even though it did not move")
}
private func occluderRules(_ test: inout SelfTest) {
    let ringLevel = ActiveBorderController.ringWindowLevel.rawValue
    test.check(NSWindow.Level.normal.rawValue < ringLevel && ringLevel < NSWindow.Level.floating.rawValue,
               "the active border draws above normal windows but below floating launcher panels")
    let below = Box(x: 10, y: 20, width: 300, height: 200)
    let belowAgain = Box(x: 0, y: 0, width: 50, height: 50)

    test.check(
        ActiveBorderController.occluders(
            above: [
                .init(layer: 0, alpha: 1, frame: below),
                .init(layer: ringLevel - 1, alpha: 0.4, frame: belowAgain),
            ],
            ringLevel: ringLevel
        ) == [below, belowAgain],
        "every window below the ring's level is kept, in the order the list gave"
    )
    test.check(
        ActiveBorderController.occluders(
            above: [.init(layer: ringLevel, alpha: 1, frame: below)],
            ringLevel: ringLevel
        ).isEmpty,
        "a window at the ring's level already hides the ring, so it clips nothing"
    )
    test.check(
        ActiveBorderController.occluders(
            above: [.init(layer: ringLevel + 1, alpha: 1, frame: below)],
            ringLevel: ringLevel
        ).isEmpty,
        "a window above the ring's level already hides the ring, so it clips nothing"
    )
    test.check(
        ActiveBorderController.occluders(
            above: [.init(layer: 0, alpha: 0, frame: below)],
            ringLevel: ringLevel
        ).isEmpty,
        "a fully transparent window hides nothing"
    )
    test.check(
        ActiveBorderController.occluders(
            above: [.init(layer: 0, alpha: 1, frame: nil)],
            ringLevel: ringLevel
        ).isEmpty,
        "a window whose frame the list omits clips nothing"
    )
}

private func occlusionClipRules(_ test: inout SelfTest) {
    let ring = Box(x: 100, y: 100, width: 200, height: 120)

    test.check(
        ActiveBorderController.occlusionClip(
            [Box(x: 200, y: 0, width: 300, height: 400)], in: ring
        ) == [Box(x: 100, y: 0, width: 100, height: 120)],
        "an occluder half inside the ring is cut to the overlap, in the ring's coordinates"
    )
    test.check(
        ActiveBorderController.occlusionClip(
            [Box(x: 0, y: 0, width: 100, height: 100)], in: ring
        ).isEmpty,
        "an occluder that only touches the ring is dropped"
    )
    test.check(
        ActiveBorderController.occlusionClip(
            [Box(x: 0, y: 0, width: 1_000, height: 1_000)], in: ring
        ) == [Box(x: 0, y: 0, width: 200, height: 120)],
        "an occluder that holds the whole ring is the whole ring"
    )
    test.check(
        ActiveBorderController.occlusionClip(
            [Box(x: 0, y: 0, width: 300, height: 300), Box(x: 250, y: 260, width: 100, height: 2)],
            in: ring
        ) == [Box(x: 0, y: 0, width: 200, height: 120)],
        "a second occluder with no area inside the ring is dropped, one per window"
    )
}

private func clipTargetRules(_ test: inout SelfTest) {
    let boxes = [Box(x: 10, y: 0, width: 20, height: 30)]
    let frame = Box(x: 97, y: 97, width: 806, height: 606)
    let clip = ActiveBorderController.Clip(target: 7, boxes: boxes, frame: frame)
    test.check(
        ActiveBorderController.occluders(of: clip, for: 7, frame: frame) == boxes,
        "the ring of the target a clip was read for is cut by its boxes"
    )
    test.check(
        ActiveBorderController.occluders(of: clip, for: 8, frame: frame).isEmpty,
        "the ring of another target is cut by nothing"
    )
    test.check(
        ActiveBorderController.occluders(of: nil, for: 7, frame: frame).isEmpty,
        "a target whose clip was never read is cut by nothing"
    )
    test.check(
        ActiveBorderController.occluders(of: clip, for: 7, frame: Box(x: 197, y: 97, width: 806, height: 606)).isEmpty,
        "a ring that moved since the read is cut by nothing, so it has no hole where nothing covers it"
    )
    test.check(
        ActiveBorderController.occluders(
            of: clip, for: 7, frame: Box(x: 97.4, y: 97, width: 806, height: 606)
        ) == boxes,
        "a ring placed within half a point of the read keeps its cut"
    )
}

private func stackingDueRules(_ test: inout SelfTest) {
    test.check(
        ActiveBorderController.StackingEvidence(
            target: 8, frameEvidence: 3, layoutGeneration: 5, panelOpen: false
        ) != ActiveBorderController.StackingEvidence(
            target: 7, frameEvidence: 3, layoutGeneration: 5, panelOpen: false
        ),
        "another target makes the evidence differ, so its query stays due until one leaves"
    )
    test.check(
        !ActiveBorderController.stackingQueryDue(
            evidenceChanged: true, since: nil, now: 100, busy: true
        ),
        "no stacking query runs while a frame write or a slide is in flight"
    )
    test.check(
        !ActiveBorderController.stackingQueryDue(
            evidenceChanged: true, since: 100, now: 100.05, busy: false
        ),
        "a query younger than the floor is not due again"
    )
    test.check(
        ActiveBorderController.stackingQueryDue(
            evidenceChanged: true, since: 100, now: 100.5, busy: false
        ),
        "changed evidence makes the query due before the refresh falls due"
    )
    test.check(
        ActiveBorderController.stackingQueryDue(
            evidenceChanged: false, since: nil, now: 100, busy: false
        ),
        "a tick with no last query asks for one"
    )
    test.check(
        ActiveBorderController.stackingQueryDue(
            evidenceChanged: false, since: 100, now: 101, busy: false
        ),
        "a second without a change asks for a refresh"
    )
    test.check(
        !ActiveBorderController.stackingQueryDue(
            evidenceChanged: false, since: 100, now: 100.5, busy: false
        ),
        "half a second without a change asks for nothing"
    )
    test.check(
        !ActiveBorderController.stackingQueryDue(
            evidenceChanged: false, since: 100, now: 110, busy: false, paused: true
        ),
        "a paused idle border skips stacking refresh at 10 s when evidence has not changed"
    )
    test.check(
        ActiveBorderController.stackingQueryDue(
            evidenceChanged: false, since: 100, now: 130, busy: false, paused: true
        ),
        "a paused idle border refreshes stacking once its 30 s cadence elapses"
    )
}

private func maskChainRules(_ test: inout SelfTest) {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 120, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: rep) else {
        test.check(false, "the ring renders into a bitmap")
        return
    }
    rep.size = NSSize(width: 200, height: 120)
    let view = ActiveBorderView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
    view.occluders = [
        Box(x: 100, y: 0, width: 60, height: 120),
        Box(x: 140, y: 0, width: 60, height: 120),
    ]
    view.render(into: context.cgContext)
    test.check(view.maskDepth == 2, "a ring two windows cover sits under two masks")
    view.occluders = [Box(x: 140, y: 0, width: 60, height: 120)]
    view.render(into: context.cgContext)
    test.check(view.maskDepth == 1, "a window that moved away leaves one mask")
    view.occluders = []
    view.render(into: context.cgContext)
    test.check(
        view.maskDepth == 0,
        "a ring with nothing above it is under no mask, so no part of it stays hidden"
    )
}

private func ringClipRendering(_ test: inout SelfTest) {
    func render(
        _ occluders: [Box], colors: (String, String) = ("#ffffff", "#ffffff"), glow: Double = 0
    ) -> NSBitmapImageRep? {
        guard
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 200,
                pixelsHigh: 120,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ),
            let context = NSGraphicsContext(bitmapImageRep: rep)
        else { return nil }
        rep.size = NSSize(width: 200, height: 120)
        var border = Config.BorderConfig()
        border.activeColor = colors.0
        border.activeColorSecondary = colors.1
        border.activeAngle = 0
        let view = ActiveBorderView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        view.border = border
        view.glowColor = glow > 0 ? "#ffffff" : ""
        view.glow = glow
        view.occluders = occluders
        view.render(into: context.cgContext)
        return rep
    }
    func painted(_ rep: NSBitmapImageRep, x: Int, y: Int = 60) -> Bool {
        (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0
    }

    guard
        let clear = render([]),
        let covered = render([Box(x: 100, y: 0, width: 100, height: 120)]),
        let overlapping = render([
            Box(x: 100, y: 0, width: 60, height: 120),
            Box(x: 140, y: 0, width: 60, height: 120),
        ])
    else {
        test.check(false, "the ring renders into a bitmap")
        return
    }
    test.check(
        painted(clear, x: 1) && painted(clear, x: 198),
        "with nothing above the target, both edges of the ring are painted"
    )
    test.check(
        painted(covered, x: 1),
        "a window over the right half leaves the left edge painted"
    )
    test.check(
        !painted(covered, x: 198),
        "the right edge is not painted where a window covers it"
    )
    test.check(
        painted(overlapping, x: 1),
        "two windows over the right half leave the left edge painted"
    )
    test.check(
        !painted(overlapping, x: 120, y: 1),
        "the edge under the first of two windows alone is not painted"
    )
    test.check(
        !painted(overlapping, x: 150, y: 1),
        "the edge where two windows overlap is not painted"
    )
    test.check(
        !painted(overlapping, x: 190, y: 1),
        "the edge under the second of two windows alone is not painted"
    )

    guard
        let shaded = render([], colors: ("#ff0000", "#0000ff")),
        let left = shaded.colorAt(x: 1, y: 60),
        let right = shaded.colorAt(x: 198, y: 60)
    else {
        test.check(false, "the gradient ring renders into a bitmap")
        return
    }
    test.check(
        left.redComponent - left.blueComponent > 0.5,
        "the gradient begins at its first colour on the left edge"
    )
    test.check(
        right.blueComponent - right.redComponent > 0.5,
        "and ends at its second colour on the right edge"
    )

    let stops = BorderDrawing.gradientStops(
        from: BorderDrawing.color("#7aa2f7")!, to: BorderDrawing.color("#bb9af7")!, count: 5
    )
    if let middle = stops[2].color.components, stops.count == 5 {
        test.check(
            abs(stops[2].location - 0.5) < 0.001 && abs(middle[0] - (122 + 187) / 510) < 0.004,
            "the middle stop of a nine-point blend is the midpoint the drawing shows"
        )
    } else {
        test.check(false, "the gradient stops carry colour components")
    }

    // A window narrower than its corner diameter gets a ring that is a capsule, not a path
    // Core Graphics folds over itself. (Dec 18)
    if let small = BorderDrawing.BorderBand.of(
        Config.BorderConfig(), radius: 50, scale: 1,
        rect: CGRect(x: 0, y: 0, width: 20, height: 20)
    ) {
        test.check(
            small.outerRadius <= 10 && small.innerRadius <= Double(20 - 2 * Config.BorderConfig().size) / 2,
            "a corner radius past half the rect is clamped to it (outer \(small.outerRadius), inner \(small.innerRadius))"
        )
    } else {
        test.check(false, "fixture: a 20 pt window has a ring")
    }

    // The blend a layer draws from these ends reads, at any pixel, where the drawing's does.
    if let band = BorderDrawing.BorderBand.of(
        Config.BorderConfig(), radius: 10, scale: 1,
        rect: CGRect(x: 14, y: 14, width: 1250, height: 540)
    ) {
        let layer = CGRect(x: 0, y: 0, width: 1278, height: 568)
        let ends = band.gradientEnds(in: layer)
        let axis = CGPoint(x: band.end.x - band.start.x, y: band.end.y - band.start.y)
        let layerAxis = CGPoint(x: ends.end.x - ends.start.x, y: ends.end.y - ends.start.y)
        var worst: CGFloat = 0
        for x in stride(from: CGFloat(14), through: 1264, by: 125) {
            for y in stride(from: CGFloat(14), through: 554, by: 90) {
                let drawn = ((x - band.start.x) * axis.x + (y - band.start.y) * axis.y)
                    / (axis.x * axis.x + axis.y * axis.y)
                let unit = CGPoint(x: x / 1278 - ends.start.x, y: y / 568 - ends.start.y)
                let layered = (unit.x * layerAxis.x + unit.y * layerAxis.y)
                    / (layerAxis.x * layerAxis.x + layerAxis.y * layerAxis.y)
                worst = max(worst, abs(drawn - layered))
            }
        }
        test.check(worst < 1e-6, "a layer's blend sits where the drawing's does on a wide ring")
    }

    guard let inset = render([], glow: 14) else {
        test.check(false, "the ring with a glow renders into a bitmap")
        return
    }
    test.check(
        !painted(inset, x: 10) && painted(inset, x: 15) && painted(inset, x: 185)
            && !painted(inset, x: 190),
        "with a glow the ring sits glow pixels inside the view's edge"
    )
}

private final class FixtureDecorations: WindowDecorationObservation {
    var snapshotValue = WindowDecorationSnapshot()
    var factsValue = WindowDecorationFacts()
    private let frameLock = NSLock()
    private var storedFrames: [WindowId: Box] = [:]
    var frames: [WindowId: Box] {
        get { frameLock.withLock { storedFrames } }
        set { frameLock.withLock { storedFrames = newValue } }
    }
    var hovered: WindowId?
    var parked: (Box) -> Bool = { _ in false }
    var frameGate: ((WindowId) -> Void)?
    private(set) var hoverCalls = 0
    private(set) var handler: ((WindowDecorationEvent) -> Void)?

    var snapshot: WindowDecorationSnapshot {
        snapshotValue
    }

    func facts(for id: WindowId?) -> WindowDecorationFacts {
        factsValue
    }

    func hoverTarget(at point: Point?) -> WindowId? {
        hoverCalls += 1
        return hovered
    }

    func windowFrame(_ id: WindowId) -> Box? {
        frameGate?(id)
        return frames[id]
    }

    func isParked(_ frame: Box) -> Bool {
        parked(frame)
    }

    func interactionFrame() -> Box? {
        nil
    }

    func observe(_ handler: @escaping (WindowDecorationEvent) -> Void) {
        self.handler = handler
    }
}

private func fixtureSettings(_ section: [String: String] = [:]) -> ActiveBorderSettings {
    ActiveBorderSettings(PluginSettings.fixture(section, plugin: "active-border"))
}

private func fixtureController(_ decorations: FixtureDecorations) -> ActiveBorderController {
    ActiveBorderController(
        observations: decorations,
        config: Config(),
        settings: fixtureSettings()
    )
}

private func pollRules(_ test: inout SelfTest) {
    test.check(
        ActiveBorderController.pollStride(stableTicks: 0) == 6,
        "the first stable tick uses the 10 Hz rung"
    )
    test.check(
        ActiveBorderController.pollStride(stableTicks: 119) == 6,
        "just under 2 s of stillness stays on the 10 Hz rung"
    )
    test.check(
        ActiveBorderController.pollStride(stableTicks: 120) == 60,
        "the 2 s boundary steps up to the 1 Hz rung"
    )
    test.check(
        ActiveBorderController.pollStride(stableTicks: 599) == 60,
        "just under 10 s of stillness stays on the 1 Hz rung"
    )
    test.check(
        ActiveBorderController.pollStride(stableTicks: 600) == 300,
        "the 10 s boundary steps up to the 5 s rung"
    )
    test.check(
        ActiveBorderController.pollStride(stableTicks: 3_600) == 300,
        "a fully rested target rests on the 5 s rung"
    )

    var streak = 0
    var rungs: Set<Int> = []
    for _ in 0..<900 {
        streak = ActiveBorderController.nextStableTicks(current: streak, fast: false)
        rungs.insert(ActiveBorderController.pollStride(stableTicks: streak))
    }
    test.check(streak == 900, "an unbroken streak grows one tick at a time")
    test.check(rungs == [6, 60, 300], "an unbroken streak climbs all three rungs")
    test.check(
        ActiveBorderController.nextStableTicks(current: 900, fast: true) == 0,
        "a fast tick resets even a fully rested streak"
    )

    func fastGate(
        targetChanged: Bool = false,
        slideInFlight: Bool = false,
        applierBusy: Bool = false,
        dragActive: Bool = false,
        recentObservedChange: Bool = false,
        recentInput: Bool = false,
        freshFrameEvidence: Bool = false
    ) -> Bool {
        ActiveBorderController.fastPoll(
            targetChanged: targetChanged,
            slideInFlight: slideInFlight,
            applierBusy: applierBusy,
            dragActive: dragActive,
            recentObservedChange: recentObservedChange,
            recentInput: recentInput,
            freshFrameEvidence: freshFrameEvidence
        )
    }
    test.check(!fastGate(), "a quiet tick does not force a full-rate poll")
    test.check(fastGate(targetChanged: true), "a target change alone polls fast")
    test.check(fastGate(slideInFlight: true), "our own animation alone polls fast")
    test.check(fastGate(applierBusy: true), "pending frame writes alone poll fast")
    test.check(fastGate(dragActive: true), "an armed drag alone polls fast")
    test.check(fastGate(recentObservedChange: true), "recently observed motion alone polls fast")
    test.check(fastGate(recentInput: true), "fresh pointer input alone polls fast")
    test.check(fastGate(freshFrameEvidence: true), "fresh external frame evidence alone polls fast")

    test.check(
        !ActiveBorderController.evidenceIsFresh(notedAt: nil, now: 100),
        "no note means no evidence"
    )
    test.check(
        ActiveBorderController.evidenceIsFresh(notedAt: 100, now: 100.016),
        "a note one tick old is fresh"
    )
    test.check(
        ActiveBorderController.evidenceIsFresh(
            notedAt: 100,
            now: 100 + ActiveBorderController.evidenceTTL
        ),
        "a note exactly at the TTL boundary is still fresh"
    )
    test.check(
        !ActiveBorderController.evidenceIsFresh(
            notedAt: 100,
            now: 100 + ActiveBorderController.evidenceTTL + 0.001
        ),
        "a note past the TTL is stale"
    )
}

private func visibilityRules(_ test: inout SelfTest) {
    func facts(
        managed: Bool = true,
        overview: Bool = false,
        zen: Bool = false,
        foreign: Bool = false,
        retreat: Bool = false
    ) -> WindowDecorationFacts {
        WindowDecorationFacts(
            isManaged: managed,
            overviewOpen: overview,
            solitary: zen,
            focusedIsForeign: foreign,
            overlayRetreated: retreat
        )
    }
    func tracked(
        focused: WindowId? = 42,
        facts value: WindowDecorationFacts = facts(),
        panelMaximized: Bool = false,
        slideProxyActive: Bool = false,
        borderSize: Double = 2
    ) -> Bool {
        ActiveBorderController.shouldTrack(
            focused: focused,
            facts: value,
            snapshot: WindowDecorationSnapshot(
                panelMaximized: panelMaximized,
                slideProxyActive: slideProxyActive
            ),
            borderSize: borderSize
        )
    }

    for retreat in [false, true] {
        test.check(
            !tracked(facts: facts(retreat: retreat), slideProxyActive: !retreat),
            "query completion cannot resurrect a ring during slide or retreat"
        )
    }
    test.check(tracked(), "managed focused window with closed overview wears the ring")
    test.check(
        !tracked(facts: facts(foreign: true)),
        "foreign-Space focus hides the ring (stale-focus guard)"
    )
    test.check(!tracked(focused: nil, facts: facts(managed: false)), "no focused window means no ring")
    test.check(
        !tracked(facts: facts(overview: true)),
        "overview open hides the real-window ring (its panels draw their own)"
    )
    test.check(
        !tracked(borderSize: 0),
        "border_size = 0 disables the real-window ring (Hyprland semantics)"
    )
    test.check(
        !tracked(facts: facts(managed: false)),
        "unmanaged/foreign focus windows never wear the ring"
    )
    test.check(
        !tracked(panelMaximized: true),
        "maximized side panel covers the tiling — no ring may draw over it"
    )
    test.check(
        tracked(panelMaximized: false),
        "a docked (not maximized) panel leaves the ring alone"
    )
    test.check(
        !tracked(facts: facts(zen: true)),
        "the zen target wears no ring — the centered view IS the focus"
    )
    test.check(tracked(facts: facts(zen: false)), "a non-zen focused window keeps the ring")
}

private func hoverMemoRules(_ test: inout SelfTest) {
    let base = ActiveBorderController.HoverKey(
        point: Point(x: 300, y: 400),
        layoutGeneration: 7,
        frameEvidence: 2,
        panelOpen: false,
        panelSelected: nil,
        panelMaximized: false,
        workspaceRouting: 5,
        writesInFlight: false
    )
    test.check(
        ActiveBorderController.hoverCacheHit(key: base, cached: base),
        "hover memo: an identical key reuses the cached resolution"
    )
    test.check(
        !ActiveBorderController.hoverCacheHit(key: base, cached: nil),
        "hover memo: an empty cache never reuses"
    )

    func differs(_ key: ActiveBorderController.HoverKey, _ reason: String) {
        test.check(
            !ActiveBorderController.hoverCacheHit(key: key, cached: base),
            "hover memo: \(reason)"
        )
    }
    differs(
        ActiveBorderController.HoverKey(
            point: Point(x: 301, y: 400), layoutGeneration: 7, frameEvidence: 2,
            panelOpen: false, panelSelected: nil, panelMaximized: false,
            workspaceRouting: 5, writesInFlight: false
        ),
        "a moved pointer re-resolves"
    )
    differs(
        ActiveBorderController.HoverKey(
            point: Point(x: 300, y: 400), layoutGeneration: 8, frameEvidence: 2,
            panelOpen: false, panelSelected: nil, panelMaximized: false,
            workspaceRouting: 5, writesInFlight: false
        ),
        "a layout publication bump re-resolves"
    )
    differs(
        ActiveBorderController.HoverKey(
            point: Point(x: 300, y: 400), layoutGeneration: 7, frameEvidence: 3,
            panelOpen: false, panelSelected: nil, panelMaximized: false,
            workspaceRouting: 5, writesInFlight: false
        ),
        "a fresh external frame note re-resolves"
    )
    differs(
        ActiveBorderController.HoverKey(
            point: Point(x: 300, y: 400), layoutGeneration: 7, frameEvidence: 2,
            panelOpen: true, panelSelected: nil, panelMaximized: false,
            workspaceRouting: 5, writesInFlight: false
        ),
        "the panel opening re-resolves"
    )
    differs(
        ActiveBorderController.HoverKey(
            point: Point(x: 300, y: 400), layoutGeneration: 7, frameEvidence: 2,
            panelOpen: false, panelSelected: WindowId(99), panelMaximized: false,
            workspaceRouting: 5, writesInFlight: false
        ),
        "a panel slot switch re-resolves (slot switches publish nothing)"
    )
    differs(
        ActiveBorderController.HoverKey(
            point: Point(x: 300, y: 400), layoutGeneration: 7, frameEvidence: 2,
            panelOpen: false, panelSelected: nil, panelMaximized: true,
            workspaceRouting: 5, writesInFlight: false
        ),
        "the panel maximize flag re-resolves"
    )
    differs(
        ActiveBorderController.HoverKey(
            point: Point(x: 300, y: 400), layoutGeneration: 7, frameEvidence: 2,
            panelOpen: false, panelSelected: nil, panelMaximized: false,
            workspaceRouting: 6, writesInFlight: false
        ),
        "an active workspace switch re-resolves"
    )
    differs(
        ActiveBorderController.HoverKey(
            point: Point(x: 300, y: 400), layoutGeneration: 7, frameEvidence: 2,
            panelOpen: false, panelSelected: nil, panelMaximized: false,
            workspaceRouting: 5, writesInFlight: true
        ),
        "frame writes in flight re-resolve (retry landings)"
    )

    let decorations = FixtureDecorations()
    decorations.snapshotValue = WindowDecorationSnapshot(
        layoutGeneration: 7,
        layoutBoxes: [
            10: Box(x: 8, y: 8, width: 488, height: 784),
            11: Box(x: 504, y: 8, width: 488, height: 784),
        ]
    )
    decorations.hovered = 10
    let controller = fixtureController(decorations)
    let pointer = Point(x: 300, y: 400)

    test.check(
        controller.hoverTarget(at: pointer, snapshot: decorations.snapshot) == 10,
        "hover memo: the first resolution answers the window under the pointer"
    )
    let missesAfterFirst = controller.hoverMemoMisses
    test.check(
        controller.hoverTarget(at: pointer, snapshot: decorations.snapshot) == 10
            && controller.hoverMemoHits == 1,
        "hover memo: an unchanged key reuses the cached resolution instead of re-resolving"
    )
    test.check(
        controller.hoverMemoMisses == missesAfterFirst,
        "hover memo: the reuse path performs no re-resolution"
    )

    decorations.snapshotValue = WindowDecorationSnapshot(
        layoutGeneration: 8,
        layoutBoxes: decorations.snapshotValue.layoutBoxes
    )
    decorations.hovered = 11
    test.check(
        controller.hoverTarget(at: pointer, snapshot: decorations.snapshot) == 11,
        "hover memo: a layout generation bump never returns the stale target"
    )
    test.check(
        controller.hoverMemoMisses == missesAfterFirst + 1,
        "hover memo: the generation bump re-resolved exactly once"
    )

    controller.noteExternalFrameChange(11)
    let hitsBeforeEvidence = controller.hoverMemoHits
    _ = controller.hoverTarget(at: pointer, snapshot: decorations.snapshot)
    test.check(
        controller.hoverMemoHits == hitsBeforeEvidence
            && controller.hoverMemoMisses == missesAfterFirst + 2,
        "hover memo: a fresh external frame note re-resolves"
    )
}

private func ringDecisionRules(_ test: inout SelfTest) {
    test.check(
        ActiveBorderController.ringTarget(dragging: nil, hovered: 5, focused: 9) == 5,
        "ring target: the hovered window outranks the focused window"
    )
    test.check(
        ActiveBorderController.ringTarget(dragging: nil, hovered: nil, focused: 9) == 9,
        "ring target: no hover falls back to AX focus (pointer on empty desktop)"
    )
    test.check(
        ActiveBorderController.ringTarget(dragging: nil, hovered: nil, focused: nil) == nil,
        "ring target: nothing to track means no ring"
    )
    test.check(
        ActiveBorderController.ringTarget(dragging: 7, hovered: 5, focused: 9) == 7,
        "ring target: the dragged window outranks the window under the pointer"
    )
    test.check(
        ActiveBorderController.ringTarget(dragging: 7, hovered: nil, focused: nil) == 7,
        "ring target: a dragged window rings with no hover and no AX focus"
    )

    let idle = FixtureDecorations()
    idle.snapshotValue = WindowDecorationSnapshot(focusedWindowID: 9)
    idle.hovered = 5
    let idleController = fixtureController(idle)
    test.check(
        idleController.resolvedTarget(snapshot: idle.snapshot) == 5
            && idle.hoverCalls == 1,
        "ring target: an idle pointer hit tests the window under it"
    )

    let moving = FixtureDecorations()
    moving.snapshotValue = WindowDecorationSnapshot(focusedWindowID: 9, draggingWindow: 7)
    moving.hovered = 5
    let movingController = fixtureController(moving)
    test.check(
        movingController.resolvedTarget(snapshot: moving.snapshot) == 7
            && moving.hoverCalls == 0,
        "ring target: an armed drag rings the dragged window and never hit tests"
    )
}

private func replyGateRules(_ test: inout SelfTest) {
    test.check(
        ActiveBorderController.replyPlacesRing(
            stopped: false, targetIsCurrent: true, trackable: true
        ),
        "reply: a current, trackable target places the ring while running"
    )
    test.check(
        !ActiveBorderController.replyPlacesRing(
            stopped: false, targetIsCurrent: false, trackable: true
        ),
        "reply: a window that is no longer the target never places"
    )
    test.check(
        !ActiveBorderController.replyPlacesRing(
            stopped: false, targetIsCurrent: true, trackable: false
        ),
        "reply: an untrackable target never places (overview, maximize, zen, foreign)"
    )
    test.check(
        !ActiveBorderController.replyPlacesRing(
            stopped: true, targetIsCurrent: true, trackable: true
        ),
        "reply: a stopped controller's reply never places the ring"
    )

    guard !NSScreen.screens.isEmpty else { return }
    let first: WindowId = 998_061, second: WindowId = 998_062
    let screen = Box(x: 100_000, y: 0, width: 1000, height: 800)
    let monitor = MonitorInfo(id: 901, workArea: screen, frame: screen)
    let boxA = Box(x: 100_100, y: 100, width: 400, height: 400)
    let boxB = Box(x: 100_500, y: 300, width: 400, height: 400)
    let decorations = FixtureDecorations()
    decorations.snapshotValue = WindowDecorationSnapshot(
        monitors: [monitor], focusedWindowID: first, layoutGeneration: 1, layoutBoxes: [first: boxA, second: boxB]
    )
    decorations.factsValue = WindowDecorationFacts(isManaged: true, cornerRadius: 10, layoutBox: boxA)
    decorations.frames = [first: boxA, second: boxB]
    let parkedA = DispatchSemaphore(value: 0), releaseA = DispatchSemaphore(value: 0)
    let parkedB = DispatchSemaphore(value: 0), releaseB = DispatchSemaphore(value: 0)
    decorations.frameGate = { id in
        let (parked, release) = id == first ? (parkedA, releaseA) : (parkedB, releaseB)
        parked.signal()
        _ = release.wait(timeout: .now() + 10)
    }
    let controller = ActiveBorderController(
        observations: decorations, config: Config(), settings: fixtureSettings()
    )
    controller.start()
    defer { controller.stop() }
    func drained(until parked: DispatchSemaphore) -> Bool {
        let deadline = DispatchTime.now() + 2
        while DispatchTime.now() < deadline {
            if parked.wait(timeout: .now()) == .success { return true }
            controller.tick()
            SelfTest.drainMainQueue()
        }
        return false
    }
    let aQueried = drained(until: parkedA)
    let aRing = controller.shownPanelFrame
    test.check(
        aQueried && aRing != nil,
        "late reply: the first target's ring shows from the layout while its query is out"
    )
    decorations.snapshotValue = WindowDecorationSnapshot(
        monitors: [monitor], focusedWindowID: second, layoutGeneration: 2,
        layoutBoxes: [first: boxA, second: boxB]
    )
    controller.tick()
    let bRing = controller.shownPanelFrame
    test.check(
        bRing != nil && bRing != aRing,
        "late reply: the new target's ring shows while the old query is still out"
    )
    releaseA.signal()
    let bQueried = drained(until: parkedB)
    test.check(
        bQueried && controller.shownPanelFrame == bRing,
        "late reply: the old target's late reply leaves the new target's ring on screen (shown \(controller.shownPanelFrame.map { "\($0)" } ?? "nil"), wanted \(bRing.map { "\($0)" } ?? "nil"))"
    )
    releaseB.signal()
    SelfTest.drainMainQueue()
}

private func placementFrameRules(_ test: inout SelfTest) {
    let queried = Box(x: 10, y: 10, width: 400, height: 700)
    let layout = Box(x: 0, y: 0, width: 500, height: 800)
    let engineFrame = Box(x: 200, y: 10, width: 400, height: 700)

    test.check(
        ActiveBorderController.placementFrame(
            queried: queried, engineOwnsMotion: false, engineFrame: nil,
            targetChanged: false, layout: layout
        ) == queried,
        "placement: the steady state keeps the queried frame"
    )
    test.check(
        ActiveBorderController.placementFrame(
            queried: nil, engineOwnsMotion: false, engineFrame: nil,
            targetChanged: true, layout: layout
        ) == layout,
        "placement: a fresh target stands in at the layout box"
    )
    test.check(
        ActiveBorderController.placementFrame(
            queried: nil, engineOwnsMotion: false, engineFrame: nil,
            targetChanged: false, layout: layout
        ) == nil,
        "placement: an unchanged target never substitutes the layout box"
    )
    test.check(
        ActiveBorderController.placementFrame(
            queried: queried, engineOwnsMotion: true, engineFrame: engineFrame,
            targetChanged: false, layout: layout
        ) == engineFrame,
        "placement: engine-owned motion places the dispatched frame"
    )
    test.check(
        ActiveBorderController.placementFrame(
            queried: queried, engineOwnsMotion: true, engineFrame: nil,
            targetChanged: false, layout: layout
        ) == queried,
        "placement: engine-owned motion with no dispatched frame falls to the query, not a re-query"
    )
    test.check(
        ActiveBorderController.placementFrame(
            queried: queried, engineOwnsMotion: false, engineFrame: engineFrame,
            targetChanged: false, layout: layout
        ) == queried,
        "placement: foreign motion tracks the async query — never a synchronous refresh on main"
    )
    test.check(
        ActiveBorderController.placementFrame(
            queried: nil, engineOwnsMotion: false, engineFrame: engineFrame,
            targetChanged: true, layout: layout
        ) == layout,
        "placement: a failed query stands in at the layout box instead of hiding"
    )

    let stale = Box(x: 8, y: 47, width: 1694, height: 1058)
    let latest = Box(x: 8, y: 960, width: 1694, height: 1058)
    test.check(
        ActiveBorderController.placementFrame(
            queried: stale, engineOwnsMotion: true, engineFrame: latest,
            targetChanged: false, layout: nil
        ) == latest,
        "live animation discards a stale async border frame"
    )
    test.check(
        ActiveBorderController.placementFrame(
            queried: stale, engineOwnsMotion: false, engineFrame: nil,
            targetChanged: false, layout: nil
        ) == stale,
        "stable border uses the completed async query"
    )
}

private func outsideFrameRules(_ test: inout SelfTest) {
    test.check(
        ActiveBorderController.outsideBorderFrame(
            window: Box(x: 100, y: 100, width: 800, height: 600),
            borderSize: 3
        ) == Box(x: 97, y: 97, width: 806, height: 606),
        "active border expands outside without covering window content"
    )
    test.check(
        ActiveBorderController.outsideBorderFrame(
            window: Box(x: 100, y: 100, width: 800, height: 600),
            borderSize: 3,
            glowRadius: 10
        ) == Box(x: 87, y: 87, width: 826, height: 626),
        "an enabled glow halo expands the panel by its blur radius so the halo is not clipped"
    )
}

private func onScreenRules(_ test: inout SelfTest) {
    let main = Box(x: 0, y: 0, width: 2560, height: 1664)
    let above = Box(x: 2560, y: -496, width: 2560, height: 1440)
    let screens = [main, above]

    let free = Box(x: 997, y: 602, width: 406, height: 306)
    test.check(
        ActiveBorderController.onScreen(free, screens: screens, inset: 0) == free,
        "a ring that lies inside the screens keeps its frame"
    )
    test.check(
        ActiveBorderController.onScreen(Box(x: -3, y: 200, width: 406, height: 306), screens: screens, inset: 0)
            == Box(x: 0, y: 200, width: 403, height: 306),
        "a window flush with the screen's left edge has its ring inside that edge"
    )
    test.check(
        ActiveBorderController.onScreen(Box(x: 100, y: -3, width: 406, height: 306), screens: screens, inset: 0)
            == Box(x: 100, y: 0, width: 406, height: 303),
        "a window flush with the screen's top edge has its ring inside that edge"
    )
    test.check(
        ActiveBorderController.onScreen(Box(x: 2157, y: 1357, width: 406, height: 310), screens: screens, inset: 0)
            == Box(x: 2157, y: 1357, width: 403, height: 307),
        "a window flush with the screen's right and bottom edges has its ring inside both"
    )
    test.check(
        ActiveBorderController.onScreen(Box(x: 2557, y: -499, width: 406, height: 306), screens: screens, inset: 0)
            == Box(x: 2560, y: -496, width: 403, height: 303),
        "a window at the corner of a second screen has its ring inside that screen's edges"
    )
    test.check(
        ActiveBorderController.onScreen(Box(x: -13, y: 217, width: 426, height: 326), screens: screens, inset: 10)
            == Box(x: -10, y: 217, width: 423, height: 326),
        "with a glow the ring's edge is the window's edge and only the glow leaves the screen"
    )
    test.check(
        ActiveBorderController.onScreen(Box(x: -3, y: -3, width: 2566, height: 1670), screens: screens, inset: 0)
            == main,
        "a window larger than the screen has its ring along the screen's edges"
    )
    let off = Box(x: -500, y: 200, width: 100, height: 100)
    test.check(
        ActiveBorderController.onScreen(off, screens: screens, inset: 0) == off,
        "a ring on no screen keeps its frame"
    )
}

private func glowRules(_ test: inout SelfTest) {
    let defaults = fixtureSettings()
    test.check(defaults.glowColor.isEmpty, "glow is off by default (empty color)")
    test.check(test.near(defaults.glowRadius, 10), "default glow radius matches JankyBorders' 10")
    test.check(ActiveBorderController.glowRadius(defaults) == 0, "the default halo has no radius")

    let configured = PluginSettings.fixture(
        ["glow-color": "\"#7aa2f7\"", "glow-radius": "12"],
        plugin: "active-border"
    )
    let parsed = ActiveBorderSettings(configured)
    test.check(parsed.glowColor == "#7aa2f7", "[plugin.active-border] glow-color parses")
    test.check(test.near(parsed.glowRadius, 12), "[plugin.active-border] glow-radius parses")
    test.check(configured.issues.isEmpty, "the moved glow keys parse with no issue")

    var zeroRadius = PluginSettings.fixture(["glow-color": "\"#7aa2f7\"", "glow-radius": "0"])
    test.check(
        ActiveBorderController.glowRadius(ActiveBorderSettings(zeroRadius)) == 0,
        "a zero glow radius collapses the halo padding"
    )

    let malformed = PluginSettings.fixture(["glow-color": "\"nope\""], plugin: "active-border")
    let rejectedColor = ActiveBorderSettings(malformed)
    test.check(
        rejectedColor.glowColor.isEmpty && malformed.issues.count == 1,
        "a malformed glow color is reported and keeps the default"
    )

    zeroRadius = PluginSettings.fixture(["glow-radius": "-1"], plugin: "active-border")
    let rejectedRadius = ActiveBorderSettings(zeroRadius)
    test.check(
        test.near(rejectedRadius.glowRadius, 10) && zeroRadius.issues.count == 1,
        "a negative glow radius is reported and keeps the default"
    )
}

private func ringFrameRules(_ test: inout SelfTest) {
    let monitors = [
        MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 38, width: 1000, height: 762),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        ),
    ]

    let visible = Box(x: 100, y: 100, width: 800, height: 600)
    test.check(
        ActiveBorderController.ringFrame(visible, monitors: monitors, isParked: { _ in false }) != nil,
        "an on-screen focused frame rings"
    )
    test.check(
        ActiveBorderController.ringFrame(
            Box(x: -999, y: 799, width: 800, height: 600),
            monitors: monitors,
            isParked: { _ in true }
        ) == nil,
        "a parked corner frame hides the ring (1pt sliver)"
    )
    let slidingOff = Box(x: 100, y: 799, width: 800, height: 600)
    test.check(
        ActiveBorderController.ringFrame(slidingOff, monitors: monitors, isParked: { _ in false }) == nil,
        "a frame barely intersecting the monitor hides the ring"
    )
    let mostlyOff = Box(x: -790, y: 100, width: 800, height: 600)
    test.check(
        ActiveBorderController.ringFrame(mostlyOff, monitors: monitors, isParked: { _ in false }) == nil,
        "a frame with only a narrow on-screen slice hides the ring"
    )
    let partlyVisible = Box(x: -750, y: 100, width: 800, height: 600)
    test.check(
        ActiveBorderController.ringFrame(partlyVisible, monitors: monitors, isParked: { _ in false }) != nil,
        "a partially clipped frame keeps its ring like Hyprland's window border"
    )
    let mostlyOn = Box(x: -10, y: 100, width: 800, height: 600)
    test.check(
        ActiveBorderController.ringFrame(mostlyOn, monitors: monitors, isParked: { _ in false }) != nil,
        "a frame substantially on-screen still rings"
    )
}

/// Deterministic replay of the ring's poll loop for `--bench-ring`. Every gate it
/// consults is the shipped one from ActiveBorderRules.swift; only the environment
/// around them is synthetic: display refresh, notification cadence, AX round trip,
/// pointer motion, and the drag signals.
public enum RingReplay {
    public struct Options {
        public var refresh: Int = 60
        public var notifyMS: Double = 115
        public var notifyJitterMS: Double = 0
        public var axMS: Double = 5
        public var axJitterMS: Double = 0
        public var seconds: Double = 4
        public var seed: UInt64 = 1
        public init() {}
    }

    public struct Result {
        /// Age of the shown frame in ms, one entry per display tick that had a ring.
        public var agesMS: [Double] = []
        public var ticks = 0
        public var queries = 0
        public var strideRejects = 0
        public var placements = 0
        public var redraws = 0
        public init() {}

        /// Nearest rank, the convention the other benches print.
        public func percentileMS(_ percent: Int) -> Double {
            guard !agesMS.isEmpty else { return 0 }
            let ordered = agesMS.sorted()
            return ordered[min(ordered.count - 1, ordered.count * percent / 100)]
        }

        public var maxMS: Double { agesMS.max() ?? 0 }
        public var queryRate: Double { ticks == 0 ? 0 : Double(queries) / Double(ticks) }
        public var strideRejectRate: Double { ticks == 0 ? 0 : Double(strideRejects) / Double(ticks) }
    }

    /// The window advances one point every 8 ms, so a point of position error is
    /// 8 ms of age.
    static let motionStep: CFAbsoluteTime = 0.008
    static let windowWidth = 800.0
    static let windowHeight = 600.0

    public static func run(_ options: Options) -> Result {
        var result = Result()
        let frame = 1.0 / Double(max(options.refresh, 1))
        let end = max(options.seconds, 0)
        var random = RingReplayRandom(seed: options.seed)

        func position(at time: CFAbsoluteTime) -> Double {
            (time / motionStep).rounded(.down)
        }
        func asSeconds(_ milliseconds: Double) -> CFAbsoluteTime { milliseconds / 1000 }

        var time: CFAbsoluteTime = 0
        var nextNotifyAt: CFAbsoluteTime = 0
        var evidenceAt: CFAbsoluteTime?
        var lastInputAt: CFAbsoluteTime?
        var dragActive = false
        var lastChangeAt = -CFAbsoluteTime.greatestFiniteMagnitude
        var stableTicks = 0
        var queryInFlight = false
        var reply: (arrival: CFAbsoluteTime, sample: Double)?
        var shown: Box?
        var drawn: ActiveBorderController.DrawKey?

        while time < end {
            result.ticks += 1
            while nextNotifyAt <= time {
                evidenceAt = nextNotifyAt
                dragActive = true
                nextNotifyAt += max(
                    0.0001,
                    asSeconds(options.notifyMS + random.symmetric(options.notifyJitterMS))
                )
            }
            // The pointer travels with the window, so input stays fresh while the drag is armed.
            if dragActive { lastInputAt = position(at: time) * motionStep }

            if let pending = reply, pending.arrival <= time {
                reply = nil
                queryInFlight = false
                let placed = ActiveBorderController.placementFrame(
                    queried: Box(
                        x: pending.sample,
                        y: 0,
                        width: windowWidth,
                        height: windowHeight
                    ),
                    engineOwnsMotion: false,
                    engineFrame: nil,
                    targetChanged: shown == nil,
                    layout: nil
                )
                if let placed {
                    if shown?.x != placed.x { lastChangeAt = time }
                    shown = placed
                    result.placements += 1
                    let key = ActiveBorderController.drawKey(
                        screenRect: NSRect(
                            x: placed.x, y: 0, width: placed.width, height: placed.height),
                        radius: 10,
                        glow: 0,
                        glowColor: "",
                        border: Config.BorderConfig()
                    )
                    if ActiveBorderController.redrawNeeded(drawn: drawn, now: key) {
                        drawn = key
                        result.redraws += 1
                    }
                }
            }

            if let shown {
                result.agesMS.append((position(at: time) - shown.x) * motionStep * 1000)
            }

            let fast = ActiveBorderController.fastPoll(
                targetChanged: result.ticks == 1,
                slideInFlight: false,
                applierBusy: false,
                dragActive: dragActive,
                recentObservedChange: time - lastChangeAt < ActiveBorderController.changeHold,
                recentInput: lastInputAt.map { time - $0 < ActiveBorderController.changeHold } == true,
                freshFrameEvidence: ActiveBorderController.evidenceIsFresh(
                    notedAt: evidenceAt,
                    now: time
                )
            )
            stableTicks = ActiveBorderController.nextStableTicks(current: stableTicks, fast: fast)
            guard fast || stableTicks % ActiveBorderController.pollStride(stableTicks: stableTicks) == 0
            else {
                result.strideRejects += 1
                time += frame
                continue
            }
            guard !queryInFlight else {
                time += frame
                continue
            }
            result.queries += 1
            queryInFlight = true
            reply = (
                arrival: time + max(0, asSeconds(options.axMS + random.symmetric(options.axJitterMS))),
                sample: position(at: time)
            )
            time += frame
        }
        return result
    }
}

/// SplitMix64. A seed replays one timeline, so a change in the numbers is a change
/// in the gates and not in the environment.
struct RingReplayRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func symmetric(_ magnitude: Double) -> Double {
        guard magnitude > 0 else { return 0 }
        let unit = Double(next() >> 11) / Double(1 << 53)
        return (unit * 2 - 1) * magnitude
    }
}

private func ringReplayRules(_ test: inout SelfTest) {
    func replay(
        refresh: Int = 60,
        notifyMS: Double = 115,
        axMS: Double = 5,
        axJitterMS: Double = 0,
        seconds: Double = 2,
        seed: UInt64 = 7
    ) -> RingReplay.Result {
        var options = RingReplay.Options()
        options.refresh = refresh
        options.notifyMS = notifyMS
        options.axMS = axMS
        options.axJitterMS = axJitterMS
        options.seconds = seconds
        options.seed = seed
        return RingReplay.run(options)
    }

    let quickFrame = replay(refresh: 120, axMS: 5)
    let slowFrame = replay(refresh: 60, axMS: 5)
    test.check(
        quickFrame.percentileMS(50) < slowFrame.percentileMS(50),
        "a faster display lowers the frame age (120 Hz p50 \(quickFrame.percentileMS(50))ms vs 60 Hz p50 \(slowFrame.percentileMS(50))ms)"
    )

    let farAX = replay(refresh: 60, axMS: 40)
    test.check(
        farAX.percentileMS(50) > slowFrame.percentileMS(50),
        "a slower AX reply raises the frame age (ax 40 p50 \(farAX.percentileMS(50))ms vs ax 5 p50 \(slowFrame.percentileMS(50))ms)"
    )

    let denseNotify = replay(refresh: 60, notifyMS: 8, axMS: 5)
    let sparseNotify = replay(refresh: 60, notifyMS: 500, axMS: 5)
    test.check(
        sparseNotify.percentileMS(50) == denseNotify.percentileMS(50),
        "the notification cadence does not move the age while the armed drag keeps the gate open (8 ms p50 \(denseNotify.percentileMS(50))ms vs 500 ms p50 \(sparseNotify.percentileMS(50))ms)"
    )

    test.check(
        denseNotify.strideRejects == 0,
        "an armed drag never falls to the stride rung"
    )

    // The replay drags one window of a fixed shape, so the ring's bitmap is
    // rasterized once and every later placement moves it.
    test.check(
        slowFrame.redraws == 1,
        "a drag that never resizes the ring repaints it once (repaints \(slowFrame.redraws) over \(slowFrame.placements) placements)"
    )

    // The cap allows one extra query: the first tick queries at once, and a reply
    // lands on the next display frame rather than the moment it arrives.
    let flightAXMS = 40.0
    let flight = replay(refresh: 240, notifyMS: 8, axMS: flightAXMS, seconds: 4)
    test.check(
        Double(flight.queries) <= 4 * 1000 / flightAXMS + 1,
        "single flight caps queries at one per AX round trip (ax 40 issued \(flight.queries) queries in 4 s)"
    )
    let quickerFlight = replay(refresh: 240, notifyMS: 8, axMS: flightAXMS / 2, seconds: 4)
    test.check(
        quickerFlight.queries > flight.queries,
        "halving the AX round trip raises the query rate (\(quickerFlight.queries) vs \(flight.queries) in 4 s)"
    )

    let instantReply = replay(refresh: 60, notifyMS: 8, axMS: 0, seconds: 2)
    test.check(
        instantReply.percentileMS(50) >= 16 && instantReply.percentileMS(50) <= 24,
        "a reply that arrives at once still shows a frame one display refresh old (p50 \(instantReply.percentileMS(50))ms)"
    )

    let seeded = replay(refresh: 60, axMS: 40, axJitterMS: 15, seconds: 2, seed: 3)
    let seededAgain = replay(refresh: 60, axMS: 40, axJitterMS: 15, seconds: 2, seed: 3)
    let otherSeed = replay(refresh: 60, axMS: 40, axJitterMS: 15, seconds: 2, seed: 4)
    test.check(seeded.agesMS == seededAgain.agesMS, "the same seed replays the same timeline")
    test.check(seeded.agesMS != otherSeed.agesMS, "another seed jitters the timeline")
}

private func cornerBitmap(width: Int, height: Int, radius: Double) -> CornerScanBitmap {
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for x in 0..<width {
        for y in 0..<height {
            let cx: Double? = Double(x) < radius
                ? radius
                : (Double(x) >= Double(width) - radius ? Double(width) - radius : nil)
            let cy: Double? = Double(y) < radius
                ? radius
                : (Double(y) >= Double(height) - radius ? Double(height) - radius : nil)
            guard let cx, let cy else { continue }
            let dx = Double(x) - cx
            let dy = Double(y) - cy
            if dx * dx + dy * dy > radius * radius {
                pixels[(y * width + x) * 4 + 3] = 0
            }
        }
    }
    return CornerScanBitmap(width: width, height: height, pixels: pixels)
}

private func cornerMeasurementEstimates(_ test: inout SelfTest) {
    let rounded = cornerBitmap(width: 240, height: 240, radius: 40)
    let estimate = CornerMeasurement.estimateRadius(rounded)
    test.check(estimate != nil, "rounded-corner bitmap yields an estimate")
    if let estimate {
        test.check(abs(estimate - 40) <= 1.5, "rounded corner estimate is within 1.5 pt (got \(estimate))")
    }

    let sharp = CornerScanBitmap(
        width: 100,
        height: 100,
        pixels: [UInt8](repeating: 255, count: 100 * 100 * 4)
    )
    test.check(
        CornerMeasurement.estimateRadius(sharp) == 0,
        "fully opaque bitmap measures as sharp (0)"
    )

    let retina = cornerBitmap(width: 480, height: 480, radius: 80)
    let points = CornerMeasurement.estimateRadius(retina, pixelsPerPoint: 2)
    test.check(points != nil, "retina bitmap yields an estimate")
    if let points {
        test.check(abs(points - 40) <= 1.5, "retina estimate converts px to points (got \(points))")
    }
}

// The diagnostics bench that sets the layered ring beside a drawn one reaches the view through
// these: the nix build compiles plugins without testing, so a bench cannot import one for it.
extension Feature {
    /// A panel that shows the ring the way the daemon does, around a target the size of the panel.
    public static func ringLayersPanel(
        border: Config.BorderConfig, radius: Double, glowColor: String, glow: Double, occluders: [Box]
    ) -> NSPanel {
        let view = ActiveBorderView(frame: .zero)
        view.border = border
        view.radius = radius
        view.glowColor = glowColor
        view.glow = glow
        view.occluders = occluders
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = ActiveBorderController.ringWindowLevel
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = view
        return panel
    }

    /// The ring as the controller places it around a window the caller shows, for a bench that
    /// looks at it on screen. The controller asks this fixture what it would ask the engine; the
    /// windows above the target it reads from the window server, by `window`.
    public final class RingFixture {
        private let decorations: FixtureDecorations
        private let controller: ActiveBorderController

        /// `glow` is the blur radius the panel reserves around the ring; the ring itself does not
        /// move with it.
        public init(window: WindowId, frame: Box, glow: Double = 0) {
            let decorations = FixtureDecorations()
            decorations.snapshotValue = WindowDecorationSnapshot(
                monitors: MonitorInfo.all(),
                focusedWindowID: window,
                layoutGeneration: 1,
                layoutBoxes: [window: frame]
            )
            decorations.factsValue = WindowDecorationFacts(
                isManaged: true, cornerRadius: 10, layoutBox: frame
            )
            decorations.frames = [window: frame]
            self.decorations = decorations
            controller = ActiveBorderController(
                observations: decorations, config: Config(),
                settings: glow > 0
                    ? fixtureSettings(["glow-color": "\"#7aa2f7aa\"", "glow-radius": String(glow)])
                    : fixtureSettings()
            )
        }

        public func start() { controller.start() }
        public func stop() { controller.stop() }

        /// Moves the target. The controller reads the new frame at its next poll.
        public func move(_ frame: Box) {
            decorations.frames = [decorations.snapshotValue.focusedWindowID ?? 0: frame]
        }

        /// What Core Animation says about the ring's two layers right now: the paths they hold,
        /// the paths they show, and the animations in flight. A ring that appears progressively
        /// is a `path` animation between the two.
        public struct LayerState {
            public var layer: String
            public var model: String
            public var shown: String
            public var animations: [String]
        }

        public func layerStates() -> [LayerState] {
            guard let view = controller.panelContent as? ActiveBorderView else { return [] }
            var states: [LayerState] = []
            for (name, layer) in [("band", view.band as CALayer), ("fill", view.fill as CALayer)] {
                let model = (layer as? CAShapeLayer)?.path.map(describe) ?? "-"
                let shown = (layer.presentation() as? CAShapeLayer)?.path.map(describe) ?? "-"
                states.append(
                    LayerState(
                        layer: name, model: model, shown: shown,
                        animations: (layer.animationKeys() ?? []).sorted()
                    )
                )
            }
            return states
        }

        private func describe(_ path: CGPath) -> String {
            let box = path.boundingBoxOfPath
            return String(
                format: "%.0f,%.0f %.0fx%.0f", box.minX, box.minY, box.width, box.height
            )
        }

        /// The glow the ring is drawn with, as a reload from the settings file would set it.
        public func setGlow(_ radius: Double) {
            controller.reload(
                config: Config(),
                settings: radius > 0
                    ? fixtureSettings(["glow-color": "\"#7aa2f7aa\"", "glow-radius": String(radius)])
                    : fixtureSettings()
            )
        }

        /// The ring's panel on screen, in AppKit's coordinates; nil while the ring is hidden.
        public func panelFrame() -> NSRect? { controller.shownPanelFrame }
    }

    /// Paints the layered ring into a bitmap context. Core Animation's bitmap path leaves the
    /// glow out.
    public static func paintRingLayers(
        into context: CGContext, bounds: CGRect, border: Config.BorderConfig, radius: Double,
        glowColor: String, glow: Double, occluders: [Box]
    ) {
        let view = ActiveBorderView(frame: bounds)
        view.border = border
        view.radius = radius
        view.glowColor = glowColor
        view.glow = glow
        view.occluders = occluders
        view.render(into: context)
    }
}

func styleMemoRules(_ test: inout SelfTest) {
    // A drag or a resize lays the ring out for every frame; the gradient and the glow were built
    // each time, though the colours had not changed (Dec 18).
    #if DEBUG
    let view = ActiveBorderView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    view.updateLayer()
    view.setFrameSize(NSSize(width: 420, height: 300))
    view.updateLayer()
    view.occluders = [Box(x: 0, y: 0, width: 50, height: 50)]
    view.updateLayer()
    test.check(view.styleBuilds == 2, "a layout of the same style builds no gradient (builds \(view.styleBuilds), the first layout's two)")
    view.glow = 8
    view.updateLayer()
    test.check(view.styleBuilds == 3, "a changed glow builds the glow again, not the gradient (builds \(view.styleBuilds))")
    #endif
}

/// What one layout of the ring's layer tree costs as a window drags or resizes: the same style
/// laid out again, a bounds change, and a style change.
enum BenchBorderLayout {
    static func run(_ arguments: [String]) -> Int32 {
        var iterations = 20000
        if let flag = arguments.firstIndex(of: "--iterations"), arguments.count > flag + 1,
            let value = Int(arguments[flag + 1]), value > 0
        {
            iterations = value
        }
        let view = ActiveBorderView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        view.glow = 6
        view.glowColor = "#ff0000aa"
        view.occluders = [Box(x: 10, y: 10, width: 100, height: 100), Box(x: 500, y: 400, width: 120, height: 80)]
        func micros(_ body: (Int) -> Void) -> Double {
            for index in 0..<2000 { body(index) }
            let started = CFAbsoluteTimeGetCurrent()
            for index in 0..<iterations { body(index) }
            return (CFAbsoluteTimeGetCurrent() - started) / Double(iterations) * 1e6
        }
        let same = micros { _ in view.updateLayer() }
        let resized = micros { index in
            view.setFrameSize(NSSize(width: 800 + index % 7, height: 600))
            view.updateLayer()
        }
        let restyled = micros { index in
            view.glow = index.isMultiple(of: 2) ? 6 : 8
            view.updateLayer()
        }
        view.setFrameSize(NSSize(width: 800, height: 600))
        view.glow = 6
        print(
            String(
                format: "border-layout iterations=%d occluders=2 same-style=%.2fus resized=%.2fus style-changed=%.2fus errors=0",
                iterations, same, resized, restyled
            )
        )
        return 0
    }
}

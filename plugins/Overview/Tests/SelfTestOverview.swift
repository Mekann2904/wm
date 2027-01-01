@testable import Overview
import AppKit
import CoreGraphics
import Foundation
import WmCore
import WmSelfTests

import WmWidgets
// The overview's rules on a kernel that has no overview of its own: the feature claims the
// role on a real engine and its coordinator is driven the way the daemon drives it; the rest
// are pure.
extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in openRules(&test) },
        { test in selectionRules(&test) },
        { test in crossDisplayRules(&test) },
        { test in reAnchorRules(&test) },
        { test in configurationRules(&test) },
        { test in lifecycleRules(&test) },
        { test in commandRules(&test) },
        { test in centeredSlotRules(&test) },
        { test in appearanceRules(&test) },
        { test in revealGateRules(&test) },
        { test in backdropRules(&test) },
        { test in backdropCacheRules(&test) },
        { test in dragGestureRules(&test) },
        { test in coverHandoffRules(&test) },
        { test in revealWaitsForThePicturesOfTheOpen(&test) },
        { test in presenterRules(&test) },
        { test in presentedMonitorRules(&test) },
        { test in presentingDisplayRules(&test) },
        { test in dragEndsAtCloseRules(&test) },
        { test in cardDrawRules(&test) },
        { test in cardPixelAlignmentRules(&test) },
        { test in refreshAfterRebuildRules(&test) },
    ]

    public static let benches: [PluginBench] = [
        PluginBench("--bench-overview", BenchOverview.run),
        PluginBench("--bench-overview-draw", BenchOverview.runDraw),
        PluginBench("--bench-overview-live", BenchOverview.runLive),
    ]
}

private func near(_ left: Double, _ right: Double) -> Bool {
    abs(left - right) < 0.000_001
}

private func display(_ id: MonitorId, x: Double) -> MonitorInfo {
    MonitorInfo(
        id: id, workArea: Box(x: x, y: 0, width: 1000, height: 800),
        frame: Box(x: x, y: 0, width: 1000, height: 800)
    )
}

private func named(_ id: WindowId?) -> String {
    id.map(String.init) ?? "nil"
}

/// A seed is a snapshot of an earlier time, and the cards of the shown workspace start from
/// one. The reveal waits for the pictures this open took: under the overlay the user just
/// opened, those are the windows the user was looking at.
private func revealWaitsForThePicturesOfTheOpen(_ test: inout SelfTest) {
    let a = display(939, x: 0)
    let window = WindowId(991_751)
    let kernel = OverviewKernelFixture(displays: [(a, [[window]])], pointer: Point(x: 500, y: 400))
    kernel.holdSnapshot(of: window)
    guard let (feature, c) = overviewOn(kernel, &test) else { return }
    c.open()
    SelfTest.drainMainQueue()
    test.check(c.lastReveal == nil && c.panels.values.allSatisfy { $0.alphaValue == 0 },
               "a seed alone keeps the overview hidden")
    kernel.captureFrameArrives(window)
    test.check(c.lastReveal != nil && c.panels.values.allSatisfy { $0.alphaValue == 1 },
               "the picture this open took reveals it")
    c.close()
    withExtendedLifetime(feature) {}
}

/// The feature on `kernel`, as the daemon builds it: it claims the overview and owns the
/// coordinator. Nil, with a failed check, when the kernel has no overview to claim.
private func overviewOn(
    _ kernel: OverviewKernelFixture, _ test: inout SelfTest
) -> (feature: Feature, overview: OverviewCoordinator)? {
    let feature = kernel.construct {
        Feature(context: PluginContext(
            config: kernel.configuration, host: kernel.host,
            settings: PluginSettings.fixture([:], plugin: "overview"),
            stateDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        ))
    }
    guard let overview = feature.coordinator else {
        test.check(false, "the feature claims the overview of a kernel that has none")
        return nil
    }
    return (feature, overview)
}

/// An open overview closes when the display it presents on leaves the session.
private func openRules(_ test: inout SelfTest) {
    let a = display(934, x: 0)
    let b = display(935, x: 1000)
    let kernel = OverviewKernelFixture(
        displays: [(a, [[991_701]]), (b, [[991_702]])], pointer: Point(x: 500, y: 400))
    guard let (feature, c) = overviewOn(kernel, &test) else { return }
    c.open()
    test.check(c.isOpen && c.openMonitorID == a.id, "the overview opens presenting on the display under the pointer")
    kernel.detach(a)
    c.refresh()
    test.check(!c.isOpen, "detaching the presenting display closes the overview")
    test.check(c.openMonitorID == nil, "the closed overview carries no presenting monitor")
    withExtendedLifetime(feature) {}
}

/// The arrows move the accent between the windows of one display: across its columns, down
/// its rows.
private func selectionRules(_ test: inout SelfTest) {
    let a = display(936, x: 0)
    let columns = OverviewKernelFixture(
        displays: [(a, [[991_711], [991_712], [991_713]])], pointer: Point(x: 500, y: 400))
    guard let (feature, c) = overviewOn(columns, &test) else { return }
    c.open()
    test.check(c.isOpen && c.openMonitorID == a.id, "fixture: the overview opens on the only display")
    c.select(991_713)
    c.moveSelection(left: true)
    test.check(c.selection == 991_712, "Left from the last column selects the column before it (got \(named(c.selection)))")
    c.moveSelection(left: true)
    test.check(c.selection == 991_711, "Left again reaches the first column (got \(named(c.selection)))")
    c.moveSelection(left: false)
    test.check(c.selection == 991_712, "Right from the first column selects the next one (got \(named(c.selection)))")
    c.close()

    let rows = OverviewKernelFixture(
        displays: [(a, [[991_721, 991_722, 991_723]])], pointer: Point(x: 500, y: 400))
    guard let (rowFeature, rowOverview) = overviewOn(rows, &test) else {
        withExtendedLifetime(feature) {}
        return
    }
    rowOverview.open()
    rowOverview.select(991_723)
    rowOverview.moveSelection(up: true)
    test.check(rowOverview.selection == 991_722, "Up from the bottom row selects the row above (got \(named(rowOverview.selection)))")
    rowOverview.moveSelection(up: false)
    test.check(rowOverview.selection == 991_723, "Down from the middle row selects the row below (got \(named(rowOverview.selection)))")
    rowOverview.close()
    withExtendedLifetime((feature, rowFeature)) {}
}

/// The arrows cross into the next display at the shared edge and land on its window nearest
/// that edge.
private func crossDisplayRules(_ test: inout SelfTest) {
    let a = display(937, x: 0)
    let b = display(938, x: 1000)
    let kernel = OverviewKernelFixture(
        displays: [(a, [[991_731], [991_732]]), (b, [[991_741], [991_742]])], pointer: Point(x: 500, y: 400))
    guard let (feature, c) = overviewOn(kernel, &test) else { return }
    c.open()
    test.check(c.openMonitorID == a.id, "fixture: the overview presents on the display under the pointer")
    c.select(991_732)
    c.moveSelection(left: false)
    test.check(c.selection == 991_741, "Right into the next display selects its window nearest the shared edge (got \(named(c.selection)))")
    c.select(991_741)
    c.moveSelection(left: true)
    test.check(c.selection == 991_732, "Left back into the first display selects its window nearest the shared edge (got \(named(c.selection)))")
    c.close()
    withExtendedLifetime(feature) {}
}

/// The accent follows its window: when the selected window closes, it moves to the window
/// its workspace focuses.
private func reAnchorRules(_ test: inout SelfTest) {
    let a = display(939, x: 0)
    let kernel = OverviewKernelFixture(
        displays: [(a, [[991_751], [991_752]])], pointer: Point(x: 500, y: 400))
    guard let (feature, c) = overviewOn(kernel, &test) else { return }
    c.open()
    c.select(991_752)
    kernel.closeTiled(991_752, focusing: 991_751)
    c.refresh()
    c.moveSelection(up: true)
    test.check(c.selection == 991_751, "the accent moves to the window its workspace focuses once the selected one is gone (got \(named(c.selection)))")
    c.close()
    withExtendedLifetime(feature) {}
}

/// The overview draws with the configuration as it is now: the daemon's reload hands the
/// feature the new context, and the next draw reads it.
private func configurationRules(_ test: inout SelfTest) {
    let a = display(955, x: 0)
    let kernel = OverviewKernelFixture(displays: [(a, [[991_761]])], pointer: Point(x: 500, y: 400))
    guard let (feature, c) = overviewOn(kernel, &test) else { return }
    test.check(c.config.overviewMaximumScale == kernel.configuration.overviewMaximumScale,
               "the overview starts from the kernel's configuration")
    var reloaded = kernel.configuration
    reloaded.overviewMaximumScale = 0.5
    reloaded.overviewSidebarBackground = "#101010"
    reloaded.animationDurationMs = 140
    kernel.reload(reloaded)
    feature.reload(context: PluginContext(
        config: reloaded, host: kernel.host,
        settings: PluginSettings.fixture([:], plugin: "overview"),
        stateDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    ))
    test.check(c.config.overviewMaximumScale == 0.5 && c.config.overviewSidebarBackground == "#101010"
        && c.config.animationDurationMs == 140,
        "after a reload the overview reads the reloaded configuration")
    withExtendedLifetime(feature) {}
}

/// The feature's life: the live refresh runs while the overview is open and stops when it
/// closes, by its own command, by the feature's stop, or by the kernel's restore.
private func lifecycleRules(_ test: inout SelfTest) {
    let a = display(958, x: 0)
    let kernel = OverviewKernelFixture(displays: [(a, [[991_761]])], pointer: Point(x: 500, y: 400))
    guard let (feature, c) = overviewOn(kernel, &test) else { return }
    test.check(!feature.refreshesWhileOpen, "no overview open, no live refresh")
    c.prewarm()
    test.check(c.panels.isEmpty, "prewarm allocates no resident full-screen OverlayPanel")
    c.open()
    test.check(c.isOpen && feature.refreshesWhileOpen && c.panels.count == 1,
               "an open overview refreshes live and allocates only the presenting monitor's panel")
    c.close()
    test.check(!c.isOpen && !feature.refreshesWhileOpen && c.panels.isEmpty && c.plans.isEmpty,
               "a closed overview stops refreshing and releases its OverlayPanel and plans")
    c.open()
    feature.stop()
    test.check(!c.isOpen && !feature.refreshesWhileOpen && c.panels.isEmpty,
               "the feature's stop closes the overview and releases panels")
    c.open()
    kernel.restore()
    test.check(!c.isOpen && !feature.refreshesWhileOpen && c.panels.isEmpty,
               "the kernel's restore closes it through the claimant and releases panels")
}

/// The `overview` command: a feature without the role fails and says why; one with it
/// refuses an unknown action and closes on `off`.
private func commandRules(_ test: inout SelfTest) {
    let unowned = Feature(context: PluginContext(
        config: Config(), host: FakePluginHost(),
        settings: PluginSettings.fixture([:], plugin: "overview"),
        stateDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    ))
    let refused = Feature.commands[0].run(unowned, ["toggle"])
    test.check(!refused.ok && refused.error?.contains("another feature holds the overview") == true,
        "without the role the command fails and names the holder")
    let a = display(959, x: 0)
    let kernel = OverviewKernelFixture(displays: [(a, [[991_762]])], pointer: Point(x: 500, y: 400))
    guard let (feature, c) = overviewOn(kernel, &test) else { return }
    let bogus = Feature.commands[0].run(feature, ["sideways"])
    test.check(!bogus.ok && bogus.error?.contains("expected toggle|on|off") == true,
        "an unknown action is refused with the three it takes")
    c.open()
    let off = Feature.commands[0].run(feature, ["off"])
    test.check(off.ok && !c.isOpen, "off closes the overview")
    withExtendedLifetime(feature) {}
}

/// The card a prune leaves the center on: the workspace the user centered, else the active
/// card, else the first.
private func centeredSlotRules(_ test: inout SelfTest) {
    func card(_ id: Int, active: Bool = false) -> OverviewWorkspace {
        OverviewWorkspace(
            workspaceIndex: id, workspaceID: id, active: active,
            pinned: nil, tiledBoxes: [:], floatingBoxes: [:],
            contentWidth: 1000
        )
    }
    do {
        let after = [card(2, active: true), card(3)]
        test.check(
            OverviewCoordinator.centeredSlot(2, in: after) == 0,
            "a prune that removes the left-behind card keeps the center on the target workspace"
        )
        test.check(
            OverviewCoordinator.centeredSlot(1, in: after) == 0,
            "a stale index-shaped center does not stick to the neighboring card"
        )
    }
    test.check(
        OverviewCoordinator.centeredSlot(3, in: [card(2, active: true), card(3)]) == 1,
        "the workspace the user centered stays the center while it is not the active card"
    )
    test.check(
        OverviewCoordinator.centeredSlot(9, in: [card(2), card(3, active: true)]) == 1,
        "a stale or unknown id falls back to the active card"
    )
    test.check(
        OverviewCoordinator.centeredSlot(nil, in: [card(2, active: true)]) == 0,
        "no stored center falls back to the active card"
    )
    test.check(
        OverviewCoordinator.centeredSlot(2, in: []) == 0,
        "an empty card list centers on the safe zero index"
    )
}
/// The numbers the overview draws with: the Hyprland-like reveal gate, the border and corner
/// scaling and the accent color.
private func appearanceRules(_ test: inout SelfTest) {
    test.check(
        near(OverviewAppearance.backdropOpacity(progress: 1), 1),
        "open overview fully occludes normal windows like Hyprland renderer"
    )
    test.check(
        !OverviewAppearance.drawsWorkspaceChrome,
        "overview omits macOS-only workspace card chrome"
    )
    test.check(
        !OverviewAppearance.contentReadyToPresent(
            wanted: [1, 2], ready: [1], timedOut: false
        ),
        "overview stays hidden while any first thumbnail is missing"
    )
    test.check(
        OverviewAppearance.contentReadyToPresent(
            wanted: [1, 2], ready: [1, 2], timedOut: false
        ),
        "overview presents once every first thumbnail is ready"
    )
    test.check(
        OverviewAppearance.contentReadyToPresent(
            wanted: [1, 2], ready: [1], timedOut: true
        ),
        "overview timeout prevents an uncapturable window from blocking forever"
    )
    test.check(
        OverviewAppearance.revealGateWanted(all: [1, 2, 3], activeWorkspace: [1]) == [1],
        "overview's reveal waits for the presented monitor's active workspace only"
    )
    test.check(
        OverviewAppearance.revealGateWanted(all: [1, 2], activeWorkspace: [2, 9]) == [2],
        "overview's reveal ignores active windows the capture does not want"
    )
    test.check(
        OverviewAppearance.revealGateWanted(all: [1, 2, 3], activeWorkspace: []).isEmpty,
        "overview's reveal waits for nothing when the active workspace is empty"
    )
    test.check(
        OverviewAppearance.revealGateWanted(all: [1, 2, 3], activeWorkspace: nil) == [1, 2, 3],
        "overview's reveal waits for every thumbnail when no monitor is presented"
    )
    test.check(
        OverviewAppearance.stagedRevealGateWanted(
            all: [1, 2, 3], activeWorkspace: [1], imageRefused: [3], waitForAll: true
        ) == [1, 2],
        "staged reveal gate waits for every non-refused card during the initial sync window"
    )
    test.check(
        OverviewAppearance.stagedRevealGateWanted(
            all: [1, 2, 3], activeWorkspace: [1], imageRefused: [3], seededInactive: [2], waitForAll: true
        ) == [1],
        "staged reveal gate does not stall on inactive cards that already have a seed snapshot"
    )
    test.check(
        OverviewAppearance.stagedRevealGateWanted(
            all: [1, 2, 3], activeWorkspace: [1], imageRefused: [3], waitForAll: false
        ) == [1],
        "staged reveal gate falls back to the active workspace after the sync window elapses"
    )

    test.check(
        BorderDrawing.borderWidth(size: 2, scale: 0.5) == 2,
        "border keeps the 2 px floor at small scales"
    )
    test.check(
        BorderDrawing.borderWidth(size: 2, scale: 4) == 8,
        "border scales with the preview"
    )
    test.check(
        BorderDrawing.borderWidth(size: 0, scale: 4) == 0,
        "a border of size 0 draws no ring at any scale"
    )
    test.check(
        BorderDrawing.cornerRadius(radius: 10, scale: 0.5) == 5,
        "corner radius scales with the preview"
    )
    test.check(
        BorderDrawing.cornerRadius(radius: 10, scale: 1) == 10,
        "corner radius at scale 1 is the configured points"
    )
    test.check(
        BorderDrawing.cornerRadius(radius: 0, scale: 4) == 0,
        "corner radius 0 stays sharp at every scale"
    )
    let active = BorderDrawing.color("#7aa2f7")
    test.check(
        active != nil && near(active!.redComponent, 0x7A / 255.0)
            && near(active!.greenComponent, 0xA2 / 255.0)
            && near(active!.blueComponent, 0xF7 / 255.0),
        "active border color parses to the Hyprland accent"
    )
    let withAlpha = Config.rgbaHex("#292e42ff")
    test.check(
        withAlpha != nil && near(withAlpha!.alpha, 1)
            && near(withAlpha!.red, 0x29 / 255.0),
        "border colors accept #rrggbbaa"
    )
}
/// The backdrop: when it resamples, and what it paints in each quadrant and at the seam.
private func backdropRules(_ test: inout SelfTest) {
    test.check(
        OverviewAppearance.backdropInterpolation(scale: 1, backingScale: 1) == .none,
        "a one-to-one backdrop blit does not resample"
    )
    test.check(
        OverviewAppearance.backdropInterpolation(scale: 0.5, backingScale: 2) == .none,
        "one picture pixel per backing pixel does not resample"
    )
    test.check(
        OverviewAppearance.backdropInterpolation(scale: 0.5, backingScale: 1) == .high,
        "a downscaled backdrop resamples"
    )
    test.check(
        OverviewAppearance.backdropInterpolation(scale: 2, backingScale: 1) == .high,
        "an upscaled backdrop resamples"
    )

    let side = 64
    let pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: side * side * 4)
    pixels.initialize(repeating: 0, count: side * side * 4)
    defer { pixels.deallocate() }
    guard
        let canvas = CGContext(
            data: pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else {
        test.check(false, "the backdrop bitmap context builds")
        return
    }
    let bounds = CGRect(x: 0, y: 0, width: side, height: side)
    /// A bitmap context's row 0 is its bottom row, so `yFromTop` counts down from the top.
    func sample(_ x: Int, _ yFromTop: Int) -> (red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8) {
        let index = ((side - 1 - yFromTop) * side + x) * 4
        return (pixels[index], pixels[index + 1], pixels[index + 2], pixels[index + 3])
    }
    func matches(
        _ pixel: (red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8),
        _ colour: (UInt8, UInt8, UInt8)
    ) -> Bool {
        abs(Int(pixel.red) - Int(colour.0)) <= 2
            && abs(Int(pixel.green) - Int(colour.1)) <= 2
            && abs(Int(pixel.blue) - Int(colour.2)) <= 2
    }
    func opaqueEverywhere() -> Bool {
        (0..<(side * side)).allSatisfy { pixels[$0 * 4 + 3] == 255 }
    }
    func blackEverywhere() -> Bool {
        (0..<(side * side)).allSatisfy {
            pixels[$0 * 4] == 0 && pixels[$0 * 4 + 1] == 0 && pixels[$0 * 4 + 2] == 0
                && pixels[$0 * 4 + 3] == 255
        }
    }
    func quadrantCorners() -> Bool {
        matches(sample(1, 1), (255, 0, 0)) && matches(sample(side - 2, 1), (0, 255, 0))
            && matches(sample(1, side - 2), (0, 0, 255))
            && matches(sample(side - 2, side - 2), (255, 255, 0))
    }

    OverviewAppearance.drawBackdrop(nil, in: bounds, backingScale: 1, progress: 1, context: canvas)
    test.check(blackEverywhere(), "a backdrop with no picture fills the bounds black")

    if let quadrants = backdropQuadrants(width: side, height: side) {
        OverviewAppearance.drawBackdrop(
            quadrants, in: bounds, backingScale: 1, progress: 1, context: canvas
        )
        test.check(quadrantCorners(), "a one-to-one backdrop puts each quadrant in its corner, upright")
        test.check(opaqueEverywhere(), "a one-to-one backdrop covers the whole bounds")
    } else {
        test.check(false, "the quadrant image builds")
    }

    if let small = backdropQuadrants(width: 32, height: 32) {
        OverviewAppearance.drawBackdrop(
            small, in: bounds, backingScale: 1, progress: 1, context: canvas
        )
        test.check(
            quadrantCorners(),
            "a picture smaller than the bounds is upscaled to fill, not letterboxed"
        )
        test.check(opaqueEverywhere(), "a smaller picture's upscale leaves no bar")
        let left = sample(31, 16)
        let right = sample(32, 16)
        test.check(
            (left.red > 8 && left.green > 8) || (right.red > 8 && right.green > 8),
            "an upscaled backdrop blends across a picture pixel boundary (left \(left.red),\(left.green), right \(right.red),\(right.green))"
        )
    } else {
        test.check(false, "the small quadrant image builds")
    }

    if let panorama = backdropPanorama(width: 64, height: 16) {
        OverviewAppearance.drawBackdrop(
            panorama, in: bounds, backingScale: 1, progress: 1, context: canvas
        )
        test.check(
            quadrantCorners(),
            "a picture cropped to the cover keeps its own corner colours"
        )
        test.check(opaqueEverywhere(), "the cover fills the bounds, so no bar shows")
        var markers = 0
        for y in 0..<side {
            for x in 0..<side {
                let pixel = sample(x, y)
                if matches(pixel, (255, 0, 255)) || matches(pixel, (0, 255, 255)) {
                    markers += 1
                }
            }
        }
        test.check(
            markers == 0,
            "a picture wider than the bounds is cropped on that axis, not letterboxed (\(markers) marker pixels)"
        )
    } else {
        test.check(false, "the panorama image builds")
    }
}
/// The backdrop a view holds is composed once and copied: the copy is what a direct draw writes,
/// a draw or an unchanged update composes nothing, a new picture composes, and a release lets it go.
private func backdropCacheRules(_ test: inout SelfTest) {
    let side = 64
    // The panel's backing format, as the view draws into it.
    func canvas() -> (context: CGContext, bytes: UnsafeBufferPointer<UInt8>) {
        let pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: side * side * 4)
        pixels.initialize(repeating: 7, count: side * side * 4)
        let context = CGContext(
            data: pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        return (context, UnsafeBufferPointer(start: pixels, count: side * side * 4))
    }
    let bounds = CGRect(x: 0, y: 0, width: side, height: side)
    guard let picture = backdropPanorama(width: 64, height: 16) else {
        test.check(false, "the panorama image builds")
        return
    }
    for scale in [1, 2] {
        let direct = canvas()
        direct.context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        OverviewAppearance.drawBackdrop(
            picture, in: bounds, backingScale: CGFloat(scale), progress: 1, context: direct.context)
        var cache = OverviewAppearance.BackdropCache()
        cache.update(
            to: .init(
                picture: picture, size: bounds.size, scale: CGFloat(scale),
                opacity: OverviewAppearance.backdropOpacity(progress: 1)))
        let copied = canvas()
        copied.context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        cache.draw(in: bounds, context: copied.context)
        test.check(
            direct.bytes.elementsEqual(copied.bytes),
            "at scale \(scale) the copied backdrop is pixel for pixel the drawn one"
        )
    }

    var compositions = 0
    var cache = OverviewAppearance.BackdropCache(compose: { _ in
        compositions += 1
        return picture
    })
    let key = OverviewAppearance.BackdropCache.Key(
        picture: picture, size: bounds.size, scale: 1,
        opacity: OverviewAppearance.backdropOpacity(progress: 1))
    let other = OverviewAppearance.BackdropCache.Key(
        picture: backdropPanorama(width: 64, height: 16), size: bounds.size, scale: 1,
        opacity: OverviewAppearance.backdropOpacity(progress: 1))
    cache.update(to: key)
    test.check(compositions == 1, "a new backdrop is composed once")
    let scratch = canvas()
    for _ in 0..<5 { cache.draw(in: bounds, context: scratch.context) }
    cache.update(to: key)
    test.check(compositions == 1, "five draws and an update to the same key compose nothing")
    cache.update(to: other)
    test.check(compositions == 2, "another decode of the picture composes again")
    cache.update(
        to: .init(
            picture: picture, size: CGSize(width: 32, height: 64), scale: 1,
            opacity: OverviewAppearance.backdropOpacity(progress: 1)))
    test.check(compositions == 3, "another size composes again")
    cache.release()
    test.check(cache.key == nil, "a release holds no backdrop")
    cache.update(to: other)
    test.check(compositions == 4, "after a release the next update composes")

    let counted = countedPicture(width: 64, height: 64)
    var real = OverviewAppearance.BackdropCache()
    real.update(
        to: .init(
            picture: counted.image, size: bounds.size, scale: 1,
            opacity: OverviewAppearance.backdropOpacity(progress: 1)))
    let composed = counted.reads.reads
    for _ in 0..<5 { real.draw(in: bounds, context: scratch.context) }
    test.check(
        composed > 0 && counted.reads.reads == composed,
        "the compose reads the picture (\(composed) reads) and five draws read it no more (\(counted.reads.reads))"
    )

    // Zero-copy fast path: an sRGB premultiplied BGRA wallpaper matching 1:1 backing pixel density
    // skips full-screen bitmap duplication and draws pixel-for-pixel identically to drawBackdrop.
    for scale in [1, 2] {
        let srcW = 80 * scale
        let srcH = side * scale
        guard let srgbContext = CGContext(
            data: nil, width: srcW, height: srcH, bitsPerComponent: 8, bytesPerRow: srcW * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            test.check(false, "sRGB panorama fixture context builds")
            continue
        }
        // Distinct colors in all four quadrants + left/right margins to verify orientation and crop.
        let margin = (srcW - side * scale) / 2
        let halfW = (side * scale) / 2
        let halfH = srcH / 2
        let fills: [(CGRect, (CGFloat, CGFloat, CGFloat))] = [
            (CGRect(x: 0, y: 0, width: margin, height: srcH), (1, 0, 1)),
            (CGRect(x: srcW - margin, y: 0, width: margin, height: srcH), (0, 1, 1)),
            (CGRect(x: margin, y: halfH, width: halfW, height: halfH), (1, 0, 0)),
            (CGRect(x: margin + halfW, y: halfH, width: halfW, height: halfH), (0, 1, 0)),
            (CGRect(x: margin, y: 0, width: halfW, height: halfH), (0, 0, 1)),
            (CGRect(x: margin + halfW, y: 0, width: halfW, height: halfH), (1, 1, 0)),
        ]
        for (rect, c) in fills {
            srgbContext.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
            srgbContext.fill(rect)
        }
        guard let srgbWallpaper = srgbContext.makeImage() else {
            test.check(false, "sRGB panorama fixture image builds")
            continue
        }
        let directCanvas = canvas()
        directCanvas.context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        OverviewAppearance.drawBackdrop(
            srgbWallpaper, in: bounds, backingScale: CGFloat(scale), progress: 1, context: directCanvas.context
        )
        var zeroCopy = OverviewAppearance.BackdropCache()
        zeroCopy.update(
            to: .init(
                picture: srgbWallpaper, size: bounds.size, scale: CGFloat(scale),
                opacity: OverviewAppearance.backdropOpacity(progress: 1)
            )
        )
        let copiedCanvas = canvas()
        copiedCanvas.context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        zeroCopy.draw(in: bounds, context: copiedCanvas.context)
        test.check(
            zeroCopy.isZeroCopy && directCanvas.bytes.elementsEqual(copiedCanvas.bytes),
            "at scale \(scale) a 1:1 sRGB BGRA wallpaper uses zero-copy crop and matches drawBackdrop pixel for pixel"
        )
    }
}

/// The reads of one counted picture and the pixels its provider hands out.
private final class ReadCounter {
    var reads = 0
    let pixels: UnsafeMutablePointer<UInt8>

    init(bytes: Int) {
        pixels = .allocate(capacity: bytes)
        pixels.initialize(repeating: 90, count: bytes)
    }

    deinit {
        pixels.deallocate()
    }
}

/// A picture whose data provider counts its reads: Core Graphics reads a provider-backed image
/// at every draw that resamples it.
private func countedPicture(width: Int, height: Int) -> (image: CGImage, reads: ReadCounter) {
    let counter = ReadCounter(bytes: width * height * 4)
    let retained = Unmanaged.passRetained(counter).toOpaque()
    var callbacks = CGDataProviderDirectCallbacks(
        version: 0,
        getBytePointer: { info in
            let counter = Unmanaged<ReadCounter>.fromOpaque(info!).takeUnretainedValue()
            counter.reads += 1
            return UnsafeRawPointer(counter.pixels)
        },
        releaseBytePointer: { _, _ in },
        getBytesAtPosition: { info, buffer, position, count in
            let counter = Unmanaged<ReadCounter>.fromOpaque(info!).takeUnretainedValue()
            counter.reads += 1
            memcpy(buffer, counter.pixels.advanced(by: Int(position)), count)
            return count
        },
        releaseInfo: { info in Unmanaged<ReadCounter>.fromOpaque(info!).release() }
    )
    let provider = CGDataProvider(
        directInfo: retained, size: Int64(width * height * 4), callbacks: &callbacks)!
    let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    return (image, counter)
}

/// A press that travels further than the threshold is a drag and drops; a jitter is a click.
private func dragGestureRules(_ test: inout SelfTest) {
    var gesture = OverviewDragGesture()
    gesture.begin(at: Point(x: 100, y: 100))
    gesture.move(to: Point(x: 500, y: 300))
    test.check(
        gesture.shouldDrop(at: Point(x: 500, y: 300)),
        "overview drag remains a drop when final drag and release points match"
    )

    gesture.reset()
    gesture.begin(at: Point(x: 100, y: 100))
    gesture.move(to: Point(x: 102, y: 103))
    test.check(
        !gesture.shouldDrop(at: Point(x: 102, y: 103)),
        "overview pointer jitter remains a click"
    )
}
/// Which preview is lit as active: the one hovered, else the presented display's own focus,
/// never another display's.
/// A selection that switches workspaces keeps the overlay up until the switch's cover is on
/// screen: closed at once, it would show the workspace being left for the cover's capture.
private func coverHandoffRules(_ test: inout SelfTest) {
    test.check(OverviewAppearance.coverHandoffDone(coverPresented: true, transitionLive: true, timedOut: false)
        && OverviewAppearance.coverHandoffDone(coverPresented: false, transitionLive: false, timedOut: false)
        && OverviewAppearance.coverHandoffDone(coverPresented: false, transitionLive: true, timedOut: true),
        "the overlay leaves once the cover shows, when no switch is live, or when its wait runs out")
    test.check(!OverviewAppearance.coverHandoffDone(coverPresented: false, transitionLive: true, timedOut: false),
        "the overlay waits while a live switch has no cover on screen yet")

    let kernel = OverviewKernelFixture()
    guard let (feature, c) = overviewOn(kernel, &test) else { return }
    kernel.installScriptedTransitions()
    let away = WindowId(999_603), home = WindowId(999_601)
    c.open()
    c.selection = away
    c.commitSelection()
    test.check(c.isOpen && c.coverWait?.monitor == kernel.monitor.id,
        "a selection that starts a switch keeps the overlay up")
    test.check(kernel.activeWorkspaceID() == 2, "the switch itself is not held back")
    c.coverWaitTick()
    test.check(c.isOpen, "no cover on screen and no timeout: the overlay still waits")
    kernel.presentCover()
    c.coverWaitTick()
    test.check(!c.isOpen && c.coverWait == nil, "the overlay leaves once the cover is on screen")
    kernel.landCover()

    c.coverWaitLimit = 0
    c.open()
    c.selection = home
    c.commitSelection()
    test.check(c.isOpen && c.coverWait != nil, "the fixture: the switch back waits for its cover")
    c.coverWaitTick()
    test.check(!c.isOpen, "a cover that never shows cannot hold the overlay: the wait runs out")
    c.coverWaitLimit = 0.5
    kernel.landCover()

    c.open()
    c.selection = home
    c.commitSelection()
    test.check(!c.isOpen, "a selection inside the shown workspace closes the overlay at once")
    withExtendedLifetime(feature) {}
}

private func presenterRules(_ test: inout SelfTest) {
    test.check(
        OverviewCoordinator.activePreviewDecision(
            pointerOnMonitor: true, hovered: 7, monitorActiveFocused: 9, globalFocused: 10
        ) == 7,
        "overview: the pointed monitor lights the hovered preview, not the global focus"
    )
    test.check(
        OverviewCoordinator.activePreviewDecision(
            pointerOnMonitor: true, hovered: nil, monitorActiveFocused: 9, globalFocused: 10
        ) == 9,
        "overview: pointer over the card background falls back to the monitor's own focus"
    )
    test.check(
        OverviewCoordinator.activePreviewDecision(
            pointerOnMonitor: false, hovered: nil, monitorActiveFocused: 9, globalFocused: 10
        ) == 9,
        "overview: a monitor without the pointer lights its own focus — never another monitor's window"
    )
    test.check(
        OverviewCoordinator.activePreviewDecision(
            pointerOnMonitor: false, hovered: nil, monitorActiveFocused: nil, globalFocused: 10
        ) == nil,
        "overview: an empty active workspace lights nothing"
    )
}

/// Which display presents the overview: the one the trigger names while it is still in the
/// session, else the first.
private func presentedMonitorRules(_ test: inout SelfTest) {
    let a = display(956, x: 0)
    let b = display(957, x: 2_000)
    test.check(
        OverviewCoordinator.presentedMonitor(trigger: b.id, available: [a.id, b.id]) == b.id,
        "the trigger monitor is the presenter"
    )
    test.check(
        OverviewCoordinator.presentedMonitor(trigger: nil, available: [a.id, b.id]) == a.id,
        "an unresolved trigger falls back to the first monitor"
    )
    test.check(
        OverviewCoordinator.presentedMonitor(trigger: 999, available: [a.id, b.id]) == a.id,
        "a detached trigger monitor falls back instead of vanishing"
    )
}

/// The display the overview covers is the one the kernel holds as presenting. The trigger is read
/// once; a pointer that crossed a display's edge between two reads must not split them.
private func presentingDisplayRules(_ test: inout SelfTest) {
    let a = display(960, x: 0)
    let b = display(961, x: 1000)
    let left = Point(x: 150, y: 400)
    let right = Point(x: 750, y: 400)
    let away = Point(x: 1500, y: 400)
    let kernel = OverviewKernelFixture(
        displays: [(a, [[991_781], [991_782]]), (b, [[991_783]])], pointer: left)
    kernel.publishLayouts()
    guard let (feature, c) = overviewOn(kernel, &test) else { return }
    test.check(kernel.click(at: left) == 991_781 && kernel.click(at: away) == 991_783,
               "fixture: a click focuses the window under it on either display")
    kernel.pointerReads(away, left)
    c.open()
    test.check(c.openMonitorID == b.id, "fixture: the overview presents on the display the first read named")
    test.check(kernel.click(at: away) == nil, "the presenting display takes no focus by click")
    let uncovered = kernel.click(at: right)
    test.check(
        uncovered == 991_782,
        "a display the overview does not cover takes focus by click while another one presents (got \(named(uncovered)))"
    )
    c.close()
    test.check(kernel.click(at: left) == 991_781, "fixture: the closed overview leaves the click free")
    withExtendedLifetime(feature) {}
}

/// A close during a drag ends the drag. (Dec 18: the view kept the window it pressed and the
/// gesture, so the release after the close, still within the click threshold, selected the
/// window and committed it: the kernel switched to it after the overview had gone.)
/// A card takes its picture under one lock: the draw asks `withImage` alone, where it asked
/// `image` first and `withImage` after, at every card on every frame of the overview.
private func cardDrawRules(_ test: inout SelfTest) {
    let kernel = OverviewKernelFixture()
    let a = kernel.monitor
    kernel.publishLayouts()
    kernel.captureFrameArrives(999_601)
    guard let (feature, c) = overviewOn(kernel, &test) else { return }
    c.open()
    guard let panel = c.panels[a.id], let view = panel.contentView else {
        test.check(false, "fixture: the overview has a panel on the display and a picture for the tile")
        c.close()
        withExtendedLifetime(feature) {}
        return
    }
    defer { c.close() }
    withExtendedLifetime(feature) {}
    view.frame = NSRect(x: 0, y: 0, width: 1000, height: 800)
    let side = 1000 * 800 * 4
    let pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: side)
    pixels.initialize(repeating: 0, count: side)
    defer { pixels.deallocate() }
    guard let context = CGContext(
        data: pixels, width: 1000, height: 800, bitsPerComponent: 8, bytesPerRow: 1000 * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else {
        test.check(false, "fixture: a context in the panel's backing format builds")
        return
    }
    kernel.resetPictureAsks(999_601)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    view.draw(view.bounds)
    NSGraphicsContext.restoreGraphicsState()
    let asks = kernel.pictureAsks(999_601)
    test.check(asks == 1, "a card takes its picture under one lock (asks \(asks))")
}

/// Cards snap onto the panel's backing pixel grid so 1:1 thumbnails blit without subpixel shift,
/// and interpolation switches to `.none` only when image and backing dimensions match exactly.
private func cardPixelAlignmentRules(_ test: inout SelfTest) {
    let raw = CGRect(x: 100.3, y: 50.6, width: 320.2, height: 240.3)
    let aligned2x = OverviewAppearance.pixelAlignedRect(raw, backingScale: 2)
    test.check(
        near(Double(aligned2x.origin.x * 2), Double((aligned2x.origin.x * 2).rounded()))
            && near(Double(aligned2x.origin.y * 2), Double((aligned2x.origin.y * 2).rounded()))
            && near(Double(aligned2x.size.width * 2), 640)
            && near(Double(aligned2x.size.height * 2), 481),
        "2x pixel alignment snaps origin and size onto half-point backing pixels (got \(aligned2x))"
    )
    let aligned1x = OverviewAppearance.pixelAlignedRect(raw, backingScale: 1)
    test.check(
        near(Double(aligned1x.origin.x), 100)
            && near(Double(aligned1x.origin.y), 51)
            && near(Double(aligned1x.size.width), 320)
            && near(Double(aligned1x.size.height), 240),
        "1x pixel alignment snaps origin and size onto whole points (got \(aligned1x))"
    )
    let tiny = OverviewAppearance.pixelAlignedRect(CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1), backingScale: 2)
    test.check(
        near(Double(tiny.size.width * 2), 1) && near(Double(tiny.size.height * 2), 1),
        "degenerate card rects floor at one backing pixel (got \(tiny))"
    )
    test.check(
        OverviewAppearance.cardInterpolation(imageWidth: 640, imageHeight: 481, rect: aligned2x, backingScale: 2) == .none,
        "a 1:1 card thumbnail blits without resampling"
    )
    test.check(
        OverviewAppearance.cardInterpolation(imageWidth: 640, imageHeight: 480, rect: aligned2x, backingScale: 2) == .high,
        "a card thumbnail that does not match its backing pixels resamples at high quality"
    )
}

/// A refresh after the plans were rebuilt for shown panels, or for a workspace change that
/// redrew them, redraws nothing: the panels were drawn for those plans already.
private func refreshAfterRebuildRules(_ test: inout SelfTest) {
    let kernel = OverviewKernelFixture()
    let a = kernel.monitor
    kernel.publishLayouts()
    guard let (feature, c) = overviewOn(kernel, &test) else { return }
    c.open()
    defer { c.close() }
    withExtendedLifetime(feature) {}
    let drawn = c.redrawCount
    c.refresh()
    test.check(c.redrawCount == drawn, "the first refresh after an open redraws nothing (redraws \(c.redrawCount - drawn))")
    c.workspaceChanged(monitorID: a.id)
    let changed = c.redrawCount
    c.refresh()
    test.check(c.redrawCount == changed, "the refresh after a workspace change redraws nothing (redraws \(c.redrawCount - changed))")
    if let panel = c.panels[a.id], panel.screen != nil {
        test.check(c.awaitingWallpaper, "an open overview with an uncached wallpaper awaits its decode")
        let beforeArrival = c.redrawCount
        let picture = backdropQuadrants(width: 32, height: 32)
        c.wallpaperOverride = { _ in picture }
        c.checkWallpaperArrival()
        test.check(!c.awaitingWallpaper && c.redrawCount == beforeArrival + 1,
                   "when a deferred wallpaper finishes decoding, the overview redraws once")
    }
}

private func dragEndsAtCloseRules(_ test: inout SelfTest) {
    let kernel = OverviewKernelFixture()
    let a = kernel.monitor
    kernel.publishLayouts()
    guard let (feature, c) = overviewOn(kernel, &test) else { return }
    c.open()
    guard let panel = c.panels[a.id], let view = panel.contentView else {
        test.check(false, "fixture: the overview has a panel on the display")
        c.close()
        withExtendedLifetime(feature) {}
        return
    }
    func event(_ type: NSEvent.EventType, _ point: Point) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: NSPoint(x: point.x, y: point.y),
            modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    // The second workspace's thumbnail is pressed, not moved; the overview closes meanwhile
    // (a hotkey); the release at the same place commits nothing.
    var second: Point?
    for y in stride(from: 60.0, through: 740.0, by: 20.0) {
        for x in stride(from: 40.0, through: 960.0, by: 20.0) {
            let point = Point(x: x, y: y)
            if second == nil, c.window(at: point, monitorID: a.id) == 999_603 { second = point }
        }
    }
    guard let second else {
        test.check(false, "fixture: the second workspace's thumbnail is found")
        c.close()
        withExtendedLifetime(feature) {}
        return
    }
    let before = kernel.host.assignment(of: 999_603)?.index
    let focusBefore = kernel.host.focusedWindowID
    view.mouseDown(with: event(.leftMouseDown, second))
    c.close()
    view.mouseUp(with: event(.leftMouseUp, second))
    let after = kernel.host.assignment(of: 999_603)?.index
    test.check(
        before != nil && after == before && c.selection == nil
            && kernel.host.focusedWindowID == focusBefore,
        "a close during a press ends it: the release commits nothing (index \(String(describing: before)) then \(String(describing: after)), selection \(String(describing: c.selection)), focus \(String(describing: kernel.host.focusedWindowID)) before \(String(describing: focusBefore)))"
    )
    c.close()
    withExtendedLifetime(feature) {}
}

/// The reveal gate: a card whose image was refused does not hold the overview back, and a
/// refusal outside the wanted set changes nothing.
private func revealGateRules(_ test: inout SelfTest) {
    let refused = WindowId(991_083)
    let imaged = WindowId(991_084)
    let wanted: Set<WindowId> = [refused, imaged]
    let gate = OverviewAppearance.revealGateWanted(
        all: wanted, activeWorkspace: wanted, imageRefused: [refused])
    test.check(gate == [imaged], "the reveal gate leaves out the card whose image was refused")
    test.check(
        OverviewAppearance.contentReadyToPresent(wanted: gate, ready: [imaged], timedOut: false),
        "the overview reveals without waiting for the refused card"
    )
    test.check(
        OverviewAppearance.revealGateWanted(all: wanted, activeWorkspace: nil, imageRefused: [991_085])
            == wanted,
        "a refusal outside the wanted set changes nothing"
    )
}

private func backdropQuadrants(width: Int, height: Int) -> CGImage? {

    guard
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else { return nil }
    let halfWidth = width / 2
    let halfHeight = height / 2
    let fills: [(CGRect, (CGFloat, CGFloat, CGFloat))] = [
        (CGRect(x: 0, y: halfHeight, width: halfWidth, height: height - halfHeight), (1, 0, 0)),
        (CGRect(x: halfWidth, y: halfHeight, width: width - halfWidth, height: height - halfHeight), (0, 1, 0)),
        (CGRect(x: 0, y: 0, width: halfWidth, height: halfHeight), (0, 0, 1)),
        (CGRect(x: halfWidth, y: 0, width: width - halfWidth, height: halfHeight), (1, 1, 0)),
    ]
    for (rect, colour) in fills {
        context.setFillColor(red: colour.0, green: colour.1, blue: colour.2, alpha: 1)
        context.fill(rect)
    }
    return context.makeImage()
}

/// Four quadrants with magenta and cyan margins on the short axis, so a crop keeps the quadrants and a letterbox shows the margins.
private func backdropPanorama(width: Int, height: Int) -> CGImage? {
    guard
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    else { return nil }
    let halfWidth = width / 2
    let halfHeight = height / 2
    let margin = width / 8
    let fills: [(CGRect, (CGFloat, CGFloat, CGFloat))] = [
        (CGRect(x: 0, y: 0, width: margin, height: height), (1, 0, 1)),
        (CGRect(x: width - margin, y: 0, width: margin, height: height), (0, 1, 1)),
        (CGRect(x: margin, y: halfHeight, width: halfWidth - margin, height: height - halfHeight), (1, 0, 0)),
        (CGRect(x: halfWidth, y: halfHeight, width: width - margin - halfWidth, height: height - halfHeight), (0, 1, 0)),
        (CGRect(x: margin, y: 0, width: halfWidth - margin, height: halfHeight), (0, 0, 1)),
        (CGRect(x: halfWidth, y: 0, width: width - margin - halfWidth, height: halfHeight), (1, 1, 0)),
    ]
    for (rect, colour) in fills {
        context.setFillColor(red: colour.0, green: colour.1, blue: colour.2, alpha: 1)
        context.fill(rect)
    }
    return context.makeImage()
}

@testable import OverflowKit
import AppKit
import Foundation

extension SelfTest {

    mutating func overviewInverseMapping() {
        let card = Box(x: 100, y: 50, width: 500, height: 400)
        let logical = Box(x: 200, y: 100, width: 300, height: 200)
        let mapped = OverviewModel.mapContentBox(card, 800, 1000, logical)

        let center = Point(x: mapped.x + mapped.width / 2, y: mapped.y + mapped.height / 2)
        let unmapped = OverviewModel.unmapContentPoint(card, 800, 1000, center)
        check(unmapped != nil, "center of a mapped box unmaps")
        if let unmapped {
            check(near(unmapped.x, logical.x + logical.width / 2), "unmapped x round-trips")
            check(near(unmapped.y, logical.y + logical.height / 2), "unmapped y round-trips")
        }

        check(
            OverviewModel.unmapContentPoint(card, 800, 1000, Point(x: 0, y: 0)) == nil,
            "point outside the card unmaps to nil"
        )
    }

    mutating func themeWidgetControlMirrorClassification() {
        let service = "com.apple.appkit.xpc.ThemeWidgetControlViewService"
        check(
            WindowCatalog.isThemeWidgetControlMirror(
                subrole: "AXDialog",
                bounds: Box(x: 20, y: 52, width: 66, height: 20),
                childBundleIdentifiers: [service]
            ),
            "macOS 26 title-bar control mirror is unmanaged"
        )
        check(
            !WindowCatalog.isThemeWidgetControlMirror(
                subrole: "AXDialog",
                bounds: Box(x: 20, y: 52, width: 600, height: 400),
                childBundleIdentifiers: [service]
            ),
            "ordinary dialog embedding themed controls remains manageable"
        )
        check(
            WindowCatalog.isThemeWidgetControlMirror(
                subrole: "AXDialog",
                bounds: Box(x: 20, y: 52, width: 66, height: 20),
                childBundleIdentifiers: ["net.kovidgoyal.kitty"]
            ),
            "creation-time title-bar mirror is identified before child service settles"
        )
        check(
            !WindowCatalog.isThemeWidgetControlMirror(
                subrole: "AXDialog",
                bounds: Box(x: 20, y: 52, width: 80, height: 30),
                childBundleIdentifiers: ["com.example.Helper"]
            ),
            "unrelated small dialog is not identified as title-bar chrome"
        )
    }

    mutating func unmanagedWineOwnerRule() {
        check(WindowCatalog.isWineExecutableName("wine"), "wine loader is excluded")
        check(WindowCatalog.isWineExecutableName("wine64"), "wine64 loader is excluded")
        check(WindowCatalog.isWineExecutableName("wine.real"), "wine.real loader is excluded")
        check(WindowCatalog.isWineExecutableName("wine-preloader"), "wine-preloader is excluded")
        check(WindowCatalog.isWineExecutableName("wineserver"), "wineserver is excluded")
        check(WindowCatalog.isWineExecutableName("wineserver.real"), "wineserver.real is excluded")
        check(!WindowCatalog.isWineExecutableName("kitty"), "kitty stays managed")
        check(!WindowCatalog.isWineExecutableName("Vivaldi"), "Vivaldi stays managed")
        check(!WindowCatalog.isWineExecutableName("Obsidian"), "Obsidian stays managed")
        check(!WindowCatalog.isWineExecutableName("Steam Helper"), "window-server owner names are not executable names")
        check(!WindowCatalog.isUnmanagedProcess(pid: -1), "absent pid is not wine")
        check(!WindowCatalog.isUnmanagedProcess(pid: getpid()), "self is not wine")
    }

    mutating func overviewCaptureBuffersMatchDrawnRects() {
        captureSlotsMatchDrawnRects(
            presented: MonitorInfo(id: 811, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                                   frame: Box(x: 0, y: 0, width: 1000, height: 800)),
            sidebar: MonitorInfo(id: 812, workArea: Box(x: 1000, y: 0, width: 1000, height: 800),
                                 frame: Box(x: 1000, y: 0, width: 1000, height: 800)),
            windows: (presented: WindowId(41), sidebar: WindowId(42)),
            sidebarWorkspaces: 1,
            geometry: "1000x800 pair"
        )
    }

    mutating func overviewTallSidebarCaptureBuffersMatchDrawnRects() {
        captureSlotsMatchDrawnRects(
            presented: MonitorInfo(id: 821, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                                   frame: Box(x: 0, y: 0, width: 1000, height: 800)),
            sidebar: MonitorInfo(id: 822, workArea: Box(x: 1000, y: 0, width: 1000, height: 1400),
                                 frame: Box(x: 1000, y: 0, width: 1000, height: 1400)),
            windows: (presented: WindowId(51), sidebar: WindowId(52)),
            sidebarWorkspaces: 2,
            geometry: "tall sidebar",
            heightBoundSidebar: true
        )
    }

    mutating func overviewRetinaCaptureBuffersMatchDrawnRects() {
        captureSlotsMatchDrawnRects(
            presented: MonitorInfo(id: 831, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                                   frame: Box(x: 0, y: 0, width: 1000, height: 800), backingScale: 2),
            sidebar: MonitorInfo(id: 832, workArea: Box(x: 1000, y: 0, width: 1000, height: 800),
                                 frame: Box(x: 1000, y: 0, width: 1000, height: 800), backingScale: 2),
            windows: (presented: WindowId(61), sidebar: WindowId(62)),
            sidebarWorkspaces: 1,
            geometry: "Retina pair"
        )
    }

    private mutating func captureSlotsMatchDrawnRects(
        presented a: MonitorInfo,
        sidebar b: MonitorInfo,
        windows: (presented: WindowId, sidebar: WindowId),
        sidebarWorkspaces: Int,
        geometry: String,
        heightBoundSidebar: Bool = false
    ) {
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.readPointerLocation = { Point(x: 500, y: 400) }
        let element = AXUIElementCreateSystemWide()
        for (monitor, id) in [(a, windows.presented), (b, windows.sidebar)] {
            let record = WindowRecord(
                windowID: id, pid: 993_001, element: element, appElement: element,
                ownerName: "Fixture", title: "", classification: .tiled,
                frame: Box(x: monitor.frame.x + 8, y: 8, width: 400, height: 700)
            )
            engine.catalog.register(record)
            let workspace = engine.store.workspaces(for: monitor.id)[0]
            Model.insert(&workspace.state, id, nil, policy: LayoutPolicy(visibleColumns: 2))
        }
        for id in 2..<(sidebarWorkspaces + 1) {
            engine.store.ensureWorkspace(id: id, for: b.id)
        }
        let layout = OverviewModel.sidebarLayout(
            panelWidth: a.frame.width, panelHeight: a.frame.height,
            sidebarFraction: OverviewModel.defaultSidebarFraction,
            presented: a.id, monitors: [a, b]
        )
        func drawnRect(_ id: WindowId, on monitor: MonitorInfo) -> Box? {
            guard
                let snapshot = engine.overviewWorkspaces(monitorID: monitor.id),
                let index = snapshot.workspaces.firstIndex(where: {
                    $0.tiledBoxes[id] != nil || $0.floatingBoxes[id] != nil
                }),
                let logical = snapshot.workspaces[index].tiledBoxes[id]
                    ?? snapshot.workspaces[index].floatingBoxes[id]
            else { return nil }
            let workspace = snapshot.workspaces[index]
            let height = engine.tilingArea(for: monitor).height
            let plan = OverviewModel.planContent(
                monitor.id == a.id ? layout.main.width : monitor.frame.width,
                monitor.frame.height,
                snapshot.workspaces.map { Box(x: 0, y: 0, width: $0.contentWidth, height: height) },
                0,
                Config().overviewMaximumScale
            )
            if monitor.id == b.id && heightBoundSidebar {
                check(
                    plan.scale < Config().overviewMaximumScale,
                    "\(geometry) fixture: the sidebar's plan scale is height-bound (\(plan.scale))"
                )
            }
            guard plan.workspaceCards.indices.contains(index) else { return nil }
            var card = plan.workspaceCards[index]
            if let slice = layout.slices.first(where: { $0.monitor.id == monitor.id }) {
                card = OverviewModel.sidebarRectFromLocal(card, slice: slice)
            }
            return OverviewModel.mapContentBox(card, height, workspace.contentWidth, logical)
        }

        engine.setOverview(open: true, monitorID: a.id)
        for (monitor, id) in [(a, windows.presented), (b, windows.sidebar)] {
            let slot = engine.capture.slotPixelSizes[id]
            let drawn = drawnRect(id, on: monitor)
            check(
                slot != nil && drawn != nil,
                "\(geometry): window \(id) gets a capture buffer and a drawn rect while the overview presents"
            )
            if let slot, let drawn {
                let drawnWidth = drawn.width * monitor.backingScale
                let drawnHeight = drawn.height * monitor.backingScale
                check(
                    abs(Double(slot.width) - drawnWidth) <= 1
                        && abs(Double(slot.height) - drawnHeight) <= 1,
                    "\(geometry): window \(id) capture buffer \(slot.width)x\(slot.height) matches the "
                        + "\(Int(drawnWidth.rounded()))x\(Int(drawnHeight.rounded())) pixel rect the "
                        + "overview draws"
                )
            }
        }
        engine.setOverview(open: false, monitorID: nil)
    }

    mutating func overviewClosesWhenPresentingDisplayDetaches() {
        let a = MonitorInfo(id: 801, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                            frame: Box(x: 0, y: 0, width: 1000, height: 800))
        let b = MonitorInfo(id: 802, workArea: Box(x: 1000, y: 0, width: 1000, height: 800),
                            frame: Box(x: 1000, y: 0, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        engine.readPointerLocation = { Point(x: 500, y: 400) }
        let coordinator = OverviewCoordinator(engine: engine)
        engine.overlay = coordinator
        coordinator.open()
        check(coordinator.isOpen && coordinator.openMonitorID == a.id, "fixture opens the overview presenting on the primary")
        _ = engine.updateDisplayContexts(to: [b])
        coordinator.refresh()
        check(!coordinator.isOpen, "detaching the presenting display closes the overview")
        check(coordinator.openMonitorID == nil, "the closed overview carries no presenting monitor")
    }

    mutating func overviewCenteredSlotSurvivesPrune() {
        func card(_ id: Int, active: Bool = false) -> Engine.OverviewWorkspace {
            Engine.OverviewWorkspace(
                workspaceIndex: id, workspaceID: id, active: active,
                maximized: nil, tiledBoxes: [:], floatingBoxes: [:],
                contentWidth: 1000
            )
        }
        do {
            let after = [card(2, active: true), card(3)]
            check(
                OverviewCoordinator.centeredSlot(2, in: after) == 0,
                "a prune that removes the left-behind card keeps the center on the target workspace"
            )
            check(
                OverviewCoordinator.centeredSlot(1, in: after) == 0,
                "a stale index-shaped center does not stick to the neighboring card"
            )
        }
        check(
            OverviewCoordinator.centeredSlot(9, in: [card(2), card(3, active: true)]) == 1,
            "a stale or unknown id falls back to the active card"
        )
        check(
            OverviewCoordinator.centeredSlot(nil, in: [card(2, active: true)]) == 0,
            "no stored center falls back to the active card"
        )
        check(
            OverviewCoordinator.centeredSlot(2, in: []) == 0,
            "an empty card list centers on the safe zero index"
        )
    }

    mutating func overviewSeedsSnapshotsAtOpen() {
        let manager = CaptureManager(activeIntervalMs: 33, idleIntervalMs: 2000)
        let id = WindowId(991_082)
        manager.wanted = [id]
        manager.slotPixelSizes = [id: (width: 120, height: 80)]
        manager.seedSnapshot = { requested in
            requested == id ? Self.plainImage(width: 480, height: 320) : nil
        }
        let original = Self.plainImage(width: 480, height: 320)
        let downscaled = CaptureManager.downscale(original, toWidth: 120, height: 80)
        check(downscaled.width == 120 && downscaled.height == 80,
              "snapshot seeding downscales to the slot size")
        manager.installSeededSnapshots([(id, downscaled)])
        check(manager.capture(for: id)?.image()?.width == 120,
              "a seeded window exposes its thumbnail without a stream")
        check(manager.firstFrameWindowIDs().contains(id),
              "the reveal predicate counts a seeded window as ready")
    }

    static func plainImage(width: Int, height: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(NSColor.systemBlue.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    mutating func spaceSnapshotMemoRules() {
        let now = CFAbsoluteTimeGetCurrent()
        check(!SpaceSight.memoValid(nil, key: "k", now: now),
              "an empty memo never serves")
        let fresh = (at: now - 0.01, key: "k", value: Optional<SpaceSight.Snapshot>.none)
        check(SpaceSight.memoValid(fresh, key: "k", now: now),
              "a fresh matching memo serves")
        check(!SpaceSight.memoValid(fresh, key: "other", now: now),
              "a monitor-fingerprint change re-decodes")
        let stale = (at: now - 0.06, key: "k", value: Optional<SpaceSight.Snapshot>.none)
        check(!SpaceSight.memoValid(stale, key: "k", now: now),
              "an expired memo re-decodes")
    }

    mutating func captureThumbnailBudget() {
        let large = CaptureManager.outputDimensions(nativeWidth: 3420, nativeHeight: 2224)
        check(
            max(large.width, large.height) == CaptureManager.fallbackMaximumPixelDimension,
            "fallback capture sizing caps the longest pixel dimension"
        )
        check(
            abs(Double(large.width) / Double(large.height) - 3420.0 / 2224.0) < 0.002,
            "fallback capture cap preserves window aspect within pixel rounding"
        )

        let small = CaptureManager.outputDimensions(nativeWidth: 800, nativeHeight: 600)
        check(
            small.width == 800 && small.height == 600,
            "fallback capture sizing does not upscale small windows"
        )

        let slotSized = CaptureManager.outputDimensions(
            nativeWidth: 3420,
            nativeHeight: 2224,
            slotWidth: 1346,
            slotHeight: 1746
        )
        check(
            slotSized.width == 1346 && slotSized.height == 1746,
            "slot-provided capture sizing matches the drawn slot exactly"
        )

        let clamped = CaptureManager.outputDimensions(
            nativeWidth: 1000,
            nativeHeight: 600,
            slotWidth: 2000,
            slotHeight: 1500
        )
        check(
            clamped.width == 1000 && clamped.height == 750,
            "oversized slots clamp to the native longest side at the slot aspect"
        )

        let invalid = CaptureManager.outputDimensions(
            nativeWidth: 3420,
            nativeHeight: 2224,
            slotWidth: 0,
            slotHeight: 0
        )
        check(
            max(invalid.width, invalid.height) == CaptureManager.fallbackMaximumPixelDimension,
            "invalid slot entries fall back to the capped native sizing"
        )

        check(
            Engine.captureSlotPixels(for: Box(x: 0, y: 0, width: 673.2, height: 872.9), scale: 2.0)
                == (width: 1346, height: 1746),
            "capture slot pixels round the scaled logical box"
        )
        check(
            Engine.captureSlotPixels(for: Box(x: 0, y: 0, width: 0, height: 0), scale: 2.0)
                == (width: 1, height: 1),
            "capture slot pixels floor degenerate boxes at 1 px"
        )

        let nativeStream = CaptureManager.streamDimensions(nativeWidth: 2992, nativeHeight: 1932)
        check(
            nativeStream.width == 2992 && nativeStream.height == 1932,
            "stream sizing keeps the window's native resolution"
        )
        let cappedStream = CaptureManager.streamDimensions(nativeWidth: 6016, nativeHeight: 3384)
        check(
            max(cappedStream.width, cappedStream.height) == CaptureManager.maximumStreamDimension,
            "stream sizing caps pathological native sizes on the longest side"
        )
    }

    mutating func overviewAppearanceParity() {
        check(
            near(OverviewAppearance.backdropOpacity(progress: 1), 1),
            "open overview fully occludes normal windows like Hyprland renderer"
        )
        check(
            !OverviewAppearance.drawsWorkspaceChrome,
            "overview omits macOS-only workspace card chrome"
        )
        check(
            !OverviewAppearance.contentReadyToPresent(
                wanted: [1, 2], ready: [1], timedOut: false
            ),
            "overview stays hidden while any first thumbnail is missing"
        )
        check(
            OverviewAppearance.contentReadyToPresent(
                wanted: [1, 2], ready: [1, 2], timedOut: false
            ),
            "overview presents once every first thumbnail is ready"
        )
        check(
            OverviewAppearance.contentReadyToPresent(
                wanted: [1, 2], ready: [1], timedOut: true
            ),
            "overview timeout prevents an uncapturable window from blocking forever"
        )

        check(
            OverviewAppearance.borderWidth(size: 2, scale: 0.5) == 2,
            "border keeps the 2 px floor at small scales"
        )
        check(
            OverviewAppearance.borderWidth(size: 2, scale: 4) == 8,
            "border scales with the preview"
        )
        check(
            OverviewAppearance.cornerRadius(radius: 10, scale: 0.5) == 5,
            "corner radius scales with the preview"
        )
        check(
            OverviewAppearance.cornerRadius(radius: 10, scale: 1) == 10,
            "corner radius at scale 1 is the configured points"
        )
        check(
            OverviewAppearance.cornerRadius(radius: 0, scale: 4) == 0,
            "corner radius 0 stays sharp at every scale"
        )
        let active = OverviewAppearance.color("#7aa2f7")
        check(
            active != nil && near(active!.redComponent, 0x7A / 255.0)
                && near(active!.greenComponent, 0xA2 / 255.0)
                && near(active!.blueComponent, 0xF7 / 255.0),
            "active border color parses to the Hyprland accent"
        )
        let withAlpha = Config.rgbaHex("#292e42ff")
        check(
            withAlpha != nil && near(withAlpha!.alpha, 1)
                && near(withAlpha!.red, 0x29 / 255.0),
            "border colors accept #rrggbbaa"
        )
    }

    mutating func overviewDragGestureDecision() {
        var gesture = OverviewDragGesture()
        gesture.begin(at: Point(x: 100, y: 100))
        gesture.move(to: Point(x: 500, y: 300))
        check(
            gesture.shouldDrop(at: Point(x: 500, y: 300)),
            "overview drag remains a drop when final drag and release points match"
        )

        gesture.reset()
        gesture.begin(at: Point(x: 100, y: 100))
        gesture.move(to: Point(x: 102, y: 103))
        check(
            !gesture.shouldDrop(at: Point(x: 102, y: 103)),
            "overview pointer jitter remains a click"
        )
    }

    mutating func bezierPort() {
        let curve = BezierCurve.default()
        check(near(curve.value(0), 0), "bezier starts at 0")
        check(near(curve.value(1), 1), "bezier ends at 1")
        check(curve.value(0.5) > 0.5, "default ease-out curve accelerates early")

        var previous = 0.0
        var monotonic = true
        for step in 1...100 {
            let value = curve.value(Double(step) / 100)
            if value < previous - 0.000001 {
                monotonic = false
            }
            previous = value
        }
        check(monotonic, "bezier output is monotonic")

        let linear = BezierCurve(p1x: 0, p1y: 0, p2x: 1, p2y: 1)
        check(near(linear.value(0.25), 0.25), "linear control points stay linear")

        let translated = Interpolation.box(
            Box(x: 0, y: 0, width: 843, height: 1058),
            Box(x: 851, y: 0, width: 843, height: 1058),
            0.5
        )
        check(
            translated.width == 843 && translated.height == 1058,
            "translation-only animation preserves window size exactly"
        )
    }

    mutating func configParsing() {
        let text = """
        # generated
        visible-columns = 3

        [layout]
        inner-gap = 5
        outer-gap = 12

        [border]
        size = 3
        active-color = "#7aa2f7"
        active-color-secondary = "#bb9af7"
        active-angle = 30
        inactive-color = "#292e42"
        corner-radius = 12
        glow-color = "#7aa2f7"
        glow-radius = 12

        [border.corner-radius-overrides]
        "net.kovidgoyal.kitty" = 6
        "Vivaldi" = 8

        [animation]
        duration-ms = 100

        [overview]
        maximum-scale = 0.8

        [capture]
        frame-interval-ms = 40   # live rate
        idle-frame-interval-ms = 2000

        [input]
        option-double-tap-bundle-identifier = "net.kovidgoyal.kitty"
        option-double-tap-argument = "@ --to unix:/tmp/mykitty-* launch --type=os-window --cwd=current"
        option-triple-tap-bundle-identifier = "com.vivaldi.Vivaldi"
        option-triple-tap-argument = "--new-window"

        [panel]
        width-fraction = 0.25
        width = 420

        [panel.app.vivaldi]
        bundle-identifier = "com.vivaldi.Vivaldi"
        owner-name = "Vivaldi"
        launch-argument = "--new-window"

        [panel.app.monitor]
        bundle-identifier = "net.kovidgoyal.kitty"
        title-contains = "overflow-panel"
        launch-argument = "--title overflow-panel second"

        [wallpaper]
        directory = "/nix/store/wallpapers"

        [bar]
        remote-agent-hosts = ["buildbox", "user@desktop"]
        """
        let load = Config.parse(text)
        check(load.issues.isEmpty, "a valid config parses with no issue: \(load.issues.map(\.description).joined(separator: "; "))")
        let config = load.config
        check(config.visibleColumns == 3, "visible-columns parsed")
        check(near(config.innerGap, 5), "inner-gap parsed")
        check(near(config.outerGap, 12), "outer-gap parsed")
        check(near(config.border.size, 3), "border size parsed")
        check(config.border.activeColor == "#7aa2f7", "active border color parsed")
        check(config.border.activeColorSecondary == "#bb9af7", "secondary active color parsed")
        check(near(config.border.activeAngle, 30), "active border angle parsed")
        check(config.border.inactiveColor == "#292e42", "inactive border color parsed")
        check(near(config.border.cornerRadius, 12), "corner radius parsed")
        check(config.border.cornerRadiusOverrides["net.kovidgoyal.kitty"] == 6, "bundle-id corner override parsed")
        check(config.border.cornerRadiusOverrides["Vivaldi"] == 8, "owner-name corner override parsed")
        check(config.border.activeGlowColor == "#7aa2f7", "glow color parsed")
        check(near(config.border.activeGlowRadius, 12), "glow radius parsed")
        check(near(config.animationDurationMs, 100), "duration-ms parsed")
        check(near(config.overviewMaximumScale, 0.8), "maximum-scale parsed")
        check(near(config.captureFrameIntervalMs, 40), "frame-interval-ms parsed")
        check(near(config.captureIdleFrameIntervalMs, 2000), "idle-frame-interval-ms parsed")
        check(config.optionTapAction(tapCount: 2)?.bundleIdentifier == "net.kovidgoyal.kitty", "double-tap app parsed")
        check(
            config.optionTapAction(tapCount: 2)?.argument == "@ --to unix:/tmp/mykitty-* launch --type=os-window --cwd=current",
            "double-tap kitty cwd launch parsed"
        )
        check(config.optionTapAction(tapCount: 3)?.argument == "--new-window", "triple-tap argument parsed")
        check(config.panel.apps.count == 2, "panel app sections parse in file order")
        check(config.panel.apps[0].bundleIdentifier == "com.vivaldi.Vivaldi", "first panel slot's bundle id parsed")
        check(config.panel.apps[0].ownerName == "Vivaldi", "first panel slot's owner name parsed")
        check(config.panel.apps[0].launchArgument == "--new-window", "first panel slot's launch argument parsed")
        check(config.panel.apps[1].bundleIdentifier == "net.kovidgoyal.kitty", "second panel slot's bundle id parsed")
        check(config.panel.apps[1].titleContains == "overflow-panel", "second panel slot's title filter parsed")
        check(config.panel.apps[1].launchArgument == "--title overflow-panel second", "second panel slot's launch argument parsed")
        check(near(config.panel.widthFraction, 0.25), "panel width fraction parsed")
        check(near(config.panel.width, 420), "panel width parsed")
        check(config.wallpaper.directory == "/nix/store/wallpapers", "wallpaper directory parsed")
        check(config.capsOverlay == Config.CapsOverlayConfig(), "the caps overlay keys are every default when the section is absent")
        let oldSpelling = Config.parse("[caps-overlay]\nenabled = false")
        check(
            oldSpelling.config.capsOverlay.enabled
                && oldSpelling.sections["caps-overlay"] == ["enabled": "false"]
                && oldSpelling.issues.isEmpty,
            "the old [caps-overlay] spelling is a stored section: core does not read it and the caps keys keep their defaults"
        )
        check(config.bar.remoteAgentHosts == ["buildbox", "user@desktop"], "bar remote-agent-hosts parsed as a string array")

        check(configIssues("[bar]\nremote-agent-hosts = []").isEmpty, "empty remote-agent-hosts accepted")
        check(!configIssues("[bar]\nremote-agent-hosts = [buildbox]").isEmpty, "unquoted host entries rejected")
        check(!configIssues("[bar]\nremote-agent-hosts = [\"a b\"]").isEmpty, "hosts containing whitespace rejected")
        check(!configIssues("[bar]\nremote-agent-hosts = \"buildbox\"").isEmpty, "a bare string is not a host list")
        check(!configIssues("[bar]\nremote-poll = 5").isEmpty, "unknown bar key rejected")

        check(!configIssues("visible-columns = 5").isEmpty, "out-of-range columns rejected")
        check(!configIssues("[layout]\ninner-gap = -1").isEmpty, "negative inner gap rejected")
        check(!configIssues("[layout]\nouter-gap = -1").isEmpty, "negative outer gap rejected")
        check(!configIssues("[border]\nsize = -1").isEmpty, "negative border size rejected")
        check(!configIssues("[border]\ncorner-radius = -1").isEmpty, "negative corner radius rejected")
        check(!configIssues("[border.corner-radius-overrides]\n\"kitty\" = -1").isEmpty, "negative corner override rejected")
        check(!configIssues("[border]\nactive-color = \"nope\"").isEmpty, "malformed border color rejected")
        check(configIssues("[border]\nglow-color = \"#7aa2f7\"").isEmpty, "a configured glow color is accepted")
        check(configIssues("[border]\nglow-color = \"\"").isEmpty, "an empty glow color (halo off) is accepted")
        check(!configIssues("[border]\nglow-color = \"nope\"").isEmpty, "malformed glow color rejected")
        check(!configIssues("[border]\nglow-radius = -1").isEmpty, "negative glow radius rejected")
        check(!configIssues("[animation]\nduration-ms = -1").isEmpty, "negative duration rejected")
        check(!configIssues("[animation]\nduration-ms = 101").isEmpty, "duration above the Hyprland glide cap rejected")
        check(configIssues("[animation]\nduration-ms = 100").isEmpty, "100 ms Hyprland-parity glide accepted")
        check(!configIssues("unknown-key = 1").isEmpty, "unknown root key rejected")
        check(!configIssues("[capture]\nwhat = 1").isEmpty, "unknown section key rejected")
        check(!configIssues("[overview]\nworkspace-gap = 4").isEmpty, "removed workspace-gap knob is rejected loudly")
        check(!configIssues("[panel]\nwidth-fraction = 0.9").isEmpty, "oversized panel width fraction rejected")
        check(!configIssues("[panel]\nwidth = 100").isEmpty, "too-narrow panel width rejected")
        check(!configIssues("[panel]\nbutton-width = 6").isEmpty, "removed button-width knob is rejected loudly (width is derived from inner-gap)")
        check(
            !configIssues("[panel]\nbundle-identifier = \"x\"").isEmpty,
            "a legacy single-app panel key is refused"
        )
        check(
            !configIssues("[panel]\nbundle-identifier = \"x\"\n\n[panel.app.extra]\nbundle-identifier = \"y\"").isEmpty,
            "a legacy panel key beside an explicit app section is refused"
        )
        check(
            !configIssues("[panel.app.broken]\ntitle-contains = \"z\"").isEmpty,
            "a panel slot without an app matcher is refused"
        )
        check(!configIssues("[wallpaper]\ndirectory = \"pictures\"").isEmpty, "relative wallpaper directory rejected")
        check(!configIssues("[wallpaper]\nfolder = \"/x\"").isEmpty, "unknown wallpaper key rejected")
        check(configIssues("[wallpaper]\ndirectory = \"~/Pictures/walls\"").isEmpty, "tilde wallpaper directory accepted")
        check(!configIssues("visible-columns = two").isEmpty, "non-numeric value reported")

        let defaults = Config()
        check(defaults.visibleColumns == 2, "default density is 2")
        check(defaults.border.activeGlowColor.isEmpty, "default glow halo is off")
        check(near(defaults.border.activeGlowRadius, 10), "default glow radius matches JankyBorders' 10")
        check(near(defaults.innerGap, 8), "default inner gap matches the outer screen-edge padding")
        check(near(defaults.outerGap, 8), "default outer gap is 8 pt")
        check(near(defaults.innerGap, defaults.outerGap), "default normal-layout padding is uniform")
        check(near(defaults.border.size, 3), "default border size is one point thicker than Hyprland's 2 (overlay ring reads thinner)")
        check(
            defaults.border.activeColor == "#7aa2f7"
                && defaults.border.activeColorSecondary == "#bb9af7"
                && defaults.border.inactiveColor == "#292e42",
            "default border palette matches Hyprland col.active_border/col.inactive_border"
        )
        check(near(defaults.animationDurationMs, 0), "default duration is 0 (AeroSpace-style instant)")
        check(near(defaults.overviewMaximumScale, 0.9), "default overview scale is 0.9")
        check(defaults.wallpaper.directory.isEmpty, "default wallpaper directory is empty (picker disabled)")
    }

    mutating func configParsesCommaBearingRemoteAgentHost() {
        let text = """
        visible-columns = 3

        [panel]
        width-fraction = 0.25
        width = 420

        [bar]
        remote-agent-hosts = [ "build,alias", "buildbox" ]
        """
        let config = Config.parse(text).config
        check(
            config.bar.remoteAgentHosts == ["build,alias", "buildbox"],
            "a comma inside a JSON-quoted host stays inside that host"
        )
        check(
            config.visibleColumns == 3 && near(config.panel.widthFraction, 0.25) && near(config.panel.width, 420),
            "settings beside a comma-bearing host keep the values the document gives them"
        )
        check(
            Config.parse("visible-columns = 3").config.bar.remoteAgentHosts.isEmpty,
            "a document without remote-agent-hosts keeps the empty default"
        )
    }

    mutating func configParsesCapsOverlayAndBounds() {
        let caps = Config.parse(
            """
            [plugin.caps-overlay]
            enabled = false
            bundle-identifier = \"com.vivaldi.Vivaldi\"
            launch-argument = \"--app=panel\"
            """
        )
        check(caps.issues.isEmpty, "the caps overlay section parses with no issue")
        check(
            caps.config.capsOverlay.enabled == false
                && caps.config.capsOverlay.bundleIdentifier == "com.vivaldi.Vivaldi"
                && caps.config.capsOverlay.launchArgument == "--app=panel",
            "[plugin.caps-overlay] round-trips all three keys"
        )
        check(
            !configIssues("[plugin.caps-overlay]\nenabled = yes").isEmpty,
            "the boolean vocabulary is true/false only — 'yes' is reported and keeps the default"
        )
        check(
            !configIssues("[zen]\nwidth-fraction = 0").isEmpty
                && !configIssues("[zen]\nwidth-fraction = 1.5").isEmpty,
            "zen width-fraction is (0, 1]"
        )
        check(
            !configIssues("[capture]\nframe-interval-ms = 4").isEmpty,
            "capture frame-interval-ms has an 8 ms floor"
        )
        check(
            !configIssues("[capture]\nframe-interval-ms = 20\nidle-frame-interval-ms = 10").isEmpty,
            "idle-frame-interval-ms below frame-interval-ms is rejected"
        )
    }

    mutating func configRejectsNonFiniteNumbers() {
        let fields = [
            ("layout", "inner-gap"), ("layout", "outer-gap"),
            ("border", "size"), ("border", "corner-radius"), ("border", "active-angle"),
            ("border.corner-radius-overrides", "\"Vivaldi\""),
            ("animation", "duration-ms"), ("overview", "maximum-scale"),
            ("capture", "frame-interval-ms"), ("capture", "idle-frame-interval-ms"),
            ("panel", "width"), ("panel", "width-fraction"), ("zen", "width-fraction"),
        ]
        for (section, key) in fields {
            for value in ["nan", "inf", "-inf", "1e999"] {
                check(
                    !configIssues("[\(section)]\n\(key) = \(value)").isEmpty,
                    "config rejects non-finite \(section).\(key) = \(value)"
                )
            }
        }
    }

    mutating func ipcReplyOutlivesReadEOF() {
        var sockets: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
            check(false, "IPC fixture socketpair succeeds")
            return
        }
        defer { close(sockets[1]) }
        var pendingReply: ((Ipc.Response) -> Void)?
        var suppressesSigpipe: Int32 = 0
        let server = Ipc.Server { _, reply in
            var length = socklen_t(MemoryLayout<Int32>.size)
            _ = getsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &suppressesSigpipe, &length)
            pendingReply = reply
        }
        let request = Data("{\"command\":\"status\",\"args\":[]}\n".utf8)
        let sent = request.withUnsafeBytes { write(sockets[1], $0.baseAddress, $0.count) }
        check(sent == request.count, "IPC fixture sends a complete request")
        shutdown(sockets[1], SHUT_WR)
        server.serve(client: sockets[0])
        check(pendingReply != nil, "IPC dispatched the request before EOF")
        check(suppressesSigpipe == 1, "IPC replies cannot terminate the daemon with SIGPIPE")
        pendingReply?(.success("late response"))
        pendingReply = nil
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        _ = setsockopt(sockets[1], SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = read(sockets[1], &bytes, bytes.count)
        let response = count > 0
            ? try? JSONDecoder().decode(Ipc.Response.self, from: Data(bytes.prefix(count)))
            : nil
        check(response?.result == "late response", "IPC reply keeps its socket alive after read EOF")
    }

    mutating func ipcMalformedLineAnswered() {
        var sockets: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
            check(false, "IPC fixture socketpair succeeds")
            return
        }
        defer { close(sockets[1]) }
        var receivedTimeout: timeval = timeval(tv_sec: -1, tv_usec: 0)
        var dispatchedValid = false
        let server = Ipc.Server { request, _ in
            if request.command == "status" { dispatchedValid = true }
            var length = socklen_t(MemoryLayout<timeval>.size)
            _ = getsockopt(sockets[0], SOL_SOCKET, SO_RCVTIMEO, &receivedTimeout, &length)
        }
        let payload = Data("this is not json\n{\"command\":\"status\",\"args\":[]}\n".utf8)
        _ = payload.withUnsafeBytes { write(sockets[1], $0.baseAddress, $0.count) }
        shutdown(sockets[1], SHUT_WR)
        server.serve(client: sockets[0])
        check(dispatchedValid, "a valid line after a malformed one still dispatches")
        check(receivedTimeout.tv_sec == 60, "accepted sessions carry a 60s read timeout")
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = read(sockets[1], &bytes, bytes.count)
        let answered = count > 0
            ? try? JSONDecoder().decode(Ipc.Response.self, from: Data(bytes.prefix(count)))
            : nil
        check(
            answered?.ok == false && answered?.error == "malformed request line",
            "a malformed line gets an error response instead of silence"
        )
    }

    mutating func ipcOversizedLineRejected() {
        var sockets: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
            check(false, "IPC fixture socketpair succeeds")
            return
        }
        defer { close(sockets[1]) }
        var noSigPipe: Int32 = 1
        _ = setsockopt(sockets[1], SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let server = Ipc.Server { _, _ in }
        let writer = DispatchWorkItem {
            let chunk = [UInt8](repeating: UInt8(ascii: "A"), count: 64 * 1024)
            while true {
                let sent = chunk.withUnsafeBufferPointer { write(sockets[1], $0.baseAddress, $0.count) }
                if sent < Int(chunk.count) { break }
            }
        }
        DispatchQueue.global().async(execute: writer)
        server.serve(client: sockets[0])
        writer.wait()
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        _ = setsockopt(sockets[1], SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = read(sockets[1], &bytes, bytes.count)
        let answered = count > 0
            ? try? JSONDecoder().decode(Ipc.Response.self, from: Data(bytes.prefix(count)))
            : nil
        check(
            answered?.ok == false && (answered?.error ?? "").contains("exceeds"),
            "an unterminated megabyte line is rejected with an error, not buffered"
        )
    }

    mutating func parkerGeometry() {
        let single = [
            MonitorInfo(
                id: 1,
                workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                frame: Box(x: 0, y: 0, width: 1000, height: 800)
            ),
        ]
        let parker = Parker()
        let frame = parker.parkedFrame(windowSize: (400, 300), monitor: single[0])
        check(frame.x == -399, "AeroSpace left-corner x retains exactly one point")
        check(frame.y == 799, "AeroSpace corner y retains exactly one point")
        check(frame.x + frame.width == 1, "left corner has a 1pt horizontal intersection")
        check(frame.y == single[0].workArea.y + single[0].workArea.height - 1, "left corner has a 1pt vertical intersection")
        check(parker.isParked(frame, monitors: single), "AeroSpace left corner counts as parked")

        let rightFrame = parker.parkedFrame(windowSize: (400, 300), monitor: single[0], corner: .bottomRight)
        check(rightFrame.x == 999, "AeroSpace right-corner x retains exactly one point")
        check(rightFrame.y == 799, "right corner has a 1pt vertical intersection")
        check(parker.isParked(rightFrame, monitors: single), "AeroSpace right corner counts as parked")
        check(parker.parkedMonitor(of: frame, monitors: single) == 1, "single monitor: corner frame attributes to it")
        check(
            parker.parkedMonitor(of: Box(x: 300, y: 300, width: 200, height: 150), monitors: single) == nil,
            "an ordinary on-screen frame attributes to no monitor"
        )

        let pair = [
            MonitorInfo(
                id: 1,
                workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                frame: Box(x: 0, y: 0, width: 1000, height: 800)
            ),
            MonitorInfo(
                id: 2,
                workArea: Box(x: 1000, y: 0, width: 1000, height: 800),
                frame: Box(x: 1000, y: 0, width: 1000, height: 800)
            ),
        ]
        let atLeftCorner = parker.parkedFrame(windowSize: (400, 300), monitor: pair[0])
        let atRightCorner = parker.parkedFrame(windowSize: (400, 300), monitor: pair[1], corner: .bottomRight)
        check(parker.parkedMonitor(of: atLeftCorner, monitors: pair) == 1, "aligned neighbors: left-corner frame attributes to monitor 1")
        check(parker.parkedMonitor(of: atRightCorner, monitors: pair) == 2, "aligned neighbors: right-corner frame attributes to monitor 2")
        check(parker.isParked(atLeftCorner, monitors: pair), "aligned neighbors: corner frame still counts as parked")

        let clampedLeft = Box(x: -399, y: 800 - 28, width: 400, height: 300)
        check(parker.isParked(clampedLeft, monitors: single), "bottom-clamped parked frame (top at bottom-28) counts as parked")
        check(parker.parkedMonitor(of: clampedLeft, monitors: single) == 1, "bottom-clamped parked frame attributes to its monitor")
        let clampedRight = Box(x: 1000 - 1, y: 800 - 28, width: 400, height: 300)
        check(parker.isParked(clampedRight, monitors: single), "bottom-clamped right-corner frame counts as parked")
        check(
            !parker.isParked(Box(x: 300, y: 800 - 28, width: 200, height: 150), monitors: single),
            "an on-screen window near the bottom edge is not parked"
        )
        check(
            !parker.isParked(Box(x: -399, y: 800 - 60, width: 400, height: 300), monitors: single),
            "a side-peeking window well above the bottom edge is not parked"
        )
    }

    mutating func activeBorderVisibilityRules() {
        let monitors = [
            MonitorInfo(
                id: 1,
                workArea: Box(x: 0, y: 38, width: 1000, height: 762),
                frame: Box(x: 0, y: 0, width: 1000, height: 800)
            ),
        ]
        let parker = Parker()

        for retreat in [false, true] {
            check(
                !ActiveBorderController.shouldTrack(
                    focused: WindowId(42), isManaged: true,
                    overviewOpen: false, borderSize: 2,
                    slideProxyActive: !retreat, overlayRetreated: retreat
                ),
                "query completion cannot resurrect a ring during slide or retreat"
            )
        }
        check(
            ActiveBorderController.shouldTrack(
                focused: WindowId(42),
                isManaged: true,
                overviewOpen: false,
                borderSize: 2
            ),
            "managed focused window with closed overview wears the ring"
        )
        check(
            !ActiveBorderController.shouldTrack(
                focused: WindowId(42),
                isManaged: true,
                overviewOpen: false,
                borderSize: 2,
                focusedIsForeign: true
            ),
            "foreign-Space focus hides the ring (stale-focus guard)"
        )
        check(
            !ActiveBorderController.shouldTrack(
                focused: nil,
                isManaged: false,
                overviewOpen: false,
                borderSize: 2
            ),
            "no focused window means no ring"
        )
        check(
            !ActiveBorderController.shouldTrack(
                focused: WindowId(42),
                isManaged: true,
                overviewOpen: true,
                borderSize: 2
            ),
            "overview open hides the real-window ring (its panels draw their own)"
        )
        check(
            !ActiveBorderController.shouldTrack(
                focused: WindowId(42),
                isManaged: true,
                overviewOpen: false,
                borderSize: 0
            ),
            "border_size = 0 disables the real-window ring (Hyprland semantics)"
        )
        check(
            !ActiveBorderController.shouldTrack(
                focused: WindowId(42),
                isManaged: false,
                overviewOpen: false,
                borderSize: 2
            ),
            "unmanaged/foreign focus windows never wear the ring"
        )
        check(
            !ActiveBorderController.shouldTrack(
                focused: WindowId(42),
                isManaged: true,
                overviewOpen: false,
                borderSize: 2,
                panelMaximized: true
            ),
            "maximized side panel covers the tiling — no ring may draw over it"
        )
        check(
            ActiveBorderController.shouldTrack(
                focused: WindowId(42),
                isManaged: true,
                overviewOpen: false,
                borderSize: 2,
                panelMaximized: false
            ),
            "a docked (not maximized) panel leaves the ring alone"
        )
        check(
            !ActiveBorderController.shouldTrack(
                focused: WindowId(42),
                isManaged: true,
                overviewOpen: false,
                borderSize: 2,
                zenTarget: true
            ),
            "the zen target wears no ring — the centered view IS the focus"
        )
        check(
            ActiveBorderController.shouldTrack(
                focused: WindowId(42),
                isManaged: true,
                overviewOpen: false,
                borderSize: 2,
                zenTarget: false
            ),
            "a non-zen focused window keeps the ring"
        )

        let stale = Box(x: 8, y: 47, width: 1694, height: 1058)
        let latest = Box(x: 8, y: 960, width: 1694, height: 1058)
        check(
            ActiveBorderController.placementFrame(
                queried: stale, engineOwnsMotion: true, engineFrame: latest,
                targetChanged: false, layout: nil
            ) == latest,
            "live animation discards a stale async border frame"
        )
        check(
            ActiveBorderController.placementFrame(
                queried: stale, engineOwnsMotion: false, engineFrame: nil,
                targetChanged: false, layout: nil
            ) == stale,
            "stable border uses the completed async query"
        )

        check(
            ActiveBorderController.outsideBorderFrame(
                window: Box(x: 100, y: 100, width: 800, height: 600),
                borderSize: 3
            ) == Box(x: 97, y: 97, width: 806, height: 606),
            "active border expands outside without covering window content"
        )
        check(
            ActiveBorderController.outsideBorderFrame(
                window: Box(x: 100, y: 100, width: 800, height: 600),
                borderSize: 3,
                glowRadius: 10
            ) == Box(x: 87, y: 87, width: 826, height: 626),
            "an enabled glow halo expands the panel by its blur radius so the halo is not clipped"
        )

        var glowBorder = Config.BorderConfig()
        check(
            ActiveBorderController.glowRadius(glowBorder) == 0,
            "glow is off by default (empty color)"
        )
        glowBorder.activeGlowColor = "#7aa2f7"
        check(
            ActiveBorderController.glowRadius(glowBorder) == 10,
            "a configured glow color enables the halo at the configured radius"
        )
        glowBorder.activeGlowRadius = 0
        check(
            ActiveBorderController.glowRadius(glowBorder) == 0,
            "a zero glow radius collapses the halo padding"
        )

        let visible = Box(x: 100, y: 100, width: 800, height: 600)
        check(
            ActiveBorderController.ringFrame(visible, monitors: monitors, parker: parker) != nil,
            "an on-screen focused frame rings"
        )
        let parked = parker.parkedFrame(windowSize: (800, 600), monitor: monitors[0])
        check(
            ActiveBorderController.ringFrame(parked, monitors: monitors, parker: parker) == nil,
            "a parked corner frame hides the ring (1pt sliver)"
        )
        let slidingOff = Box(x: 100, y: 799, width: 800, height: 600)
        check(
            ActiveBorderController.ringFrame(slidingOff, monitors: monitors, parker: parker) == nil,
            "a frame barely intersecting the monitor hides the ring"
        )
        let mostlyOff = Box(x: -790, y: 100, width: 800, height: 600)
        check(
            ActiveBorderController.ringFrame(mostlyOff, monitors: monitors, parker: parker) == nil,
            "a frame with only a narrow on-screen slice hides the ring"
        )
        let partlyVisible = Box(x: -750, y: 100, width: 800, height: 600)
        check(
            ActiveBorderController.ringFrame(partlyVisible, monitors: monitors, parker: parker) != nil,
            "a partially clipped frame keeps its ring like Hyprland's window border"
        )
        let mostlyOn = Box(x: -10, y: 100, width: 800, height: 600)
        check(
            ActiveBorderController.ringFrame(mostlyOn, monitors: monitors, parker: parker) != nil,
            "a frame substantially on-screen still rings"
        )
    }

    mutating func cornerRadiusResolutionRules() {
        let overrides = [
            "net.kovidgoyal.kitty": 6.0,
            "kitty": 12.0,
            "Vivaldi": 8.0,
        ]
        check(
            Engine.resolvedCornerRadius(
                defaultRadius: 10,
                overrides: overrides,
                serverRadius: 20,
                bundleIdentifier: "net.kovidgoyal.kitty",
                ownerName: "kitty"
            ) == 6,
            "bundle identifier override wins over owner name and the server"
        )
        check(
            Engine.resolvedCornerRadius(
                defaultRadius: 10,
                overrides: overrides,
                serverRadius: 20,
                bundleIdentifier: nil,
                ownerName: "kitty"
            ) == 12,
            "owner-name override applies when bundle id is absent"
        )
        check(
            Engine.resolvedCornerRadius(
                defaultRadius: 10,
                overrides: overrides,
                serverRadius: 20,
                bundleIdentifier: "com.example.Untouched",
                ownerName: "Untouched"
            ) == 20,
            "the window server's radius outranks the configured default"
        )
        check(
            Engine.resolvedCornerRadius(
                defaultRadius: 10,
                overrides: overrides,
                serverRadius: 0,
                bundleIdentifier: "com.example.Untouched",
                ownerName: "Untouched"
            ) == 0,
            "a sharp-cornered server answer (0) is honored, not defaulted"
        )
        check(
            Engine.resolvedCornerRadius(
                defaultRadius: 10,
                overrides: overrides,
                serverRadius: nil,
                bundleIdentifier: "com.example.Untouched",
                ownerName: "Untouched"
            ) == 10,
            "unknown apps without a server answer fall back to the configured default"
        )
        check(
            Engine.resolvedCornerRadius(
                defaultRadius: 10,
                overrides: overrides,
                serverRadius: nil,
                bundleIdentifier: nil,
                ownerName: nil
            ) == 10,
            "no identity at all falls back to the default"
        )
    }

    static func cornerBitmap(width: Int, height: Int, radius: Double) -> CornerScanBitmap {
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

    mutating func cornerMeasurementEstimates() {
        let rounded = Self.cornerBitmap(width: 240, height: 240, radius: 40)
        let estimate = CornerMeasurement.estimateRadius(rounded)
        check(estimate != nil, "rounded-corner bitmap yields an estimate")
        if let estimate {
            check(abs(estimate - 40) <= 1.5, "rounded corner estimate is within 1.5 pt (got \(estimate))")
        }

        let sharp = CornerScanBitmap(
            width: 100,
            height: 100,
            pixels: [UInt8](repeating: 255, count: 100 * 100 * 4)
        )
        check(
            CornerMeasurement.estimateRadius(sharp) == 0,
            "fully opaque bitmap measures as sharp (0)"
        )

        let retina = Self.cornerBitmap(width: 480, height: 480, radius: 80)
        let points = CornerMeasurement.estimateRadius(retina, pixelsPerPoint: 2)
        check(points != nil, "retina bitmap yields an estimate")
        if let points {
            check(abs(points - 40) <= 1.5, "retina estimate converts px to points (got \(points))")
        }
    }

    mutating func workspaceStoreNavigation() {
        let monitors = [
            MonitorInfo(id: 7, workArea: Box(x: 0, y: 0, width: 1000, height: 800), frame: Box(x: 0, y: 0, width: 1000, height: 800)),
        ]
        let store = WorkspaceStore(monitors: monitors)

        check(store.workspaceIDs(for: 7) == [1], "only the active workspace exists initially")
        check(store.activeWorkspaceIndex(for: 7) == 0, "first workspace is active")

        store.selectWorkspace(id: 9, for: 7)
        check(store.workspaceIDs(for: 7) == [1, 9], "selecting a new id creates it in order")
        check(store.activeWorkspaceIndex(for: 7) == 1, "selection moves to the new workspace")

        check(store.adjacentWorkspace(for: 7, direction: -1) == 0, "prev from 9 skips missing IDs to workspace 1")
        check(store.adjacentWorkspace(for: 7, direction: 1) == nil, "no workspace after 9")
        check(store.adjacentWorkspaceID(beyond: 5, direction: 1, for: 7) == 9, "id-addressed next skips the gap at 5..9")
        check(store.adjacentWorkspaceID(beyond: 5, direction: -1, for: 7) == 1, "id-addressed previous skips down to 1")
        check(store.adjacentWorkspaceID(beyond: 9, direction: 1, for: 7) == nil, "no id beyond the last workspace")
        check(store.adjacentWorkspaceID(beyond: 1, direction: -1, for: 7) == nil, "no id before the first workspace")

        let insertedBefore = store.selectWorkspace(id: 8, for: 7)
        check(store.workspaceIDs(for: 7) == [1, 8, 9], "relative previous workspace inserts in numeric order")
        check(insertedBefore?.previous == 2, "previous index follows workspace 9 after sorting")
        if let previous = insertedBefore?.previous { store.setActiveWorkspace(index: previous, for: 7) }
        check(store.activeWorkspace(for: 7)?.id == 9, "restoring previous index returns to workspace 9")
        let mapping = store.pruneEmptyInactive(for: 7)
        check(store.workspaceIDs(for: 7) == [9], "empty inactive workspaces disappear like Hyprland")
        check(mapping[2] == 0, "pruning reports the active workspace index remap")

        store.selectWorkspace(id: 1, for: 7)
        store.setActiveWorkspace(index: 0, for: 7)
        check(store.adjacentWorkspace(for: 7, direction: -1) == nil, "no workspace before the first")
        check(store.adjacentWorkspace(for: 7, direction: 1) == 1, "next existing workspace is 9")
    }

    mutating func ipcParsing() {
        check(Ipc.parseArguments(["status"])?.command == "status", "status parses")
        check(Ipc.parseArguments(["focus", "left"])?.args == ["left"], "focus parses args")
        check(Ipc.parseArguments(["pan", "+1"])?.args == ["+1"], "pan parses args")
        check(
            Ipc.parseArguments(["overview"]) == Ipc.Request(command: "overview", args: []),
            "a bare action command forwards for the daemon's per-command error"
        )
        check(Ipc.parseArguments([]) == nil, "empty command line is invalid")
        check(Ipc.parseArguments(["bogus"]) == nil, "unknown commands are rejected")
        check(Ipc.parseArguments(["prepare-restart"])?.command == "prepare-restart", "prepare-restart parses")
    }

    mutating func sessionSightRules() {
        check(SessionSight.isUnavailable(sessionDictionary: nil) == false, "missing session dictionary is not unavailability")
        check(
            SessionSight.isUnavailable(sessionDictionary: [:]) == false,
            "an unlocked on-console dictionary reads available"
        )
        check(
            SessionSight.isUnavailable(sessionDictionary: ["CGSSessionScreenIsLocked": 1]) == true,
            "loginwindow lock flag reads unavailable"
        )
        check(
            SessionSight.isUnavailable(sessionDictionary: ["CGSSessionScreenIsLocked": 0]) == false,
            "lock flag 0 reads available"
        )
        check(
            SessionSight.isUnavailable(
                sessionDictionary: [kCGSessionOnConsoleKey as String: 0]
            ) == true,
            "off-console (fast-user-switch) reads unavailable"
        )
        check(
            SessionSight.isUnavailable(
                sessionDictionary: [kCGSessionOnConsoleKey as String: 1]
            ) == false,
            "on-console unlocked reads available"
        )
    }

    mutating func blindnessVerdictRules() {
        check(
            PresencePolicy.verdict(missing: 0, total: 3, sessionUnavailable: false, streak: 2)
                .allowsRemoval,
            "no vanishing always allows removals"
        )
        check(
            PresencePolicy.verdict(missing: 0, total: 3, sessionUnavailable: false, streak: 2)
                .streak == 0,
            "a sighted pass resets the streak even after a locked dwell"
        )
        for streak in 0...20 {
            let verdict = PresencePolicy.verdict(
                missing: 4, total: 5, sessionUnavailable: true, streak: streak
            )
            check(verdict.allowsRemoval == false, "locked sessions never trust mass vanishing (streak \(streak))")
            check(verdict.streak == streak, "locked dwell neither builds nor resets the streak")
        }
        for (missing, total) in [(1, 1), (1, 2)] {
            let verdict = PresencePolicy.verdict(
                missing: missing, total: total, sessionUnavailable: true, streak: 2
            )
            check(
                verdict.allowsRemoval == false,
                "locked sessions block single/partial vanishing too (\(missing) of \(total))"
            )
            check(verdict.streak == 2, "locked single/partial vanishing holds the streak")
        }
        let ordinary = PresencePolicy.verdict(
            missing: 1, total: 2, sessionUnavailable: false, streak: 2
        )
        check(ordinary.allowsRemoval, "unlocked partial vanishing is an ordinary close")
        check(ordinary.streak == 0, "an ordinary close resets the streak")
        check(
            PresencePolicy.verdict(missing: 3, total: 3, sessionUnavailable: false, streak: 0)
                .allowsRemoval == false,
            "first unlocked blind pass is blocked"
        )
        check(
            PresencePolicy.verdict(missing: 3, total: 3, sessionUnavailable: false, streak: 2)
                .streak == 3,
            "unlocked blind passes build the streak"
        )
        let trusted = PresencePolicy.verdict(
            missing: 3, total: 3, sessionUnavailable: false, streak: 3
        )
        check(trusted.allowsRemoval, "a genuinely unlocked mass close is eventually trusted")
        check(trusted.streak == 0, "trusting the evidence resets the streak")
    }

    mutating func monitorWorkAreaBarReservation() {
        for inset in [0.0, 0.5, 1, 24, 56, 57] {
            let reservation = MonitorInfo.barTopReservation(
                nativeTopInset: inset, barHeight: BarStyle.barHeight
            )
            check(
                inset + reservation >= BarStyle.barHeight,
                "a \(inset)pt native inset starts the tiling area at \(inset + reservation)pt, inside the bar (bottom edge \(BarStyle.barHeight)pt)"
            )
        }
        check(
            MonitorInfo.barTopReservation(nativeTopInset: 0, barHeight: BarStyle.barHeight) == BarStyle.barHeight,
            "menu-bar-less displays reserve the full bar height"
        )
        check(
            MonitorInfo.barTopReservation(nativeTopInset: 24, barHeight: BarStyle.barHeight) == BarStyle.barHeight - 24,
            "a partial native inset reserves only the strip it leaves uncovered"
        )
        check(
            MonitorInfo.barTopReservation(nativeTopInset: 60, barHeight: BarStyle.barHeight) == 0,
            "a native inset taller than the bar reserves nothing"
        )
    }

    mutating func barDisplayPolicy() {
        check(
            MonitorInfo.showsBar(isBuiltIn: true, anyBuiltInPresent: true),
            "the built-in display always shows the bar"
        )
        check(
            !MonitorInfo.showsBar(isBuiltIn: false, anyBuiltInPresent: true),
            "external displays hide the bar while the built-in panel is active"
        )
        check(
            MonitorInfo.showsBar(isBuiltIn: false, anyBuiltInPresent: false),
            "external-only setups keep the bar on every display"
        )
        for (isBuiltIn, anyBuiltIn, expected) in [
            (false, true, 0.0), (false, false, BarStyle.barHeight)
        ] {
            let shown = MonitorInfo.showsBar(isBuiltIn: isBuiltIn, anyBuiltInPresent: anyBuiltIn)
            let reserve = shown
                ? MonitorInfo.barTopReservation(nativeTopInset: 0, barHeight: BarStyle.barHeight)
                : 0
            check(reserve == expected,
                  "reservation follows bar placement (isBuiltIn=\(isBuiltIn), anyBuiltIn=\(anyBuiltIn))")
        }
    }

    mutating func workspaceStoreRebuildMerge() {
        let store = WorkspaceStore(
            monitors: [MonitorInfo(id: 1, workArea: Box(), frame: Box())]
        )
        var second = WorkspaceState()
        second.columns = [[20]]
        check(store.install(workspaces: [(1, WorkspaceState(), [:], nil, nil, false), (2, second, [:], nil, nil, false)], activeID: 2, for: 1))
        store.replaceMonitorsPreservingContexts([])
        check(store.monitors.map(\.id) == [1], "an empty monitor list is a transient, not a removal")
        check(store.workspaceIDs(for: 1) == [1, 2], "the transient keeps workspaces")
        check(store.activeWorkspace(for: 1)?.id == 2, "the transient keeps the active workspace")
        store.replaceMonitorsPreservingContexts([MonitorInfo(id: 9, workArea: Box(), frame: Box())])
        check(store.workspaceIDs(for: 9) == [1], "a display-id change seeds a fresh default context")
    }
}

@testable import WmCore
import AppKit
import CoreVideo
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
        let coordinator = SelfTest.overviewCoordinator(for: engine)
        coordinator.open()
        check(coordinator.isOpen && coordinator.openMonitorID == a.id, "fixture opens the overview presenting on the primary")
        _ = engine.updateDisplayContexts(to: [b])
        coordinator.refresh()
        check(!coordinator.isOpen, "detaching the presenting display closes the overview")
        check(coordinator.openMonitorID == nil, "the closed overview carries no presenting monitor")
    }

    /// An isolated engine whose every monitor shows one workspace with the given columns of
    /// tiled windows, and an overview coordinator for it that is not open yet.
    static func overviewSelectionFixture(
        monitors: [(info: MonitorInfo, columns: [[WindowId]])], pointer: Point
    ) -> (Engine, OverviewCoordinator) {
        let engine = Self.isolatedEngine(config: Config(), monitors: monitors.map(\.info))
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = Dictionary(uniqueKeysWithValues: monitors.map { ($0.info.id, 7) })
        engine.stateWriter = StateWriter { _ in true }
        for entry in monitors {
            let workspace = engine.store.activeWorkspace(for: entry.info.id)!
            workspace.state = WorkspaceState(columns: entry.columns, nextGroupId: 1)
            for id in entry.columns.flatMap({ $0 }) {
                engine.catalog.register(Self.isolatedRecord(id, on: entry.info, space: 7))
            }
        }
        engine.readPointerLocation = { pointer }
        let coordinator = SelfTest.overviewCoordinator(for: engine)
        return (engine, coordinator)
    }

    private static func named(_ id: WindowId?) -> String {
        id.map(String.init) ?? "nil"
    }

    private static func display(_ id: MonitorId, x: Double) -> MonitorInfo {
        MonitorInfo(
            id: id, workArea: Box(x: x, y: 0, width: 1000, height: 800),
            frame: Box(x: x, y: 0, width: 1000, height: 800)
        )
    }

    mutating func overviewArrowsSelectTheNeighbouringWindow() {
        let a = Self.display(811, x: 0)
        let (engine, c) = Self.overviewSelectionFixture(
            monitors: [(a, [[1], [2], [3]])], pointer: Point(x: 500, y: 400))
        defer { withExtendedLifetime(engine) {} }
        c.open()
        check(c.isOpen && c.openMonitorID == a.id, "fixture: the overview opens on the only display")
        c.select(3)
        c.moveSelection(left: true)
        check(c.selection == 3 - 1, "Left from the last column selects the column before it (got \(Self.named(c.selection)))")
        c.moveSelection(left: true)
        check(c.selection == 1, "Left again reaches the first column (got \(Self.named(c.selection)))")
        c.moveSelection(left: false)
        check(c.selection == 2, "Right from the first column selects the next one (got \(Self.named(c.selection)))")
        c.close()
        let (rowEngine, rows) = Self.overviewSelectionFixture(
            monitors: [(a, [[1, 2, 3]])], pointer: Point(x: 500, y: 400))
        defer { withExtendedLifetime(rowEngine) {} }
        rows.open()
        rows.select(3)
        rows.moveSelection(up: true)
        check(rows.selection == 2, "Up from the bottom row selects the row above (got \(Self.named(rows.selection)))")
        rows.moveSelection(up: false)
        check(rows.selection == 3, "Down from the middle row selects the row below (got \(Self.named(rows.selection)))")
        rows.close()
    }

    mutating func overviewArrowsCrossDisplaysAtTheSharedEdge() {
        let a = Self.display(812, x: 0)
        let b = Self.display(813, x: 1000)
        let (engine, c) = Self.overviewSelectionFixture(
            monitors: [(a, [[10], [11]]), (b, [[20], [21]])], pointer: Point(x: 500, y: 400))
        defer { withExtendedLifetime(engine) {} }
        c.open()
        check(c.openMonitorID == a.id, "fixture: the overview presents on the display under the pointer")
        c.select(11)
        c.moveSelection(left: false)
        check(c.selection == 20, "Right into the next display selects its window nearest the shared edge (got \(Self.named(c.selection)))")
        c.select(20)
        c.moveSelection(left: true)
        check(c.selection == 11, "Left back into the first display selects its window nearest the shared edge (got \(Self.named(c.selection)))")
        c.close()
    }

    mutating func overviewSelectionReAnchorsWhenItsWindowCloses() {
        let a = Self.display(814, x: 0)
        let (engine, c) = Self.overviewSelectionFixture(
            monitors: [(a, [[1], [2]])], pointer: Point(x: 500, y: 400))
        defer { withExtendedLifetime(engine) {} }
        c.open()
        c.select(2)
        let workspace = engine.store.activeWorkspace(for: a.id)!
        Model.remove(&workspace.state, 2, policy: LayoutPolicy(visibleColumns: 2))
        workspace.state.focused = 1
        engine.catalog.forget(2)
        c.refresh()
        c.moveSelection(up: true)
        check(c.selection == 1, "the accent moves to the window its workspace focuses once the selected one is gone (got \(Self.named(c.selection)))")
        c.close()
    }

    /// The overview draws with the configuration as it is now: a reload reaches it without a
    /// restart.
    mutating func overviewFollowsTheConfiguration() {
        let a = Self.display(815, x: 0)
        let (engine, c) = Self.overviewSelectionFixture(
            monitors: [(a, [[1]])], pointer: Point(x: 500, y: 400))
        defer { withExtendedLifetime(engine) {} }
        check(c.config.overviewMaximumScale == engine.config.overviewMaximumScale,
              "the overview starts from the engine's configuration")
        var reloaded = engine.config
        reloaded.overviewMaximumScale = 0.5
        reloaded.overviewSidebarBackground = "#101010"
        reloaded.animationDurationMs = 140
        engine.reloadConfig(reloaded)
        check(c.config.overviewMaximumScale == 0.5 && c.config.overviewSidebarBackground == "#101010"
            && c.config.animationDurationMs == 140,
              "after a reload the overview reads the reloaded configuration")
    }

    mutating func overviewCenteredSlotSurvivesPrune() {
        func card(_ id: Int, active: Bool = false) -> OverviewWorkspace {
            OverviewWorkspace(
                workspaceIndex: id, workspaceID: id, active: active,
                pinned: nil, tiledBoxes: [:], floatingBoxes: [:],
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
        manager.slotPixelSizes = [id: CaptureManager.Size(width: 120, height: 80)]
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

    mutating func overviewCaptureDrainWaitsForStopAcknowledgement() {
        let activity = DispatchGroup()
        var stops: [() -> Void] = []
        let capture = CaptureManager.StreamLifetime(activity: activity) { stops.append($0) }

        capture.retire()
        check(stops.isEmpty, "closing during startup must not stop a stream that has not started")
        check(activity.wait(timeout: .now()) == .timedOut, "shutdown waits for the pending start")

        capture.didStart(successfully: true)
        capture.retire()
        check(stops.count == 1, "a late start is stopped once")
        check(activity.wait(timeout: .now()) == .timedOut, "shutdown waits for the stop acknowledgement")

        stops.first?()
        check(activity.wait(timeout: .now()) == .success, "the daemon may exit after the stop is acknowledged")

        let failed = CaptureManager.StreamLifetime(activity: activity) { stops.append($0) }
        failed.retire()
        failed.didStart(successfully: false)
        check(stops.count == 1 && activity.wait(timeout: .now()) == .success,
              "a failed start leaves nothing to stop or wait for")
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
                == CaptureManager.Size(width: 1346, height: 1746),
            "capture slot pixels round the scaled logical box"
        )
        check(
            Engine.captureSlotPixels(for: Box(x: 0, y: 0, width: 0, height: 0), scale: 2.0)
                == CaptureManager.Size(width: 1, height: 1),
            "capture slot pixels floor degenerate boxes at 1 px"
        )

        let cardStream = CaptureManager.streamDimensions(
            nativeWidth: 2992,
            nativeHeight: 1932,
            slotWidth: 640,
            slotHeight: 400
        )
        check(
            cardStream.width == 640 && cardStream.height == 400,
            "a stream comes at its card's size, not at the window's"
        )
        let unsizedStream = CaptureManager.streamDimensions(
            nativeWidth: 2992,
            nativeHeight: 1932,
            slotWidth: nil,
            slotHeight: nil
        )
        check(
            unsizedStream.width == 2992 && unsizedStream.height == 1932,
            "a card without a slot streams at the window's native resolution"
        )
        let smallWindowStream = CaptureManager.streamDimensions(
            nativeWidth: 1000,
            nativeHeight: 600,
            slotWidth: 2000,
            slotHeight: 1500
        )
        check(
            smallWindowStream.width == 1000 && smallWindowStream.height == 750,
            "a stream never upscales a window smaller than its card"
        )
        let cappedStream = CaptureManager.streamDimensions(
            nativeWidth: 6016,
            nativeHeight: 3384,
            slotWidth: 8000,
            slotHeight: 6000
        )
        check(
            max(cappedStream.width, cappedStream.height) == CaptureManager.maximumStreamDimension,
            "stream sizing caps a card larger than the cap on the longest side"
        )
        let cappedNative = CaptureManager.streamDimensions(
            nativeWidth: 6016,
            nativeHeight: 3384,
            slotWidth: nil,
            slotHeight: nil
        )
        check(
            max(cappedNative.width, cappedNative.height) == CaptureManager.maximumStreamDimension,
            "stream sizing caps pathological native sizes on the longest side"
        )
    }

    mutating func captureFramePixels() {
        func frame(width: Int, height: Int, fill: UInt8, rowAlignment: Int = 1) -> CVPixelBuffer {
            var buffer: CVPixelBuffer?
            let attributes: [CFString: Any] = [
                kCVPixelBufferIOSurfacePropertiesKey: [:],
                kCVPixelBufferBytesPerRowAlignmentKey: rowAlignment,
            ]
            CVPixelBufferCreate(
                nil, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer
            )
            let pixelBuffer = buffer!
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            let base = CVPixelBufferGetBaseAddress(pixelBuffer)!.assumingMemoryBound(to: UInt8.self)
            let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
            for row in 0..<height {
                for column in 0..<width {
                    let at = base + row * rowBytes + column * 4
                    for component in 0..<3 { at[component] = fill }
                    at[3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            return pixelBuffer
        }
        func pixel(_ image: CGImage, x: Int, y: Int) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let context = CGContext(
                data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let at = (y * image.width + x) * 4
            return Array(data[at..<(at + 4)])
        }

        let card = CaptureManager.WindowCapture(
            windowID: 77, pixelWidth: 4, pixelHeight: 2, streamWidth: 4, streamHeight: 2
        )
        check(card.withImage { $0.width } == nil, "a card without a frame has no image")
        card.store(frame(width: 4, height: 2, fill: 200))
        guard let first = card.image() else {
            check(false, "a frame gives the card an image")
            return
        }
        check(first.width == 4 && first.height == 2, "a frame is stored at the card's size")
        check(pixel(first, x: 1, y: 1) == [200, 200, 200, 255], "the image shows the frame's pixels")
        card.store(frame(width: 4, height: 2, fill: 40, rowAlignment: 64))
        check(
            pixel(first, x: 3, y: 0) == [40, 40, 40, 255],
            "the card keeps one buffer: the next frame fills it, rows wider than its pixels included"
        )
        check(card.withImage { $0.width } == 4, "a draw under the card's lock sees the image")
        card.store(frame(width: 8, height: 4, fill: 90))
        let scaled = card.image()
        check(scaled?.width == 4 && scaled?.height == 2, "a frame of another size is scaled to the card")
        if let scaled, let component = pixel(scaled, x: 2, y: 1).first {
            check(abs(Int(component) - 90) <= 1, "the scaled frame keeps its colour")
        }
        card.store(Self.plainImage(width: 4, height: 2))
        check(card.image()?.width == 4, "a seed or first image still stores as its own image")
    }

    mutating func captureStreamOrder() {
        check(
            CaptureManager.streamOrder(
                startOrder: [5, 3, 5],
                wanted: [3, 5, 9],
                areas: [5: 60, 3: 50, 9: 100]
            ) == [5, 3, 9],
            "prioritized windows keep their order and duplicates are dropped"
        )
        check(
            CaptureManager.streamOrder(
                startOrder: [],
                wanted: [1, 2, 3],
                areas: [1: 10, 2: 30, 3: 20]
            ) == [2, 3, 1],
            "the remaining windows start largest first"
        )
        check(
            CaptureManager.streamOrder(
                startOrder: [],
                wanted: [7, 4, 6, 8],
                areas: [7: 10, 8: 10]
            ) == [7, 8, 4, 6],
            "ties and windows without a slot size fall back to ascending id"
        )
        check(
            CaptureManager.streamOrder(
                startOrder: [5, 99],
                wanted: [5],
                areas: [:]
            ) == [5],
            "windows that are not wanted are dropped"
        )
        let wanted: Set<WindowId> = [1, 2, 3, 4]
        let ordered = CaptureManager.streamOrder(
            startOrder: [4, 1],
            wanted: wanted,
            areas: [1: 50, 2: 80, 3: 20]
        )
        check(
            Set(ordered) == wanted && ordered.count == wanted.count,
            "the stream order is a permutation of the wanted windows"
        )
    }

    mutating func captureImageRequestSize() {
        let slot = CaptureManager.Size(width: 436, height: 260)
        check(
            CaptureManager.imageRequestSize(slot: slot) == slot,
            "an image requested before the streams stores at the card's slot size"
        )
        check(
            CaptureManager.imageRequestSize(slot: nil)
                == CaptureManager.Size(width: 160, height: 200),
            "a card without a slot size stores its image at a plain default"
        )
    }

    mutating func captureRefusedImageLeavesTheRevealGate() {
        let manager = CaptureManager(activeIntervalMs: 33, idleIntervalMs: 2000)
        let refused = WindowId(991_083)
        let imaged = WindowId(991_084)
        var arrivals: [WindowId] = []
        var refusals = 0
        manager.onFrameArrival = { arrivals.append($0) }
        manager.onImageRefused = { refusals += 1 }
        manager.wanted = [refused, imaged]
        manager.requestFirstImages()
        manager.noteFirstImage(refused, nil)
        check(manager.imageRefused == [refused] && refusals == 1,
              "a refused first image is reported once for its open")
        manager.noteFirstImage(refused, nil)
        check(refusals == 1, "a second refusal of the same card is not news")
        manager.noteFirstImage(imaged, Self.plainImage(width: 120, height: 80))
        check(manager.firstFrameWindowIDs() == [imaged] && manager.imageRefused == [refused],
              "an image that lands makes its card ready and leaves the refused card refused")
        manager.capture(for: refused)?.store(Self.plainImage(width: 120, height: 80))
        manager.imageArrived(refused)
        check(manager.imageRefused.isEmpty && arrivals == [imaged, refused],
              "a stream frame for a refused card puts it back in play")
        manager.noteFirstImage(refused, nil)
        check(manager.imageRefused.isEmpty, "a card that holds an image is never refused")

        let wanted: Set<WindowId> = [refused, imaged]
        let gate = OverviewAppearance.revealGateWanted(
            all: wanted, activeWorkspace: wanted, imageRefused: [refused])
        check(gate == [imaged], "the reveal gate leaves out the card whose image was refused")
        check(
            OverviewAppearance.contentReadyToPresent(wanted: gate, ready: [imaged], timedOut: false),
            "the overview reveals without waiting for the refused card"
        )
        check(
            OverviewAppearance.revealGateWanted(all: wanted, activeWorkspace: nil, imageRefused: [991_085])
                == wanted,
            "a refusal outside the wanted set changes nothing"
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
            OverviewAppearance.revealGateWanted(all: [1, 2, 3], activeWorkspace: [1]) == [1],
            "overview's reveal waits for the presented monitor's active workspace only"
        )
        check(
            OverviewAppearance.revealGateWanted(all: [1, 2], activeWorkspace: [2, 9]) == [2],
            "overview's reveal ignores active windows the capture does not want"
        )
        check(
            OverviewAppearance.revealGateWanted(all: [1, 2, 3], activeWorkspace: []).isEmpty,
            "overview's reveal waits for nothing when the active workspace is empty"
        )
        check(
            OverviewAppearance.revealGateWanted(all: [1, 2, 3], activeWorkspace: nil) == [1, 2, 3],
            "overview's reveal waits for every thumbnail when no monitor is presented"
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
            OverviewAppearance.borderWidth(size: 0, scale: 4) == 0,
            "a border of size 0 draws no ring at any scale"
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

    mutating func overviewBackdropDrawRules() {
        check(
            OverviewAppearance.backdropInterpolation(scale: 1, backingScale: 1) == .none,
            "a one-to-one backdrop blit does not resample"
        )
        check(
            OverviewAppearance.backdropInterpolation(scale: 0.5, backingScale: 2) == .none,
            "one picture pixel per backing pixel does not resample"
        )
        check(
            OverviewAppearance.backdropInterpolation(scale: 0.5, backingScale: 1) == .high,
            "a downscaled backdrop resamples"
        )
        check(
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
            check(false, "the backdrop bitmap context builds")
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
        check(blackEverywhere(), "a backdrop with no picture fills the bounds black")

        if let quadrants = Self.backdropQuadrants(width: side, height: side) {
            OverviewAppearance.drawBackdrop(
                quadrants, in: bounds, backingScale: 1, progress: 1, context: canvas
            )
            check(quadrantCorners(), "a one-to-one backdrop puts each quadrant in its corner, upright")
            check(opaqueEverywhere(), "a one-to-one backdrop covers the whole bounds")
        } else {
            check(false, "the quadrant image builds")
        }

        if let small = Self.backdropQuadrants(width: 32, height: 32) {
            OverviewAppearance.drawBackdrop(
                small, in: bounds, backingScale: 1, progress: 1, context: canvas
            )
            check(
                quadrantCorners(),
                "a picture smaller than the bounds is upscaled to fill, not letterboxed"
            )
            check(opaqueEverywhere(), "a smaller picture's upscale leaves no bar")
            let left = sample(31, 16)
            let right = sample(32, 16)
            check(
                (left.red > 8 && left.green > 8) || (right.red > 8 && right.green > 8),
                "an upscaled backdrop blends across a picture pixel boundary (left \(left.red),\(left.green), right \(right.red),\(right.green))"
            )
        } else {
            check(false, "the small quadrant image builds")
        }

        if let panorama = Self.backdropPanorama(width: 64, height: 16) {
            OverviewAppearance.drawBackdrop(
                panorama, in: bounds, backingScale: 1, progress: 1, context: canvas
            )
            check(
                quadrantCorners(),
                "a picture cropped to the cover keeps its own corner colours"
            )
            check(opaqueEverywhere(), "the cover fills the bounds, so no bar shows")
            var markers = 0
            for y in 0..<side {
                for x in 0..<side {
                    let pixel = sample(x, y)
                    if matches(pixel, (255, 0, 255)) || matches(pixel, (0, 255, 255)) {
                        markers += 1
                    }
                }
            }
            check(
                markers == 0,
                "a picture wider than the bounds is cropped on that axis, not letterboxed (\(markers) marker pixels)"
            )
        } else {
            check(false, "the panorama image builds")
        }
    }

    static func backdropQuadrants(width: Int, height: Int) -> CGImage? {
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
    static func backdropPanorama(width: Int, height: Int) -> CGImage? {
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

        [plugin.wallpaper]
        directory = "/nix/store/wallpapers"

        [plugin.agent-monitor]
        remote-hosts = ["buildbox", "user@desktop"]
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
        check(near(config.animationDurationMs, 100), "duration-ms parsed")
        check(near(config.overviewMaximumScale, 0.8), "maximum-scale parsed")
        check(near(config.captureFrameIntervalMs, 40), "frame-interval-ms parsed")
        check(near(config.captureIdleFrameIntervalMs, 2000), "idle-frame-interval-ms parsed")
        check(config.panel.apps.count == 2, "panel app sections parse in file order")
        check(config.panel.apps[0].bundleIdentifier == "com.vivaldi.Vivaldi", "first panel slot's bundle id parsed")
        check(config.panel.apps[0].ownerName == "Vivaldi", "first panel slot's owner name parsed")
        check(config.panel.apps[0].launchArgument == "--new-window", "first panel slot's launch argument parsed")
        check(config.panel.apps[1].bundleIdentifier == "net.kovidgoyal.kitty", "second panel slot's bundle id parsed")
        check(config.panel.apps[1].titleContains == "overflow-panel", "second panel slot's title filter parsed")
        check(config.panel.apps[1].launchArgument == "--title overflow-panel second", "second panel slot's launch argument parsed")
        check(near(config.panel.widthFraction, 0.25), "panel width fraction parsed")
        check(near(config.panel.width, 420), "panel width parsed")
        check(
            load.sections["plugin.wallpaper"] == ["directory": "\"/nix/store/wallpapers\""],
            "the plugin.wallpaper section is stored for the plugin, quotes included"
        )

        check(!configIssues("visible-columns = 5").isEmpty, "out-of-range columns rejected")
        check(!configIssues("[layout]\ninner-gap = -1").isEmpty, "negative inner gap rejected")
        check(!configIssues("[layout]\nouter-gap = -1").isEmpty, "negative outer gap rejected")
        check(!configIssues("[border]\nsize = -1").isEmpty, "negative border size rejected")
        check(!configIssues("[border]\ncorner-radius = -1").isEmpty, "negative corner radius rejected")
        check(!configIssues("[border.corner-radius-overrides]\n\"kitty\" = -1").isEmpty, "negative corner override rejected")
        check(!configIssues("[border]\nactive-color = \"nope\"").isEmpty, "malformed border color rejected")
        check(
            !configIssues("[border]\nglow-color = \"#7aa2f7\"").isEmpty,
            "the glow keys moved to [plugin.active-border]; the core [border] section refuses them"
        )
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
        check(!configIssues("visible-columns = two").isEmpty, "non-numeric value reported")

        let defaults = Config()
        check(defaults.visibleColumns == 2, "default density is 2")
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
        check(near(defaults.animationDurationMs, 0), "default duration is 0 (instant switches)")
        check(near(defaults.overviewMaximumScale, 0.9), "default overview scale is 0.9")
    }

    mutating func configParsesCommaBearingRemoteAgentHost() {
        let text = """
        visible-columns = 3

        [panel]
        width-fraction = 0.25
        width = 420

        [plugin.agent-monitor]
        remote-hosts = [ "build,alias", "buildbox" ]
        """
        let config = Config.parse(text).config
        check(
            config.visibleColumns == 3 && near(config.panel.widthFraction, 0.25) && near(config.panel.width, 420),
            "settings beside a comma-bearing host keep the values the document gives them"
        )
    }

    mutating func configStoresPluginSectionsUnjudged() {
        let stored = Config.parse("[plugin.caps-overlay]\nenabled = x")
        check(
            stored.issues.isEmpty && stored.sections["plugin.caps-overlay"] == ["enabled": "x"]
                && !Config.coreSections.contains("plugin.caps-overlay"),
            "core stores [plugin.caps-overlay] for the plugin and judges none of its keys"
        )
    }

    mutating func configBoundsRejectOutOfRangeValues() {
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
            ("panel", "width"), ("panel", "width-fraction"),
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
        check(frame.x == -399, "left-corner x retains exactly one point")
        check(frame.y == 799, "corner y retains exactly one point")
        check(frame.x + frame.width == 1, "left corner has a 1pt horizontal intersection")
        check(frame.y == single[0].workArea.y + single[0].workArea.height - 1, "left corner has a 1pt vertical intersection")
        check(parker.isParked(frame, monitors: single), "left corner counts as parked")

        let rightFrame = parker.parkedFrame(windowSize: (400, 300), monitor: single[0], corner: .bottomRight)
        check(rightFrame.x == 999, "right-corner x retains exactly one point")
        check(rightFrame.y == 799, "right corner has a 1pt vertical intersection")
        check(parker.isParked(rightFrame, monitors: single), "right corner counts as parked")
        check(parker.parkedMonitor(of: frame, monitors: single) == 1, "single monitor: corner frame attributes to it")
        let clamped = Box(x: frame.x, y: 768, width: 400, height: 300)
        check(parker.parkedMonitor(of: clamped, monitors: single) == 1,
              "a window the platform kept 32 points of is still parked")
        let titled = Box(x: frame.x, y: 772, width: 400, height: 300)
        check(parker.parkedMonitor(of: titled, monitors: single) == 1,
              "a window whose title bar the platform kept is still parked")
        check(
            parker.parkedMonitor(of: Box(x: frame.x, y: 740, width: 400, height: 300), monitors: single) == nil,
            "a window 60 points above the corner is not parked"
        )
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
                nativeTopInset: inset, barHeight: MonitorInfo.barHeight
            )
            check(
                inset + reservation >= MonitorInfo.barHeight,
                "a \(inset)pt native inset starts the tiling area at \(inset + reservation)pt, inside the bar (bottom edge \(MonitorInfo.barHeight)pt)"
            )
        }
        check(
            MonitorInfo.barTopReservation(nativeTopInset: 0, barHeight: MonitorInfo.barHeight) == MonitorInfo.barHeight,
            "menu-bar-less displays reserve the full bar height"
        )
        check(
            MonitorInfo.barTopReservation(nativeTopInset: 24, barHeight: MonitorInfo.barHeight) == MonitorInfo.barHeight - 24,
            "a partial native inset reserves only the strip it leaves uncovered"
        )
        check(
            MonitorInfo.barTopReservation(nativeTopInset: 60, barHeight: MonitorInfo.barHeight) == 0,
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
            (false, true, 0.0), (false, false, MonitorInfo.barHeight)
        ] {
            let shown = MonitorInfo.showsBar(isBuiltIn: isBuiltIn, anyBuiltInPresent: anyBuiltIn)
            let reserve = shown
                ? MonitorInfo.barTopReservation(nativeTopInset: 0, barHeight: MonitorInfo.barHeight)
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
        check(store.install(workspaces: [(1, WorkspaceState(), [:], nil), (2, second, [:], nil)], activeID: 2, for: 1))
        store.replaceMonitorsPreservingContexts([])
        check(store.monitors.map(\.id) == [1], "an empty monitor list is a transient, not a removal")
        check(store.workspaceIDs(for: 1) == [1, 2], "the transient keeps workspaces")
        check(store.activeWorkspace(for: 1)?.id == 2, "the transient keeps the active workspace")
        store.replaceMonitorsPreservingContexts([MonitorInfo(id: 9, workArea: Box(), frame: Box())])
        check(store.workspaceIDs(for: 9) == [1], "a display-id change seeds a fresh default context")
    }
}

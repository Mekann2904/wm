import AppKit
import CoreMedia
import CoreVideo
import Foundation
import WmCore
import WmDarwin
import WmKernel
import WmRuntime
import WmWidgets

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
            WindowClassification.isThemeWidgetControlMirror(
                subrole: "AXDialog",
                bounds: Box(x: 20, y: 52, width: 66, height: 20),
                childBundleIdentifiers: [service]
            ),
            "macOS 26 title-bar control mirror is unmanaged"
        )
        check(
            !WindowClassification.isThemeWidgetControlMirror(
                subrole: "AXDialog",
                bounds: Box(x: 20, y: 52, width: 600, height: 400),
                childBundleIdentifiers: [service]
            ),
            "ordinary dialog embedding themed controls remains manageable"
        )
        check(
            WindowClassification.isThemeWidgetControlMirror(
                subrole: "AXDialog",
                bounds: Box(x: 20, y: 52, width: 66, height: 20),
                childBundleIdentifiers: ["net.kovidgoyal.kitty"]
            ),
            "creation-time title-bar mirror is identified before child service settles"
        )
        check(
            !WindowClassification.isThemeWidgetControlMirror(
                subrole: "AXDialog",
                bounds: Box(x: 20, y: 52, width: 80, height: 30),
                childBundleIdentifiers: ["com.example.Helper"]
            ),
            "unrelated small dialog is not identified as title-bar chrome"
        )
    }

    mutating func unmanagedWineOwnerRule() {
        check(WindowClassification.layoutSubrole("AXUnknown", title: "Steam", steam: true) == "AXStandardWindow",
              "Wine's borderless Steam library enters the standard tile path")
        check(WindowClassification.layoutSubrole("AXUnknown", title: "Steam", steam: false) == "AXUnknown"
              && WindowClassification.layoutSubrole("AXUnknown", title: "Friends", steam: true) == "AXUnknown",
              "a title alone or a Steam popup does not qualify an unknown surface")
        check(WineProcess.identify(#"C:\Program Files (x86)\Steam\bin\cef\cef.win64\steamwebhelper.bridge-real.exe"#) == .steam,
              "the bridge's CEF owner supplies the Windows Steam library")
        check(WineProcess.identify("/prefix/Steam/Steam.exe") == .steam, "Steam client accepts a Unix path")
        check(WineProcess.identify(#"D:\SteamApps\common\Dungeons\Game.exe"#) == .game,
              "a Steam game is focusable but not a Steam client")
        check(WineProcess.identify("/Steam/steamapps/common/Example/Steam.exe") == .game,
              "a game installation cannot opt into tiling by using a Steam executable name")
        check(WineProcess.identify("notsteam.exe") == .other, "unrelated Wine applications remain excluded")
        func window(_ pid: pid_t, layer: Int = 0, visible: Bool = true) -> CGWindowSnapshot {
            CGWindowSnapshot(id: WindowId(pid), pid: pid, layer: layer, ownerName: "wine", bounds: nil, onScreen: visible)
        }
        let owners: [pid_t: WineProcess] = [1: .other, 2: .steam, 3: .game]
        let client = [window(1), window(2), window(3, layer: 8)]
        check(GameFocus.target(in: client, owner: { owners[$0] })?.id == 2,
              "game focus falls back to the visible Steam client, not an overlay")
        check(GameFocus.target(in: client + [window(3, visible: false)], owner: { owners[$0] })?.id == 3,
              "a game on another desktop takes priority over the Steam client")
        check(GameFocus.target(in: [window(1), window(2, visible: false)], owner: { owners[$0] }) == nil,
              "hidden Steam helpers and unrelated apps are not focus targets")
        check(WindowClassification.isWineExecutableName("wine"), "wine loader is identified")
        check(WindowClassification.isWineExecutableName("wine64"), "wine64 loader is excluded")
        check(WindowClassification.isWineExecutableName("wine.real"), "wine.real loader is excluded")
        check(WindowClassification.isWineExecutableName("wine-preloader"), "wine-preloader is excluded")
        check(WindowClassification.isWineExecutableName("wineserver"), "wineserver is excluded")
        check(WindowClassification.isWineExecutableName("wineserver.real"), "wineserver.real is excluded")
        check(!WindowClassification.isWineExecutableName("kitty"), "kitty stays managed")
        check(!WindowClassification.isWineExecutableName("Vivaldi"), "Vivaldi stays managed")
        check(!WindowClassification.isWineExecutableName("Obsidian"), "Obsidian stays managed")
        check(!WindowClassification.isWineExecutableName("Steam Helper"), "window-server owner names are not executable names")
        check(!WindowClassification.isUnmanagedProcess(pid: -1), "absent pid is not wine")
        check(!WindowClassification.isUnmanagedProcess(pid: getpid()), "self is not wine")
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

    mutating func overviewMixedBackingScaleCaptureBuffersMatchDrawnRects() {
        captureSlotsMatchDrawnRects(
            presented: MonitorInfo(id: 841, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                                   frame: Box(x: 0, y: 0, width: 1000, height: 800), backingScale: 2),
            sidebar: MonitorInfo(id: 842, workArea: Box(x: 1000, y: 0, width: 1000, height: 800),
                                 frame: Box(x: 1000, y: 0, width: 1000, height: 800), backingScale: 1),
            windows: (presented: WindowId(71), sidebar: WindowId(72)),
            sidebarWorkspaces: 1,
            geometry: "Retina presenting with 1x sidebar"
        )
        captureSlotsMatchDrawnRects(
            presented: MonitorInfo(id: 851, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                                   frame: Box(x: 0, y: 0, width: 1000, height: 800), backingScale: 1),
            sidebar: MonitorInfo(id: 852, workArea: Box(x: 1000, y: 0, width: 1000, height: 800),
                                 frame: Box(x: 1000, y: 0, width: 1000, height: 800), backingScale: 2),
            windows: (presented: WindowId(81), sidebar: WindowId(82)),
            sidebarWorkspaces: 1,
            geometry: "1x presenting with Retina sidebar"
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
        Self.scriptedPlatform(of: engine).pointer = { Point(x: 500, y: 400) }
        for (monitor, id) in [(a, windows.presented), (b, windows.sidebar)] {
            let record = WindowRecord(
                windowID: id, pid: 993_001,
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
            let slot = Self.scriptedPictures(of: engine).want?.cards[id]?.slot
            let drawn = drawnRect(id, on: monitor)
            check(
                slot != nil && drawn != nil,
                "\(geometry): window \(id) gets a capture buffer and a drawn rect while the overview presents"
            )
            if let slot, let drawn {
                let drawnWidth = drawn.width * a.backingScale
                let drawnHeight = drawn.height * a.backingScale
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

    mutating func aThumbnailAlwaysComesInTheThumbnailFormat() {
        // A picture the size of its slot came back as it was captured, in the layout and the colour
        // space of the capture. Drawn into a card it makes CoreGraphics keep a converted copy.
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let captured = Self.plainImage(width: 120, height: 80)
        let same = DarwinPictures.downscale(captured, toWidth: 120, height: 80)
        check(same !== captured, "a capture of the slot size is not passed through in its capture layout")
        let little = CGBitmapInfo.byteOrder32Little.rawValue
        check(same.alphaInfo == .premultipliedFirst
                && same.bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue == little
                && same.bitsPerPixel == 32 && same.colorSpace == sRGB,
              "a thumbnail is BGRA in sRGB (got \(same.bitmapInfo.rawValue) \(same.colorSpace.map { String(describing: $0) } ?? "nil"))")
        check(same === DarwinPictures.downscale(same, toWidth: 120, height: 80),
              "a picture already in the thumbnail format is passed through")
    }

    /// A picture of one colour in a given layout and colour space; nil for a layout CoreGraphics
    /// does not draw in.
    static func bitmapImage(width: Int, height: Int, info: CGBitmapInfo, space: CGColorSpace) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: info.rawValue
        ) else { return nil }
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// The layout test of a thumbnail matched the alpha field of the bitmap info as a flag,
    /// `raw & alpha == alpha`, and alpha is an enumeration in the low five bits: premultipliedFirst
    /// (2) is also the low bits of noneSkipFirst (6, the BGRX of an opaque capture) and of last (3).
    /// A capture of the slot's size in one of those came back as it was, and a card that drew it
    /// made CoreGraphics keep a converted copy.
    mutating func aBgrxCaptureIsNotTakenForAThumbnail() {
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let little = CGBitmapInfo.byteOrder32Little.rawValue
        for alpha in [CGImageAlphaInfo.noneSkipFirst, .last] {
            guard let captured = Self.bitmapImage(
                width: 120, height: 80, info: CGBitmapInfo(rawValue: alpha.rawValue | little), space: sRGB) else {
                continue
            }
            check(captured.alphaInfo == alpha, "fixture: the capture keeps its \(alpha) layout (got \(captured.alphaInfo))")
            let drawn = DarwinPictures.downscale(captured, toWidth: 120, height: 80)
            check(drawn !== captured && drawn.alphaInfo == .premultipliedFirst && drawn.bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue == little,
                  "a \(alpha) capture of the slot size is redrawn BGRA (got \(drawn === captured ? "passed through" : String(describing: drawn.alphaInfo)))")
        }
        guard let bgra = Self.bitmapImage(
            width: 120, height: 80, info: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | little), space: sRGB) else {
            check(false, "fixture: CoreGraphics draws a BGRA picture")
            return
        }
        check(DarwinPictures.downscale(bgra, toWidth: 120, height: 80) === bgra,
              "a premultiplied BGRA capture of the slot size is passed through")
    }

    private static func picturesWithoutCapture() -> DarwinPictures {
        let pictures = DarwinPictures()
        #if DEBUG
        pictures.imageTaker = { _, _, _ in nil }
        #endif
        return pictures
    }

    mutating func overviewSeedsSnapshotsAtOpen() {
        let pictures = DarwinPictures()
        let id = WindowId(991_082)
        pictures.want(PictureWant(
            cards: [id: PictureCard(slot: PictureSize(width: 120, height: 80))], order: [id], frameIntervalMs: 33))
        let original = Self.plainImage(width: 480, height: 320)
        let downscaled = DarwinPictures.downscale(original, toWidth: 120, height: 80)
        check(downscaled.width == 120 && downscaled.height == 80,
              "snapshot seeding downscales to the slot size")
        pictures.installSeededSnapshots([(id, downscaled)])
        check(pictures.picture(id)?.image()?.width == 120,
              "a seeded window exposes its thumbnail without a stream")
        check(pictures.ready().contains(id),
              "the reveal predicate counts a seeded window as ready")
        let cropped = DarwinPictures.cropRect(
            windowFrame: Box(x: 100, y: 50, width: 400, height: 300),
            captureRect: Box(x: 0, y: 0, width: 1000, height: 600),
            imageWidth: 2000,
            imageHeight: 1200
        )
        check(
            cropped == CGRect(x: 200, y: 100, width: 800, height: 600),
            "batch capture cropRect scales window frame into Retina image pixels (got \(String(describing: cropped)))"
        )
        Trace.Metrics.reset()
        Trace.Metrics.record(.axSkipRaise, 2)
        Trace.Metrics.record(.wsWindowListCacheHit, 3)
        let metrics = Trace.Metrics.snapshot()
        check(
            metrics[.axSkipRaise] == 2 && metrics[.wsWindowListCacheHit] == 3,
            "Trace.Metrics records and snapshots IPC counters accurately"
        )
        Trace.Metrics.reset()
    }

    /// The frame interval is the config's, and the config takes any count of milliseconds from
    /// 8 up. (Dec 18: 16 ms came out as 16.13, 33 as 33.33, and 2000 as a time with no scale.)
    mutating func frameIntervalIsTheConfiguredOne() {
        for (ms, seconds) in [(16.0, 0.016), (33.0, 0.033), (1000.0, 1.0), (2000.0, 2.0), (2500.0, 2.5)] {
            let time = DarwinPictures.interval(milliseconds: ms)
            check(time.isNumeric && abs(CMTimeGetSeconds(time) - seconds) < 0.000_001,
                  "an interval of \(ms) ms is \(seconds) s (got \(CMTimeGetSeconds(time)))")
        }
    }

    /// The open asks every card's image before the first stream, and registers the card empty
    /// until the image lands. A card without an image is not fresh, or the reveal gate lets the
    /// overview show with every card blank. (Dec 18: an empty card counted as fresh.)
    mutating func anEmptyCardIsNotFresh() {
        let pictures = Self.picturesWithoutCapture()
        let id = WindowId(991_085)
        pictures.want(PictureWant(
            cards: [id: PictureCard(slot: PictureSize(width: 120, height: 80))], order: [id], frameIntervalMs: 33))
        pictures.requestFirstImages()
        check(pictures.picture(id) != nil, "fixture: the open registers the card")
        check(!pictures.ready().contains(id), "a card without an image is not ready")
        check(!pictures.fresh().contains(id), "a card without an image is not fresh")
        pictures.noteFirstImage(id, Self.plainImage(width: 120, height: 80))
        check(pictures.fresh().contains(id), "the image this open requested makes the card fresh")
    }

    /// The first images of an open are taken a few at a time: each holds a full-resolution picture
    /// of its window before the downscale, and every card's at once was the peak of an open.
    mutating func firstImagesAreTakenAFewAtATime() {
        // The picture taker the suite counts in exists in a debug build alone: a release suite
        // would wait on it for ever.
        #if DEBUG
        let pictures = DarwinPictures()
        let limit = DarwinPictures.firstImageConcurrency
        let ids = (0..<(limit * 3)).map { WindowId(991_100 + $0) }
        pictures.want(PictureWant(
            cards: Dictionary(uniqueKeysWithValues: ids.map { ($0, PictureCard(slot: PictureSize(width: 120, height: 80))) }),
            order: ids, frameIntervalMs: 33))
        let lock = NSLock()
        var inFlight = 0, peak = 0, started = 0
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0), finished = DispatchSemaphore(value: 0)
        pictures.imageTaker = { _, _, _ in
            lock.lock()
            inFlight += 1
            started += 1
            peak = max(peak, inFlight)
            lock.unlock()
            entered.signal()
            release.wait()
            lock.lock()
            inFlight -= 1
            lock.unlock()
            finished.signal()
            return Self.plainImage(width: 120, height: 80)
        }
        pictures.requestFirstImages()
        // The first `limit` begin and hold; one is let go at a time, and the next begins as a slot
        // frees, until every image was asked for.
        for _ in 0..<limit { entered.wait() }
        for _ in ids {
            release.signal()
            entered.wait()
            lock.lock()
            let begun = started
            lock.unlock()
            if begun == ids.count { break }
        }
        for _ in ids { release.signal() }
        for _ in ids { finished.wait() }
        check(peak <= limit, "the first images are taken at most \(limit) at a time, not every card's at once (peak \(peak))")
        #endif
    }

    /// A seed is a snapshot from an earlier slide. The image this open requested is fresher, so it
    /// replaces the seed; a stream frame is fresher still, and the first image cannot replace it.
    mutating func firstImageSupersedesASeed() {
        let pictures = DarwinPictures()
        let id = WindowId(991_083)
        pictures.want(PictureWant(
            cards: [id: PictureCard(slot: PictureSize(width: 120, height: 80))], order: [id], frameIntervalMs: 33))
        let seed = DarwinPictures.downscale(Self.plainImage(width: 480, height: 320), toWidth: 120, height: 80)
        pictures.installSeededSnapshots([(id, seed)])
        pictures.noteFirstImage(id, Self.plainImage(width: 120, height: 80))
        check(pictures.picture(id)?.image() !== seed,
              "the image this open requested replaces the seed")
        guard let capture = pictures.picture(id) as? DarwinPictures.WindowCapture else {
            check(false, "the card is the machine's capture")
            return
        }
        check(capture.store(Self.pixelFrame(width: 120, height: 80, fill: 90)), "the stream stores a complete frame")
        guard let streamed = capture.image() else {
            check(false, "a stream frame gives the card an image")
            return
        }
        pictures.noteFirstImage(id, Self.plainImage(width: 120, height: 80))
        check(capture.image() === streamed,
              "a stream frame is fresher than the first image and keeps the card")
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
        check(SpaceSight.memoValid(at: now - 0.01, now: now), "a fresh memo serves")
        check(!SpaceSight.memoValid(at: now + 1, now: now),
              "a clock rollback invalidates the cached space")
        check(!SpaceSight.memoValid(at: now - 0.06, now: now),
              "an expired memo re-decodes")
        #if DEBUG
        SpaceSight.invalidateSnapshotMemo()
        defer {
            SpaceSight.snapshotCopier = nil
            SpaceSight.invalidateSnapshotMemo()
        }
        var reads = 0
        SpaceSight.snapshotCopier = { reads += 1; return nil }
        _ = SpaceSight.snapshot([Self.isolatedDisplay(1, x: 0)])
        _ = SpaceSight.snapshot([Self.isolatedDisplay(1, x: 1000)])
        check(reads == 2, "an empty memo and a changed monitor frame both require a copy")
        #endif
    }

    mutating func overviewCaptureDrainWaitsForStopAcknowledgement() {
        let activity = DispatchGroup()
        var stops: [() -> Void] = []
        let capture = DarwinPictures.StreamLifetime(activity: activity) { stops.append($0) }

        capture.retire()
        check(stops.isEmpty, "closing during startup must not stop a stream that has not started")
        check(activity.wait(timeout: .now()) == .timedOut, "shutdown waits for the pending start")

        capture.didStart(successfully: true)
        capture.retire()
        check(stops.count == 1, "a late start is stopped once")
        check(activity.wait(timeout: .now()) == .timedOut, "shutdown waits for the stop acknowledgement")

        stops.first?()
        check(activity.wait(timeout: .now()) == .success, "the daemon may exit after the stop is acknowledged")

        let failed = DarwinPictures.StreamLifetime(activity: activity) { stops.append($0) }
        failed.retire()
        failed.didStart(successfully: false)
        check(stops.count == 1 && activity.wait(timeout: .now()) == .success,
              "a failed start leaves nothing to stop or wait for")
    }

    mutating func captureThumbnailBudget() {
        let large = DarwinPictures.outputDimensions(nativeWidth: 3420, nativeHeight: 2224)
        check(
            max(large.width, large.height) == DarwinPictures.fallbackMaximumPixelDimension,
            "fallback capture sizing caps the longest pixel dimension"
        )
        check(
            abs(Double(large.width) / Double(large.height) - 3420.0 / 2224.0) < 0.002,
            "fallback capture cap preserves window aspect within pixel rounding"
        )

        let small = DarwinPictures.outputDimensions(nativeWidth: 800, nativeHeight: 600)
        check(
            small.width == 800 && small.height == 600,
            "fallback capture sizing does not upscale small windows"
        )

        let slotSized = DarwinPictures.outputDimensions(
            nativeWidth: 3420,
            nativeHeight: 2224,
            slotWidth: 1346,
            slotHeight: 1746
        )
        check(
            slotSized.width == 1346 && slotSized.height == 1746,
            "slot-provided capture sizing matches the drawn slot exactly"
        )

        let clamped = DarwinPictures.outputDimensions(
            nativeWidth: 1000,
            nativeHeight: 600,
            slotWidth: 2000,
            slotHeight: 1500
        )
        check(
            clamped.width == 1000 && clamped.height == 750,
            "oversized slots clamp to the native longest side at the slot aspect"
        )

        let invalid = DarwinPictures.outputDimensions(
            nativeWidth: 3420,
            nativeHeight: 2224,
            slotWidth: 0,
            slotHeight: 0
        )
        check(
            max(invalid.width, invalid.height) == DarwinPictures.fallbackMaximumPixelDimension,
            "invalid slot entries fall back to the capped native sizing"
        )

        check(
            Engine.captureSlotPixels(for: Box(x: 0, y: 0, width: 673.2, height: 872.9), scale: 2.0)
                == PictureSize(width: 1346, height: 1746),
            "capture slot pixels round the scaled logical box"
        )
        check(
            Engine.captureSlotPixels(for: Box(x: 0, y: 0, width: 0, height: 0), scale: 2.0)
                == PictureSize(width: 1, height: 1),
            "capture slot pixels floor degenerate boxes at 1 px"
        )

        let cardStream = DarwinPictures.streamDimensions(
            nativeWidth: 2992,
            nativeHeight: 1932,
            slotWidth: 640,
            slotHeight: 400
        )
        check(
            cardStream.width == 640 && cardStream.height == 400,
            "a stream comes at its card's size, not at the window's"
        )
        let unsizedStream = DarwinPictures.streamDimensions(
            nativeWidth: 2992,
            nativeHeight: 1932,
            slotWidth: nil,
            slotHeight: nil
        )
        check(
            unsizedStream.width == 2992 && unsizedStream.height == 1932,
            "a card without a slot streams at the window's native resolution"
        )
        let smallWindowStream = DarwinPictures.streamDimensions(
            nativeWidth: 1000,
            nativeHeight: 600,
            slotWidth: 2000,
            slotHeight: 1500
        )
        check(
            smallWindowStream.width == 1000 && smallWindowStream.height == 750,
            "a stream never upscales a window smaller than its card"
        )
        let cappedStream = DarwinPictures.streamDimensions(
            nativeWidth: 6016,
            nativeHeight: 3384,
            slotWidth: 8000,
            slotHeight: 6000
        )
        check(
            max(cappedStream.width, cappedStream.height) == DarwinPictures.maximumStreamDimension,
            "stream sizing caps a card larger than the cap on the longest side"
        )
        let cappedNative = DarwinPictures.streamDimensions(
            nativeWidth: 6016,
            nativeHeight: 3384,
            slotWidth: nil,
            slotHeight: nil
        )
        check(
            max(cappedNative.width, cappedNative.height) == DarwinPictures.maximumStreamDimension,
            "stream sizing caps pathological native sizes on the longest side"
        )
    }

    /// A frame of one colour, in the layout the streams deliver.
    static func pixelFrame(width: Int, height: Int, fill: UInt8, alpha: UInt8 = 255, rowAlignment: Int = 1) -> CVPixelBuffer {
            var buffer: CVPixelBuffer?
            let attributes: [CFString: Any] = [
                kCVPixelBufferIOSurfacePropertiesKey: [:],
                kCVPixelBufferBytesPerRowAlignmentKey: rowAlignment,
            ]
            CVPixelBufferCreate(
                nil, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer
            )
            guard let pixelBuffer = buffer, CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
                preconditionFailure("fixture: CoreVideo allocates and locks the frame")
            }
            let base = CVPixelBufferGetBaseAddress(pixelBuffer)!.assumingMemoryBound(to: UInt8.self)
            let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
            for row in 0..<height {
                for column in 0..<width {
                    let at = base + row * rowBytes + column * 4
                    for component in 0..<3 { at[component] = fill }
                    at[3] = alpha
                }
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            return pixelBuffer
    }

    mutating func captureFramePixels() {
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

        let card = DarwinPictures.WindowCapture(
            windowID: 77, pixelWidth: 4, pixelHeight: 2, streamWidth: 4, streamHeight: 2
        )
        check(card.withImage { $0.width } == nil, "a card without a frame has no image")
        check(card.store(Self.pixelFrame(width: 4, height: 2, fill: 200)), "the first frame is accepted")
        guard let first = card.image() else {
            check(false, "a frame gives the card an image")
            return
        }
        check(first.width == 4 && first.height == 2, "a frame is stored at the card's size")
        check(pixel(first, x: 1, y: 1) == [200, 200, 200, 255], "the image shows the frame's pixels")
        check(card.store(Self.pixelFrame(width: 4, height: 2, fill: 40, rowAlignment: 64)), "a padded frame is accepted")
        check(
            pixel(first, x: 1, y: 1) == [200, 200, 200, 255],
            "a retained image keeps its pixels while a newer frame lands"
        )
        guard let second = card.image() else {
            check(false, "the next frame produces a fresh image")
            return
        }
        check(
            pixel(second, x: 3, y: 0) == [40, 40, 40, 255],
            "the next frame fills its buffer, rows wider than its pixels included"
        )
        check(card.withImage { $0.width } == 4, "a draw under the card's lock sees the image")
        check(card.store(Self.pixelFrame(width: 8, height: 4, fill: 90)), "a scaled frame is accepted")
        let scaled = card.image()
        check(scaled?.width == 4 && scaled?.height == 2, "a frame of another size is scaled to the card")
        if let scaled, let component = pixel(scaled, x: 2, y: 1).first {
            check(abs(Int(component) - 90) <= 1, "the scaled frame keeps its colour")
        }
        let reused = DarwinPictures.WindowCapture(
            windowID: 78, pixelWidth: 4, pixelHeight: 2, streamWidth: 4, streamHeight: 2
        )
        check(reused.store(Self.pixelFrame(width: 4, height: 2, fill: 180))
            && reused.store(Self.pixelFrame(width: 4, height: 2, fill: 40))
            && reused.store(Self.pixelFrame(width: 8, height: 4, fill: 0, alpha: 0)),
            "two opaque frames and one transparent frame are accepted")
        let clear = reused.withImage { pixel($0, x: 2, y: 1) } ?? []
        check(clear == [0, 0, 0, 0], "a scaled transparent frame replaces old pixels (got \(clear))")

        var unsupported: CVPixelBuffer?
        CVPixelBufferCreate(nil, 8, 4, kCVPixelFormatType_32ARGB, nil, &unsupported)
        guard let unsupported else {
            check(false, "fixture: CoreVideo allocates an ARGB frame")
            return
        }
        check(!card.store(unsupported), "an unsupported frame returns no success to report")
        check(card.image() === scaled, "an unsupported frame must not replace the last complete image")
        card.store(Self.plainImage(width: 4, height: 2))
        check(card.image()?.width == 4, "a seed or first image still stores as its own image")
    }

    mutating func captureStreamOrder() {
        check(
            DarwinPictures.streamOrder(
                startOrder: [5, 3, 5],
                wanted: [3, 5, 9],
                areas: [5: 60, 3: 50, 9: 100]
            ) == [5, 3, 9],
            "prioritized windows keep their order and duplicates are dropped"
        )
        check(
            DarwinPictures.streamOrder(
                startOrder: [],
                wanted: [1, 2, 3],
                areas: [1: 10, 2: 30, 3: 20]
            ) == [2, 3, 1],
            "the remaining windows start largest first"
        )
        check(
            DarwinPictures.streamOrder(
                startOrder: [],
                wanted: [7, 4, 6, 8],
                areas: [7: 10, 8: 10]
            ) == [7, 8, 4, 6],
            "ties and windows without a slot size fall back to ascending id"
        )
        check(
            DarwinPictures.streamOrder(
                startOrder: [5, 99],
                wanted: [5],
                areas: [:]
            ) == [5],
            "windows that are not wanted are dropped"
        )
        let wanted: Set<WindowId> = [1, 2, 3, 4]
        let ordered = DarwinPictures.streamOrder(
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
        let slot = PictureSize(width: 436, height: 260)
        check(
            DarwinPictures.imageRequestSize(slot: slot) == slot,
            "an image requested before the streams stores at the card's slot size"
        )
        check(
            DarwinPictures.imageRequestSize(slot: nil)
                == PictureSize(width: 160, height: 200),
            "a card without a slot size stores its image at a plain default"
        )
    }

    mutating func captureFirstImageResolutionPolicy() {
        let native = PictureSize(width: 1000, height: 800)
        check(
            DarwinPictures.captureResolutionOption(slotWidth: 1600, slotHeight: 1280, native: native)
                == .bestResolution,
            "cards larger than 1x nominal points capture at best resolution"
        )
        check(
            DarwinPictures.captureResolutionOption(slotWidth: 900, slotHeight: 720, native: native)
                == .bestResolution,
            "intermediate cards (0.5x–1x nominal) capture at best resolution to avoid double-resampling blur"
        )
        check(
            DarwinPictures.captureResolutionOption(slotWidth: 1000, slotHeight: 800, native: native)
                == .nominalResolution,
            "exact 1x nominal cards capture at nominal resolution without a second resample"
        )
        check(
            DarwinPictures.captureResolutionOption(slotWidth: 500, slotHeight: 400, native: native)
                == .nominalResolution,
            "half-nominal cards capture at nominal resolution (2:1 pre-decimation)"
        )
        check(
            DarwinPictures.captureResolutionOption(slotWidth: 300, slotHeight: 240, native: native)
                == .nominalResolution,
            "small sidebar cards capture at nominal resolution"
        )
        check(
            DarwinPictures.captureResolutionOption(slotWidth: 500, slotHeight: 400, native: nil)
                == .bestResolution,
            "cards without a known native size default to best resolution"
        )
    }

    mutating func captureRefusedImageIsReportedOnce() {
        final class Arrivals: PictureArrivals {
            var arrived: [WindowId] = []
            var refused: [WindowId] = []
            func pictureArrived(_ id: WindowId) { arrived.append(id) }
            func pictureRefused(_ id: WindowId) { refused.append(id) }
        }
        let pictures = Self.picturesWithoutCapture()
        let refused = WindowId(991_083)
        let imaged = WindowId(991_084)
        let log = Arrivals()
        pictures.arrivals = log
        let cards = [refused: PictureCard(), imaged: PictureCard()]
        let open = PictureWant(cards: cards, order: [refused, imaged], frameIntervalMs: 33, stage: .open(seeds: [:]))
        pictures.want(open)
        pictures.noteFirstImage(refused, nil)
        check(log.refused == [refused], "a refused first image is reported once for its open")
        pictures.noteFirstImage(refused, nil)
        check(log.refused == [refused], "a second refusal of the same card is not news")
        pictures.want(open)
        pictures.noteFirstImage(refused, nil)
        check(log.refused == [refused], "an open asked again keeps the open's refusals")
        pictures.noteFirstImage(imaged, Self.plainImage(width: 120, height: 80))
        check(pictures.ready() == [imaged], "an image that lands makes its card ready")
        (pictures.picture(refused) as? DarwinPictures.WindowCapture)?.store(Self.plainImage(width: 120, height: 80))
        pictures.imageArrived(refused)
        check(log.arrived == [imaged, refused],
              "a stream frame for a refused card puts it back in play")
        pictures.noteFirstImage(refused, nil)
        check(log.refused == [refused], "a card that holds an image is never refused")
        pictures.want(PictureWant(cards: [:], order: [], frameIntervalMs: 33, stage: .closed))
        check(pictures.picture(imaged) == nil && pictures.status().isEmpty, "a close lets every picture go")
    }

    /// A seed, a first image and a stream frame each carry the open they were made for; one of an
    /// earlier open lands nowhere after a close and an open.
    mutating func picturesLandInTheOpenTheyWereMadeFor() {
        final class Arrivals: PictureArrivals {
            var arrived: [WindowId] = []
            var refused: [WindowId] = []
            func pictureArrived(_ id: WindowId) { arrived.append(id) }
            func pictureRefused(_ id: WindowId) { refused.append(id) }
        }
        let pictures = Self.picturesWithoutCapture()
        let log = Arrivals()
        pictures.arrivals = log
        let id = WindowId(991_085)
        let image = Self.plainImage(width: 120, height: 80)
        let removed = WindowId(991_086)
        let open = PictureWant(cards: [id: PictureCard(), removed: PictureCard()], order: [id, removed],
                               frameIntervalMs: 33, stage: .open(seeds: [:]))
        let closed = PictureWant(cards: [:], order: [], frameIntervalMs: 33, stage: .closed)
        pictures.want(open)
        let first = pictures.openGeneration
        pictures.want(closed)
        pictures.want(open)
        check(pictures.openGeneration == first + 1,
              "a close and an open make the next generation (\(pictures.openGeneration))")
        pictures.seedsLanded([(id, image)], generation: first)
        pictures.frameLanded(id, generation: first)
        pictures.firstImageLanded(id, image: nil, open: nil, generation: first)
        check(pictures.picture(id)?.image() == nil && log.arrived.isEmpty && log.refused.isEmpty,
              "a seed, a frame and a refusal of the earlier open land nowhere in the next")
        pictures.seedsLanded([(id, image)], generation: pictures.openGeneration)
        check(pictures.picture(id)?.image() === image, "a seed of this open lands")
        guard let card = pictures.picture(id) as? DarwinPictures.WindowCapture else {
            check(false, "fixture: the open registers the card")
            return
        }
        let frame = Self.pixelFrame(width: 4, height: 2, fill: 40)
        _ = card.resize(storedWidth: 0, storedHeight: 2, streamWidth: 4, streamHeight: 2)
        check(!card.store(frame), "an empty destination cannot accept a frame")
        let failed = pictures.status().first { $0.id == id }
        check(failed?.frames == 0 && failed?.firstFrameMs == nil && card.image() === image,
              "a failed copy keeps the seed and does not count as the first frame")
        _ = card.resize(storedWidth: 4, storedHeight: 2, streamWidth: 4, streamHeight: 2)
        check(card.store(frame), "a valid destination accepts the next frame")
        let stored = pictures.status().first { $0.id == id }
        check(stored?.frames == 1 && stored?.firstFrameMs != nil, "the first successful copy counts exactly once")
        pictures.frameLanded(id, generation: pictures.openGeneration)
        pictures.firstImageLanded(id, image: nil, open: nil, generation: pictures.openGeneration)
        check(log.arrived == [id, id] && log.refused.isEmpty,
              "the seed and the frame of this open are news, and a card that holds an image is not refused")

        pictures.want(PictureWant(cards: [id: PictureCard()], order: [id], frameIntervalMs: 33))
        let generation = pictures.openGeneration
        pictures.firstImageLanded(removed, image: nil, open: nil, generation: generation)
        pictures.seedsLanded([(removed, image)], generation: generation)
        pictures.firstImageLanded(removed, image: image, open: nil, generation: generation)
        pictures.frameLanded(removed, generation: generation)
        check(!pictures.ready().contains(removed), "a late seed cannot restore a removed card")
        check(log.arrived == [id, id] && log.refused.isEmpty,
              "removed cards send no more callbacks (arrived \(log.arrived), refused \(log.refused))")
        pictures.want(closed)

        // Blank transparent buffers emitted mid-reconfigure are rejected once a card holds an image,
        // while dark opaque frames (alpha=255) are always accepted; post-resize snapshots update
        // static windows without overwriting a fresher live stream frame.
        let card2 = DarwinPictures.WindowCapture(windowID: 991_090, pixelWidth: 16, pixelHeight: 16, streamWidth: 16, streamHeight: 16)
        let opaqueDark = Self.pixelFrame(width: 16, height: 16, fill: 0, alpha: 255)
        let blankZero = Self.pixelFrame(width: 16, height: 16, fill: 0, alpha: 0)
        check(card2.store(opaqueDark, at: 10.0, rejectBlank: true), "a genuinely dark opaque frame is accepted")
        let beforeBlank = card2.image()
        check(!card2.store(blankZero, at: 10.1, rejectBlank: true), "an all-transparent transient reconfigure buffer is rejected")
        check(card2.image() === beforeBlank, "rejecting a blank buffer keeps the previous valid thumbnail")
        let stalePostResize = Self.plainImage(width: 16, height: 16)
        check(!card2.storePostResizeImage(stalePostResize, capturedAt: 9.9),
              "a post-resize snapshot older than the last live stream frame yields to the stream")
        let freshPostResize = Self.plainImage(width: 16, height: 16)
        check(card2.storePostResizeImage(freshPostResize, capturedAt: 10.5) && card2.image() === freshPostResize,
              "a post-resize snapshot newer than the last stream frame refreshes a static or parked window")

        // A seeded window whose first snapshot fails is marked refused so the reveal gate does not time out.
        let seededOnly = WindowId(991_091)
        let log2 = Arrivals()
        pictures.arrivals = log2
        pictures.want(PictureWant(cards: [seededOnly: PictureCard()], order: [seededOnly], frameIntervalMs: 33, stage: .open(seeds: [:])))
        pictures.seedsLanded([(seededOnly, image)], generation: pictures.openGeneration)
        pictures.noteFirstImage(seededOnly, nil)
        check(log2.refused == [seededOnly], "a seeded window whose fresh first snapshot fails is reported refused")
        pictures.want(closed)
    }

    mutating func bezierPort() {
        let curve = BezierCurve.default()
        check(near(curve.value(0), 0), "bezier starts at 0")
        check(near(curve.value(1), 1), "bezier ends at 1")
        let firstStep = curve.value(0.000_000_001)
        check(firstStep >= 0 && firstStep < 0.001,
              "the curve leaves 0 from 0: a step into it is a step up, not a jump (got \(firstStep))")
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

        let steep = BezierCurve(p1x: 1, p1y: 0, p2x: 0, p2y: 1)
        let midpoint = steep.value(0.5)
        check(near(midpoint, 0.5), "symmetric bezier crosses 0.5 at its midpoint (got \(midpoint))")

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
        check(
            !Config.parse("[panel]\nwidth = 100").unclaimedSections(plugins: []).isEmpty,
            "a [panel] section without the panel plugin is a section no installed plugin claims"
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
        let load = Config.parse(text)
        check(
            load.config.visibleColumns == 3 && near(load.settings(for: "panel").double("width", default: 0), 420),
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
            configIssues("[capture]\nframe-interval-ms = 20\nidle-frame-interval-ms = 2000").map(\.description)
                == ["line 3, [capture]: unknown key `idle-frame-interval-ms` in [capture]"],
            "the removed idle-frame-interval-ms is refused by name, whatever its value"
        )
    }

    mutating func configRejectsNonFiniteNumbers() {
        let fields = [
            ("layout", "inner-gap"), ("layout", "outer-gap"),
            ("border", "size"), ("border", "corner-radius"), ("border", "active-angle"),
            ("border.corner-radius-overrides", "\"Vivaldi\""),
            ("animation", "duration-ms"), ("overview", "maximum-scale"),
            ("capture", "frame-interval-ms"),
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

    mutating func ipcAcceptsTheExactLineLimit() {
        var sockets: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
            check(false, "IPC fixture socketpair succeeds")
            return
        }
        defer { close(sockets[1]) }
        var commands: [String] = []
        let server = Ipc.Server { request, _ in commands.append(request.command) }
        let client = sockets[1]
        let writer = DispatchWorkItem {
            let request = Data(#"{"command":"status","args":[]}"#.utf8)
            var data = request
            data.append(Data(repeating: 32, count: (1 << 20) - request.count))
            data.append(10)
            data.append(request)
            data.append(10)
            data.withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    let n = write(client, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
                    guard n > 0 else { break }
                    sent += n
                }
            }
            shutdown(client, SHUT_WR)
        }
        DispatchQueue.global().async(execute: writer)
        server.serve(client: sockets[0])
        writer.wait()
        check(commands == ["status", "status"], "the line limit excludes the delimiter and the next request")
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

    mutating func parkerBesideAShorterDisplay() {
        let tall = MonitorInfo(id: 1, workArea: Box(x: 0, y: 0, width: 3840, height: 2160),
                               frame: Box(x: 0, y: 0, width: 3840, height: 2160))
        let short = MonitorInfo(id: 2, workArea: Box(x: 3840, y: 0, width: 2560, height: 1440),
                                frame: Box(x: 3840, y: 0, width: 2560, height: 1440))
        let parker = Parker()
        let shown = Box(x: 3040, y: 1440, width: 800, height: 700)
        check(!parker.isParked(shown, monitors: [tall, short]),
              "a window in the lower part of a taller display beside a shorter one is not parked")
        check(parker.parkedMonitor(of: shown, monitors: [tall, short]) == nil,
              "a visible window must not be attributed to the shorter display's parking corner")
        let below = MonitorInfo(id: 6, workArea: Box(x: 3040, y: 2160, width: 800, height: 700),
                                frame: Box(x: 3040, y: 2160, width: 800, height: 700))
        let aboveGap = parker.parkedFrame(windowSize: (800, 700), monitor: short)
        check(parker.isParked(aboveGap, monitors: [short, below]),
              "a display entirely below the parked frame cannot show it")
        let spill = parker.parkedFrame(windowSize: (800, 900), monitor: short)
        check(!parker.isParked(spill, monitors: [short, below]),
              "a frame reaching the lower display is visible without a known parking target")
        check(parker.matchesParkedTarget(spill, target: spill, monitors: [short, below]),
              "a known parking target still matches when it spills onto another display")
        let parked = parker.parkedFrame(windowSize: (800, 700), monitor: short,
                                        corner: ParkCorner.parkingCorner(for: short, monitors: [tall, short]))
        check(parker.isParked(parked, monitors: [tall, short]),
              "the shorter display's parked frame stays parked beside a taller one")

        let left = MonitorInfo(id: 3, workArea: Box(x: 0, y: 0, width: 1000, height: 1000),
                               frame: Box(x: 0, y: 0, width: 1000, height: 1000))
        let middle = MonitorInfo(id: 4, workArea: Box(x: 1000, y: 0, width: 1000, height: 1000),
                                 frame: Box(x: 1000, y: 0, width: 1000, height: 1000))
        let right = MonitorInfo(id: 5, workArea: Box(x: 2000, y: 0, width: 1000, height: 1000),
                                frame: Box(x: 2000, y: 0, width: 1000, height: 1000))
        let flush = [left, middle, right]
        let clamped = Box(x: 601, y: 968, width: 400, height: 300)
        check(parker.isParked(clamped, monitors: flush),
              "a frame parked into a flush display of the same height stays parked")
        let spilledRight = Box(x: 1999, y: 999, width: 400, height: 300)
        check(parker.isParked(spilledRight, monitors: flush),
              "a frame parked into a flush display on the right stays parked")
        let across = Box(x: 1900, y: 960, width: 400, height: 300)
        check(!parker.isParked(across, monitors: flush),
              "a window dragged across two displays is not parked")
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
        let clampedBeyondParkTolerance = Box(x: frame.x, y: frame.y - 51, width: 400, height: 300)
        check(
            parker.matchesParkedTarget(clampedBeyondParkTolerance, target: frame, monitors: single),
            "a parked target still matches a frame the platform clamped 51 points upward"
        )
        let movedOffCorner = Box(
            x: clampedBeyondParkTolerance.x + 100, y: clampedBeyondParkTolerance.y,
            width: 400, height: 300
        )
        check(
            !parker.matchesParkedTarget(movedOffCorner, target: frame, monitors: single),
            "a frame that left the parked side does not match the target"
        )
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

    mutating func windowServerCornerQueryLeaksNothing() {
        let ids = (AXKernel.windowList() ?? []).filter { $0.layer == 0 }.map(\.id)
        guard let id = ids.first(where: { AXKernel.windowCornerRadius($0) != nil }) else { return }
        let before = Footprint.now()
        var answered = 0
        for _ in 0..<20_000 {
            if AXKernel.windowCornerRadius(id) != nil { answered += 1 }
        }
        let growth = Int64(Footprint.now()) - Int64(before)
        check(answered == 20_000, "every corner query answers (\(answered) of 20000)")
        check(growth < 2_000_000, "20000 corner queries grow the footprint by \(growth) bytes")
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

        store.ensureWorkspace(id: 2, for: 7)?.state.columns = [[11]]
        store.ensureWorkspace(id: 3, for: 7)?.floating[12] = Box(width: 100, height: 100)
        store.selectWorkspace(id: 9, for: 7)
        let remap = store.pruneEmptyInactive(for: 7)
        check(remap == [1: 0, 2: 1, 3: 2] && store.workspaceIDs(for: 7) == [2, 3, 9]
              && store.activeWorkspace(for: 7)?.id == 9,
              "pruning preserves tiled, floating and active workspaces in order")
    }

    mutating func ipcParsing() {
        let capacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
        check(Ipc.socketAddress(String(repeating: "a", count: capacity - 1)) != nil,
              "a socket pathname can fill all but the terminating byte")
        check(Ipc.socketAddress(String(repeating: "a", count: capacity)) == nil
              && Ipc.socketAddress(String(repeating: "é", count: capacity / 2)) == nil,
              "oversized socket paths must never alias a truncated UTF-8 prefix")

        let daemon = Self.isolatedDaemon(load: ConfigLoad(), configPath: "")
        daemon.engine.stateWriter = StateWriter { _ in true }
        let restart = Ipc.Request(command: "prepare-restart")
        check(daemon.perform(restart).ok, "a shortcut can prepare a restart")
        let refused = daemon.performIPC(Ipc.Request(command: "prepare-restart", args: ["bad"]))
        check(!refused.response.ok && !refused.handover,
              "a rejected restart cannot inherit an earlier handover")
        check(daemon.performIPC(restart).handover, "a successful IPC restart requests handover")
        let empty = CommandRegistry()
        check(empty.parse(["status"])?.command == "status", "status parses")
        check(empty.parse(["focus", "left"])?.args == ["left"], "focus parses args")
        check(empty.parse(["pan", "+1"])?.args == ["+1"], "pan parses args")
        check(
            CommandRegistry(accepting: ["overview"]).parse(["overview"]) == Ipc.Request(command: "overview", args: []),
            "a moved command name forwards for its plugin's per-command error"
        )
        check(empty.parse(["overview"]) == nil, "without a plugin that owns it, a moved name is no command")
        check(empty.parse([]) == nil, "empty command line is invalid")
        check(empty.parse(["bogus"]) == nil, "unknown commands are rejected")
        check(empty.parse(["prepare-restart"])?.command == "prepare-restart", "prepare-restart parses")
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
        // The frames the event tap reads on every pointer move are the store's, kept current,
        // not mapped from the monitors per move. (Dec 18)
        let moved = MonitorInfo(id: 9, workArea: Box(x: 0, y: 0, width: 10, height: 10), frame: Box(x: 5, y: 6, width: 10, height: 10))
        store.replaceMonitorsPreservingContexts([moved])
        check(store.monitorFrames == [moved.frame], "the store's monitor frames follow its monitors (\(store.monitorFrames))")
    }

    /// The edge strip's geometry: a component the panel and the wallpaper share, so its
    /// rules are the kernel's suite's to pin.
    mutating func sidePanelButtonGeometry() {
        var trackpad: Double = 0
        var steps = 0
        for delta in [Double](repeating: 2, count: 20) + [4, 4, 4, 4, 4, 4, 4, 4, 4, 4] {
            steps += SidePanelButtonController.scrollSteps(
                deltaY: delta, precise: true, phase: .changed, momentumPhase: [], accumulator: &trackpad
            )
        }
        let began = SidePanelButtonController.scrollSteps(
            deltaY: 60, precise: true, phase: [.began, .changed], momentumPhase: [], accumulator: &trackpad
        )
        let momentum = SidePanelButtonController.scrollSteps(
            deltaY: 30, precise: true, phase: [], momentumPhase: .changed, accumulator: &trackpad
        )
        let reverse = SidePanelButtonController.scrollSteps(
            deltaY: -45, precise: true, phase: .changed, momentumPhase: [], accumulator: &trackpad
        )
        let wheel = SidePanelButtonController.scrollSteps(
            deltaY: 1, precise: false, phase: [], momentumPhase: [], accumulator: &trackpad
        )
        let rest = SidePanelButtonController.scrollSteps(
            deltaY: 0.3, precise: false, phase: [], momentumPhase: [], accumulator: &trackpad
        )
        check(
            steps == -2 && began == -1 && momentum == 0 && reverse == 1 && wheel == -1 && rest == 0,
            "a trackpad gesture is one step per 40 pt (two 40 pt runs give 2) and its momentum none, a wheel one step per detent (\(steps) \(began) \(momentum) \(reverse) \(wheel) \(rest))"
        )
        check(
            near(SidePanelButtonController.pillWidth(innerGap: 8), 8),
            "pill width equals the inner gap (window-to-window space)"
        )
        check(
            near(SidePanelButtonController.pillWidth(innerGap: 0), 1),
            "gapless configs keep a 1pt minimum pill"
        )
        check(
            near(SidePanelButtonController.hitWidth(pillWidth: 8, outerGap: 8), 8),
            "default gaps: pill and hit zone coincide at the gap width"
        )
        check(
            near(SidePanelButtonController.hitWidth(pillWidth: 12, outerGap: 8), 12),
            "a pill wider than the outer gap keeps its own width"
        )
        check(
            near(SidePanelButtonController.hitWidth(pillWidth: 6, outerGap: 40), 20),
            "oversized gaps cap the invisible zone"
        )
        check(
            near(
                SidePanelButtonController.stripHeight(workAreaHeight: 900),
                876
            ),
            "strip spans the full work area minus end margins"
        )
        check(
            near(SidePanelButtonController.stripHeight(workAreaHeight: 300), 276),
            "short screens keep the full-height strip"
        )
        check(
            near(SidePanelButtonController.stripHeight(workAreaHeight: 100), 120),
            "degenerate heights clamp to a usable minimum"
        )
    }
}

extension SelfTest {
    mutating func launchProbesDoNotQueueBehindTheScan() {
        // The periodic scan is one serial queue. A launch probe that waits on it waits behind a
        // scan, and the windows of an application opened now are the last to be placed.
        #if DEBUG
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        WindowScan.scanQueue.async { held.signal(); release.wait() }
        held.wait()
        defer { release.signal() }
        DarwinPlatform.launchWindowsReader = { _ in [] }
        defer { DarwinPlatform.launchWindowsReader = nil }
        var answered = false
        DarwinPlatform().launchedWindows(ofApplication: getpid()) { _ in answered = true }
        Self.pumpRunLoop(5) { answered }
        check(answered, "a launch probe answers while a scan holds the scan queue")
        #endif
    }
}

extension SelfTest {
    mutating func aSnapshotCopiedAcrossAnInvalidationIsNotServed() {
        // A Space switch invalidates the memo while a copy of the Space list may be running. That
        // copy began before the switch: kept under a fresh time, it would answer the Space that
        // left for the 50 ms of the memo.
        #if DEBUG
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let ended = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var copies = 0
        SpaceSight.snapshotCopier = {
            lock.lock()
            copies += 1
            let first = copies == 1
            lock.unlock()
            if first {
                entered.signal()
                release.wait()
            }
            return nil
        }
        defer { SpaceSight.snapshotCopier = nil }
        SpaceSight.invalidateSnapshotMemo()
        let monitors = [MonitorInfo(
            id: 931, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )]
        DispatchQueue.global().async {
            _ = SpaceSight.snapshot(monitors)
            ended.signal()
        }
        check(entered.wait(timeout: .now() + 5) == .success, "fixture: a copy of the Space list is running")
        SpaceSight.invalidateSnapshotMemo()
        release.signal()
        check(ended.wait(timeout: .now() + 5) == .success, "fixture: the copy ended")
        _ = SpaceSight.snapshot(monitors)
        lock.lock()
        let count = copies
        lock.unlock()
        check(count == 2, "a copy that began before an invalidation is not served again (copies \(count))")
        #endif
    }

    mutating func ipcRefusesATimeoutThatNeverEnds() {
        // A timeout of zero or less is a wait without end on a socket that does not answer.
        for timeout in [0.0, -1] {
            do {
                _ = try Ipc.send(Ipc.Request(command: "status", args: []), timeout: timeout)
                check(false, "a timeout of \(timeout) is refused")
            } catch {
                let description = (error as NSError).userInfo[NSLocalizedDescriptionKey] as? String ?? ""
                check((error as NSError).domain == "ipc" && description.contains("timeout"),
                      "a timeout of \(timeout) is refused by name (got \(description))")
            }
        }
    }

    mutating func ipcTimeoutBoundaries() {
        // A timeout below a microsecond made a timeval of zero, which is no timeout at all; one
        // that does not fit its seconds trapped on the conversion (Dec 19).
        do {
            let tiny = try Ipc.timeoutInterval(for: 1e-7)
            check(tiny.tv_sec == 0 && tiny.tv_usec == 1,
                  "a timeout below a microsecond is one microsecond (got \(tiny.tv_sec) s \(tiny.tv_usec) us)")
            let edge = try Ipc.timeoutInterval(for: 0.999_999_6)
            check(edge.tv_sec == 1 && edge.tv_usec == 0,
                  "a timeout rounds up into the next second (got \(edge.tv_sec) s \(edge.tv_usec) us)")
            let plain = try Ipc.timeoutInterval(for: 2.5)
            check(plain.tv_sec == 2 && plain.tv_usec == 500_000,
                  "a timeout keeps its fraction (got \(plain.tv_sec) s \(plain.tv_usec) us)")
        } catch {
            check(false, "a timeout in range converts (got \(error))")
        }
        for timeout in [Double(Int.max), 1e19] {
            do {
                _ = try Ipc.timeoutInterval(for: timeout)
                check(false, "a timeout of \(timeout) s is refused")
            } catch {
                let description = (error as NSError).userInfo[NSLocalizedDescriptionKey] as? String ?? ""
                check((error as NSError).domain == "ipc" && description.contains("timeout"),
                      "a timeout of \(timeout) s is refused by name (got \(description))")
            }
        }
    }
}

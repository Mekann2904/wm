import AppKit
import CoreGraphics
import Foundation
import WmCore
import WmDarwin
import WmKernel

extension SelfTest {
    /// One display with a tiled column, a floating window and a transition extension holding a
    /// picture of the first window.
    private static func picturesEngine() -> (
        engine: Engine, monitor: MonitorInfo, first: WindowRecord, second: WindowRecord, floating: WindowRecord
    ) {
        let monitor = Self.isolatedDisplay(939, x: 109_000)
        var config = Config()
        config.captureFrameIntervalMs = 50
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        engine.activeSpaceID = 9
        engine.spaceOfDisplay = [monitor.id: 9]
        let first = Self.isolatedRecord(999_801, on: monitor, space: 9)
        let second = Self.isolatedRecord(999_802, on: monitor, space: 9)
        let floating = Self.isolatedRecord(999_803, on: monitor, space: 9)
        for record in [first, second, floating] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(
            columns: [[first.windowID, second.windowID]], focused: first.windowID)
        engine.store.activeWorkspace(for: monitor.id)!.floating[floating.windowID] = floating.frame
        floating.tilingMode = .userFloating
        engine.focusedWindowID = first.windowID
        let transitions = ScriptedTransitions()
        engine.transitionExtension = transitions
        transitions.snapshots[first.windowID] = Self.plainImage(width: 400, height: 400)
        // A snapshot of `second` at the size a column of two gave it, before the layout changed.
        transitions.snapshots[second.windowID] = Self.plainImage(width: 190, height: 400)
        return (engine, monitor, first, second, floating)
    }

    static func statusField(_ engine: Engine, _ key: String) -> Any? {
        guard let data = engine.statusJSON().data(using: .utf8),
              let status = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return status[key]
    }

    /// The kernel asks the pictures for what it wants and hears what the machine delivers; nothing
    /// else is said between them.
    mutating func picturesAskThePort() {
        let (engine, monitor, first, second, floating) = Self.picturesEngine()
        let pictures = Self.scriptedPictures(of: engine)
        check(pictures.wants == 0, "a closed kernel asks the pictures nothing")

        let outlet = RecordingOutlet()
        _ = engine.serving("recorder") { engine.claim(overview: outlet) }
        outlet.isOpen = true
        engine.setOverview(open: true, monitorID: monitor.id)
        check(pictures.opens.count == 1, "an open is one ask")
        if let seeds = pictures.opens.first {
            check(seeds.count == 1 && seeds[first.windowID] != nil,
                  "the open carries the transition extension's picture of each wanted window as its seed (\(seeds.keys.sorted()))")
            check(seeds[second.windowID] == nil,
                  "a picture of a window at another size than it has is no seed")
        }
        SelfTest.drainMainQueue()
        check(engine.captureReady() == [first.windowID] && engine.captureFresh().isEmpty,
              "a seed readies its card and is no picture of this open (fresh \(engine.captureFresh().sorted()))")
        check(outlet.asks.frames == [first.windowID], "the kernel tells its overview a seed landed")
        let wanted: Set<WindowId> = [first.windowID, second.windowID, floating.windowID]
        check(!pictures.asked.isEmpty && pictures.asked.allSatisfy { Set($0.cards.keys) == wanted },
              "every want names each window the layout holds, tiled or floating (\(pictures.asked.map { Set($0.cards.keys) }))")
        let presented = pictures.asked.last
        check(presented?.order == [first.windowID, second.windowID],
              "the presented workspace's windows start first (\(presented?.order ?? []))")
        check(presented?.cards[first.windowID]?.native
              == PictureSize(width: Int(first.frame.width.rounded()), height: Int(first.frame.height.rounded())),
              "a card carries its window's own size")
        check(presented?.cards[first.windowID]?.slot?.width ?? 0 > 0, "a card carries the slot the overview draws it in")
        check(presented?.frameIntervalMs == engine.config.captureFrameIntervalMs, "the want carries the stream cadence")
        check(engine.captureWanted == wanted, "the kernel keeps the set it wants")
        check(pictures.asked.first?.stage != nil && pictures.asked.dropFirst().allSatisfy { $0.stage == nil },
              "only the open carries a stage: what follows it applies cards and nothing else")

        let image = Self.plainImage(width: 40, height: 30)
        pictures.frameArrives(first.windowID, image)
        check(engine.captureReady() == [first.windowID] && engine.capture(of: first.windowID)?.image() === image,
              "a frame that arrives makes its card ready and readable")
        check(engine.captureFresh() == [first.windowID],
              "the picture of this open is fresh, a seed alone was not (fresh \(engine.captureFresh().sorted()))")
        check(outlet.asks.frames == [first.windowID, first.windowID], "the kernel tells its overview a frame arrived")
        pictures.pictureWasRefused(second.windowID)
        check(engine.captureRefused == [second.windowID] && outlet.asks.refusals == 1,
              "a refused first picture is the kernel's to report")
        pictures.frameArrives(second.windowID, image)
        check(engine.captureRefused.isEmpty && outlet.asks.frames == [first.windowID, first.windowID, second.windowID],
              "a frame that arrives takes the card out of the refused set")
        pictures.pictureWasRefused(floating.windowID)
        let opens = pictures.opens.count
        engine.setOverview(open: true, monitorID: monitor.id)
        check(pictures.opens.count == opens && engine.captureRefused == [floating.windowID],
              "an open asked again changes nothing: no new open, the refusals kept")

        if let screen = NSScreen.screens.first {
            let host = PluginHostHandle(engine: engine, owner: "recorder")
            check(host.desktopImage(for: screen) == nil, "a plugin gets no picture of a screen until the machine has one")
            pictures.wallpaper = { _ in image }
            check(host.desktopImage(for: screen) === image, "a plugin's picture of a screen comes through the pictures")
        }

        pictures.authorized = true
        pictures.reported = [PictureStatus(id: first.windowID, frames: 3, firstFrameMs: 12)]
        let captures = (Self.statusField(engine, "overview") as? [String: Any])?["captures"] as? [[String: Any]]
        check(Self.statusField(engine, "screenCaptureAuthorized") as? Bool == true
              && captures?.count == 1 && (captures?.first?["frames"] as? Int) == 3,
              "a status reply reads the pictures' authorization and how the open's cards went")
        pictures.authorized = false
        pictures.reported = []

        let before = pictures.asked.count
        engine.relayoutAll(animated: false)
        let relaid = pictures.asked.dropFirst(before).filter { $0.stage == nil }
        check(!relaid.isEmpty && relaid.allSatisfy { $0.cards[first.windowID]?.slot != nil },
              "a relayout while presenting asks again, with the slots it draws (\(relaid.count))")
        check(pictures.opens.count == 1 && pictures.closes == 0, "a relayout while presenting opens and closes nothing")
        pictures.drained = false
        var answered: Bool?
        engine.pictures.drain { answered = $0 }
        check(pictures.drains == 1 && pictures.closes == 1 && answered == false,
              "a drain closes the pictures and answers what the machine said")
        check(engine.capture(of: first.windowID) == nil && engine.captureReady().isEmpty,
              "a closed overview holds no picture")
        let closed = (Self.statusField(engine, "overview") as? [String: Any])?["captures"] as? [[String: Any]]
        check(closed?.isEmpty == true, "a status reply after a close reports no card")
        engine.serving("recorder") { engine.release(overview: outlet) }
    }

    /// The overlay is invisible until its content is ready. A focus queued before the open, by the
    /// pointer crossing a window on its way into the edge zone, would raise and activate that
    /// window under it; the open forgets it.
    mutating func overviewOpenForgetsAQueuedFocus() {
        let (engine, monitor, first, second, _) = Self.picturesEngine()
        Self.scriptedPlatform(of: engine).runningApplication = { _ in true }
        let controller = engine.focusController
        controller.hopQueue.suspend()
        _ = engine.requestFocus(second.windowID)
        let queued = Self.scriptedWriter(of: engine).focuses.count
        engine.setOverview(open: true, monitorID: monitor.id)
        controller.hopQueue.resume()
        controller.hopQueue.sync {}
        ApplicationLane.of(pid: second.pid).sync {}
        check(Self.scriptedWriter(of: engine).focuses.count == queued,
              "an overview open forgets the focus queued before it (focuses \(Self.scriptedWriter(of: engine).focuses.map(\.window)))")
        engine.setOverview(open: false, monitorID: nil)
        _ = engine.requestFocus(first.windowID)
        controller.hopQueue.sync {}
        ApplicationLane.of(pid: first.pid).sync {}
        check(Self.scriptedWriter(of: engine).focuses.last?.window == first.windowID,
              "a focus asked after a close reaches the writer again")
    }

    /// A result for a window the kernel no longer wants a picture of is not news: the overview is
    /// not asked and the refused set does not change, for a window that left the want and after a close.
    mutating func picturesDropWhatTheKernelNoLongerWants() {
        let (engine, monitor, first, second, floating) = Self.picturesEngine()
        let pictures = Self.scriptedPictures(of: engine)
        let outlet = RecordingOutlet()
        _ = engine.serving("recorder") { engine.claim(overview: outlet) }
        outlet.isOpen = true
        engine.setOverview(open: true, monitorID: monitor.id)
        engine.store.activeWorkspace(for: monitor.id)!.state =
            WorkspaceState(columns: [[first.windowID]], focused: first.windowID)
        engine.relayoutAll(animated: false)
        check(engine.captureWanted == [first.windowID, floating.windowID],
              "the window that left the columns leaves the want (\(engine.captureWanted))")
        let image = Self.plainImage(width: 40, height: 30)
        pictures.pictureWasRefused(second.windowID)
        pictures.frameArrives(second.windowID, image)
        check(outlet.asks.frames.isEmpty && outlet.asks.refusals == 0 && engine.captureRefused.isEmpty,
              "a picture or a refusal for a window the kernel no longer wants asks the overview nothing")
        pictures.pictureWasRefused(floating.windowID)
        check(outlet.asks.refusals == 1 && engine.captureRefused == [floating.windowID],
              "a refusal for a window the kernel wants is kept")
        pictures.frameArrives(floating.windowID, image)
        check(outlet.asks.frames == [floating.windowID] && outlet.asks.refusals == 1
              && engine.captureRefused.isEmpty,
              "a frame for a window the kernel wants is news and takes the refusal back")
        engine.setOverview(open: false, monitorID: nil)
        pictures.pictureWasRefused(first.windowID)
        pictures.frameArrives(first.windowID, image)
        check(outlet.asks.frames == [floating.windowID] && outlet.asks.refusals == 1
              && engine.captureRefused.isEmpty,
              "after a close the kernel wants nothing, so nothing is news")
        engine.serving("recorder") { engine.release(overview: outlet) }
    }

    /// A reload while the overview presents closes the pictures; a reload while they are closed
    /// asks nothing but the close.
    mutating func picturesCloseOnReload() {
        let (engine, monitor, first, _, _) = Self.picturesEngine()
        let pictures = Self.scriptedPictures(of: engine)
        engine.setOverview(open: true, monitorID: monitor.id)
        check(pictures.opens.count == 1, "the overview opened")
        engine.reloadConfig(engine.config)
        check(pictures.closes == 1 && engine.capture(of: first.windowID) == nil, "a reload closes the pictures")
        let asked = pictures.asked.count
        engine.reloadConfig(engine.config)
        check(pictures.closes == 1 && pictures.asked.count == asked + 1,
              "a reload while closed asks the pictures only to stay closed")
        engine.setOverview(open: false, monitorID: nil)
        check(pictures.closes == 1, "a close of closed pictures changes nothing")

        // A2: forceCopy creates a standalone CGImage even for a 1:1 thumbnail-format image so
        // cropped sub-images never retain a 23 MiB full-display CGDataProvider.
        let thumb = DarwinPictures.downscale(Self.plainImage(width: 40, height: 30), toWidth: 40, height: 30)
        let passthrough = DarwinPictures.downscale(thumb, toWidth: 40, height: 30)
        let forced = DarwinPictures.downscale(thumb, toWidth: 40, height: 30, forceCopy: true)
        check(passthrough === thumb, "1:1 thumbnail-format downscale passes through when forceCopy is false")
        check(forced !== thumb && forced.width == 40 && forced.height == 30,
              "1:1 thumbnail-format downscale allocates a detached copy when forceCopy is true")

        // A2: batch capture occlusion guard flags cards covered by a front foreign window while
        // ignoring our own process's windows and windows behind the target card.
        let leftFrame = Box(x: 0, y: 40, width: 500, height: 800)
        let rightFrame = Box(x: 510, y: 40, width: 500, height: 800)
        let ownPID: pid_t = 4242
        let snapshots = [
            CGWindowSnapshot(id: 9001, pid: ownPID, layer: 20, ownerName: "wm",
                             bounds: Box(x: 0, y: 40, width: 1010, height: 800), onScreen: true),
            CGWindowSnapshot(id: 9002, pid: 700, layer: 10, ownerName: "NotificationCenter",
                             bounds: Box(x: 600, y: 50, width: 320, height: 120), onScreen: true),
            CGWindowSnapshot(id: 1001, pid: 100, layer: 0, ownerName: "Left", bounds: leftFrame, onScreen: true),
            CGWindowSnapshot(id: 1002, pid: 200, layer: 0, ownerName: "Right", bounds: rightFrame, onScreen: true),
            CGWindowSnapshot(id: 9003, pid: 800, layer: 0, ownerName: "Behind",
                             bounds: Box(x: 10, y: 50, width: 400, height: 400), onScreen: true),
            CGWindowSnapshot(id: 9004, pid: 1, layer: -2147483623, ownerName: "Wallpaper",
                             bounds: Box(x: 0, y: 0, width: 1200, height: 900), onScreen: true),
        ]
        let occluded = DarwinPictures.occludedBatchWindowIDs(
            targets: [(id: 1001, frame: leftFrame), (id: 1002, frame: rightFrame)],
            onScreenWindows: snapshots,
            ownPID: ownPID
        )
        check(occluded == [1002],
              "occludedBatchWindowIDs flags only cards covered by a foreign window in front (\(occluded))")
    }
}

extension SelfTest {
    mutating func aWallpaperNotDecodedIsDecodedOffTheCaller() {
        // The cover of a slide asked its wallpaper and, when none was decoded, decoded it on the
        // main thread: 129 ms at the median, on the first slide after a start.
        let lock = NSLock()
        var decodeThreads: [Thread] = []
        let decoded = DispatchSemaphore(value: 0)
        let cache = WallpaperCache(
            decode: { _, _ in
                lock.lock()
                decodeThreads.append(Thread.current)
                lock.unlock()
                decoded.signal()
                return SelfTest.plainImage(width: 64, height: 64)
            },
            waitTimeout: { 0 }
        )
        let pictures = DarwinPictures(wallpaper: cache)
        let key = WallpaperCache.ScreenKey(frame: CGRect(x: 0, y: 0, width: 100, height: 80), scale: 2)
        let request = WallpaperCache.Request(
            url: URL(fileURLWithPath: "/fixtures/wall.png"), modifiedAt: Date(timeIntervalSince1970: 1),
            pixelSize: CGSize(width: 200, height: 160)
        )
        check(pictures.wallpaper(forKey: key, resolving: { request }) == nil,
              "a wallpaper not decoded yet answers nil at once")
        check(decoded.wait(timeout: .now() + 5) == .success, "a wallpaper not decoded has a decode started")
        lock.lock()
        let threads = decodeThreads
        lock.unlock()
        check(!threads.isEmpty && threads.allSatisfy { $0 !== Thread.current },
              "the decode runs off the caller's thread (\(threads.count) decodes, \(threads.filter { $0 === Thread.current }.count) on the caller)")
        var served: CGImage?
        Self.pumpRunLoop(5) {
            served = pictures.wallpaper(forKey: key, resolving: { request })
            return served != nil
        }
        lock.lock()
        let count = decodeThreads.count
        lock.unlock()
        check(served != nil && count == 1, "once decoded the wallpaper is served from the cache (decodes \(count))")

        // Idle cache purge drops both retained thumbnails and decoded wallpapers when closed.
        let sample = SelfTest.plainImage(width: 32, height: 32)
        pictures.idlePurgeDelay = 0
        pictures.want(PictureWant(
            cards: [
                101: PictureCard(slot: PictureSize(width: 32, height: 32), native: nil),
                102: PictureCard(slot: PictureSize(width: 32, height: 32), native: nil),
            ],
            order: [101, 102], frameIntervalMs: 33, stage: .open(seeds: [:])
        ))
        pictures.installSeededSnapshots([(101, sample), (102, sample)])
        pictures.want(PictureWant(cards: [:], order: [], frameIntervalMs: 33, stage: .closed))
        check(pictures.retainedThumbnailCount == 2, "closing overview retains active thumbnails briefly for quick reopen")
        // Reopening with only window 101 prunes dead window 102 from retainedThumbnails.
        pictures.want(PictureWant(
            cards: [101: PictureCard(slot: PictureSize(width: 32, height: 32), native: nil)],
            order: [101], frameIntervalMs: 33, stage: .open(seeds: [:])
        ))
        check(pictures.retainedThumbnailCount == 1, "reopening prunes retained thumbnails of closed windows")
        pictures.want(PictureWant(cards: [:], order: [], frameIntervalMs: 33, stage: .closed))
        pictures.purgeIdleCaches()
        check(pictures.retainedThumbnailCount == 0 && cache.cachedByteCount == 0,
              "purgeIdleCaches releases both retained thumbnails and cached wallpapers when closed")
    }
}

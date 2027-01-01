// A kernel for a bench: the bench fixture of tests/Bench.swift as a public fixture, so a
// plugin's bench builds the same kernel on the public API alone.
import ApplicationServices
import CoreVideo
import Foundation
import WmCore
import WmDarwin
import WmKernel

public final class BenchKernel {
    public final class ScanScript {
        public var ids: Set<WindowId> = []
        public var updates: [WindowId: Box] = [:]
    }

    package let engine: Engine
    public let script = ScanScript()
    public let all: [WindowId]
    public let nudge: WindowRecord
    /// The host handle a plugin's feature gets.
    public let host: any PluginHost
    private let decodeCounter: DecodeCounter
    /// How many times the engine asked the machine whether the session is blind on the main
    /// thread. That read is the tick's dearest, so a bench prints it next to its median.
    package let sessionAsks: SessionAsks

    /// `windows` windows, tiled and floating, on `monitors` or two isolated displays; the
    /// catalog reads no live scan (it sees `script.ids`), and the applier writes no frame. The
    /// session is the machine's: the frontmost application, the pointer and the spaces are read
    /// where the engine asks, as the daemon's are, so a tick costs what the daemon's costs. The
    /// wallpaper cache decodes through `wallpaperDecode`; `wallpaperDecodes` counts the calls.
    public convenience init(
        windows: Int, monitors: [MonitorInfo]? = nil,
        wallpaperDecode: @escaping (URL, CGSize) -> CGImage?
    ) {
        self.init(counts: windows >= 30 ? (12, 4, 6, 8) : (3, 0, 1, 1),
                  monitors: monitors, wallpaperDecode: wallpaperDecode)
    }

    /// A display shape in points and its backing scale, as the engine sees it. `uhdHidpi` is a 4K
    /// panel at "looks like 1080p"; the engine lays out its 1920 × 1080 points.
    public enum BenchDisplay: String, CaseIterable {
        case qhd, uhd, uhdHidpi

        public var points: (width: Double, height: Double) {
            switch self {
            case .qhd: return (2560, 1440)
            case .uhd: return (3840, 2160)
            case .uhdHidpi: return (1920, 1080)
            }
        }

        public var backingScale: Double { self == .uhdHidpi ? 2 : 1 }

        public var label: String {
            let (w, h) = points
            return "\(Int(w))x\(Int(h))@\(Int(backingScale))x"
        }
    }

    package convenience init(dualScale scale: Int, displays shapes: [BenchDisplay] = [.qhd, .qhd]) {
        let displays = shapes.prefix(2).enumerated().map { index, shape in
            let (w, h) = shape.points
            let x = index == 0 ? 100_000.0 : 104_000.0
            let area = Box(x: x, y: 0, width: w, height: h)
            return MonitorInfo(id: MonitorId(901 + index), workArea: area, frame: area, backingScale: shape.backingScale)
        }
        self.init(counts: (12 * scale, 4 * scale, 8 * scale, 12 * scale),
                  monitors: displays, wallpaperDecode: { _, _ in nil })
        SelfTest.scriptedWriter(of: engine).countTimeoutsOnly()
    }

    private init(
        counts: (Int, Int, Int, Int), monitors: [MonitorInfo]?,
        wallpaperDecode: @escaping (URL, CGSize) -> CGImage?
    ) {
        let counter = DecodeCounter()
        let asks = SessionAsks()
        let wallpaperCache = WallpaperCache(decode: { url, pixels in
            counter.add(onMain: Thread.isMainThread)
            return wallpaperDecode(url, pixels)
        })
        let a = monitors?.first ?? MonitorInfo(id: 901, workArea: Box(x: 100_000, y: 0, width: 1000, height: 800),
                            frame: Box(x: 100_000, y: 0, width: 1000, height: 800))
        let b = monitors.flatMap { $0.count > 1 ? $0[1] : nil } ?? MonitorInfo(id: 902, workArea: Box(x: 101_000, y: 0, width: 1000, height: 800),
                            frame: Box(x: 101_000, y: 0, width: 1000, height: 800))
        let engine = SelfTest.isolatedEngine(
            config: Config(), monitors: [a, b], pictures: DarwinPictures(wallpaper: wallpaperCache))
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [a.id: 7, b.id: 8]
        engine.stateWriter = StateWriter { _ in true }
        // The fixture's pid does not exist: without this the applier would spend
        // ~1 ms per write in bootstrap_look_up2 on the ax lane, and that noise
        // would reach the main thread's timings through the applier's locks.
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let machine = DarwinPlatform()
        let platform = SelfTest.scriptedPlatform(of: engine)
        platform.frontmost = { machine.frontmostPID }
        platform.pointer = { machine.pointerLocation }
        platform.spaces = { machine.spaceSnapshot(for: $0) }
        platform.activeSpaceRead = { machine.activeSpaceID }
        platform.spaceSession = { machine.nativeSpaceSession }
        platform.sessionBlind = {
            if Thread.isMainThread { asks.count += 1 }
            return machine.sessionIsBlind
        }

        let (tiledA, floatingA, tiledA2, tiledB) = counts
        _ = engine.store.ensureWorkspace(id: 2, for: a.id)
        let wsA1 = engine.store.activeWorkspace(for: a.id)!
        let wsA2 = engine.store.workspace(id: 2, for: a.id)!
        let wsB1 = engine.store.activeWorkspace(for: b.id)!

        func record(_ id: WindowId, on monitor: MonitorInfo, space: Int, classification: WindowClass) -> WindowRecord {
            let frame = Box(x: monitor.frame.x + 20 + Double(id % 4) * 220, y: 60 + Double(id % 3) * 180,
                            width: 200, height: 160)
            let record = WindowRecord(windowID: id, pid: 993_001,
                                      ownerName: "Bench fixture", title: "", classification: classification,
                                      frame: frame)
            record.spaceID = space
            record.offScreen = true
            engine.catalog.register(record)
            return record
        }

        var next: WindowId = 996_000
        var ids: [WindowId] = []
        func seed(_ count: Int, on monitor: MonitorInfo, space: Int, into columns: inout [[WindowId]], floating: inout [WindowId: Box], classification: WindowClass = .tiled) {
            for _ in 0..<count {
                let rec = record(next, on: monitor, space: space, classification: classification)
                ids.append(rec.windowID)
                if classification == .tiled {
                    if columns.isEmpty || columns[columns.count - 1].count >= 3 { columns.append([]) }
                    columns[columns.count - 1].append(rec.windowID)
                } else {
                    // A tracked float of the workspace, as a user's float is. Claiming it too made
                    // it a plugin's window inside `floating`, which the audit refuses.
                    floating[rec.windowID] = rec.frame
                }
                next += 1
            }
        }

        var c1: [[WindowId]] = []
        var f1: [WindowId: Box] = [:]
        seed(tiledA, on: a, space: 7, into: &c1, floating: &f1)
        seed(floatingA, on: a, space: 7, into: &c1, floating: &f1, classification: .floatingTracked)
        wsA1.state.columns = c1
        wsA1.state.focused = c1.first?.first
        wsA1.floating = f1
        var c2: [[WindowId]] = []
        var f2: [WindowId: Box] = [:]
        seed(tiledA2, on: a, space: 7, into: &c2, floating: &f2)
        wsA2.state.columns = c2
        var cb: [[WindowId]] = []
        var fb: [WindowId: Box] = [:]
        seed(tiledB, on: b, space: 8, into: &cb, floating: &fb)
        wsB1.state.columns = cb
        wsB1.state.focused = cb.first?.first
        engine.focusedWindowID = wsA1.state.focused ?? wsB1.state.focused

        let script = self.script
        script.ids = Set(ids)
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: script.ids, frameUpdates: script.updates,
                 discovered: [], observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: script.ids)
        }

        nudge = engine.catalog.records[ids[0]]!
        all = ids
        self.engine = engine
        host = PluginHostHandle(engine: engine, owner: "bench")
        decodeCounter = counter
        sessionAsks = asks
    }

    /// Builds a plugin on this kernel the way the daemon does: inside its construction window.
    public func construct<T>(_ body: () -> T) -> T {
        engine.serving("bench", body)
    }

    /// The same kernel, decoding the desktop picture as the daemon does.
    public convenience init(windows: Int, monitors: [MonitorInfo]? = nil) {
        self.init(windows: windows, monitors: monitors, wallpaperDecode: { url, pixels in
            WallpaperCache.decode(url: url, pixelSize: pixels)
        })
    }

    /// The same kernel with a wallpaper cache whose every decode takes `seconds`, as a large
    /// photograph's does.
    public convenience init(
        windows: Int, monitors: [MonitorInfo]? = nil, slowWallpaperDecodeSeconds seconds: Double
    ) {
        self.init(windows: windows, monitors: monitors, wallpaperDecode: { url, pixels in
            Thread.sleep(forTimeInterval: seconds)
            return WallpaperCache.decode(url: url, pixelSize: pixels)
        })
    }

    /// The kernel's configuration.
    public var configuration: Config { engine.config }

    /// The pointer sits at `point` from now on.
    public func pointer(at point: Point) {
        SelfTest.scriptedPlatform(of: engine).pointer = { point }
    }

    /// The kernel's first full pass over its windows, as the daemon's after it started.
    public func reconcile() {
        engine.fullReconcile()
    }

    /// Switches visible columns on `monitorID` synchronously for layout/overview benchmarks.
    package func setColumns(_ count: Int, monitorID: MonitorId) {
        _ = engine.setColumns(.count(count), monitorID: monitorID)
    }

    /// Seeds every window in `all` with a thumbnail-format BGRA image inside `DarwinPictures`
    /// so live-overview benchmarks exercise the real capture + panel paths without ScreenCaptureKit.
    package func seedOverviewPictures(width: Int, height: Int) {
        guard let darwin = engine.pictures as? DarwinPictures else { return }
        let raw = SelfTest.plainImage(width: width, height: height)
        let formatted = DarwinPictures.downscale(raw, toWidth: width, height: height)
        darwin.installSeededSnapshots(all.map { ($0, formatted) })
    }

    /// Stores a freshly sized BGRA image into `id`'s capture and delivers `pictureArrived(id)`
    /// through the real kernel -> overview arrival path.
    package func deliverOverviewFrame(_ id: WindowId, image: CGImage) {
        guard let darwin = engine.pictures as? DarwinPictures,
            let capture = darwin.picture(id) as? DarwinPictures.WindowCapture
        else { return }
        capture.store(image)
        darwin.imageArrived(id)
    }

    /// Allocates a reusable 32BGRA `CVPixelBuffer` for live-overview benchmarks so repeated
    /// frame deliveries do not include test-fixture buffer allocation overhead.
    package static func makeOverviewPixelBuffer(width: Int, height: Int, fill: UInt8 = 160) -> CVPixelBuffer {
        SelfTest.pixelFrame(width: width, height: height, fill: fill, rowAlignment: 64)
    }

    /// Stores a pre-allocated `CVPixelBuffer` into `id`'s `WindowCapture` and delivers
    /// `imageArrived(id)` through the real kernel -> overview arrival path.
    @discardableResult
    package func deliverOverviewPixelBuffer(_ id: WindowId, buffer: CVPixelBuffer) -> (width: Int, height: Int)? {
        guard let darwin = engine.pictures as? DarwinPictures,
            let capture = darwin.picture(id) as? DarwinPictures.WindowCapture
        else { return nil }
        guard capture.store(buffer) else { return nil }
        darwin.imageArrived(id)
        return capture.storedSize
    }

    /// Stores a `CVPixelBuffer` at `capture`'s current target size (or `sourceSize` if supplied)
    /// into `id`'s `WindowCapture` and delivers `imageArrived(id)` through the real kernel ->
    /// overview path. Returns the capture's stored `(width, height)` after delivery.
    @discardableResult
    package func deliverOverviewPixelBuffer(
        _ id: WindowId,
        sourceSize: (width: Int, height: Int)? = nil,
        fill: UInt8 = 160
    ) -> (width: Int, height: Int)? {
        guard let darwin = engine.pictures as? DarwinPictures,
            let capture = darwin.picture(id) as? DarwinPictures.WindowCapture
        else { return nil }
        let stored = capture.storedSize
        let srcW = sourceSize?.width ?? stored.width
        let srcH = sourceSize?.height ?? stored.height
        guard srcW > 0, srcH > 0 else { return nil }
        let buffer = SelfTest.pixelFrame(width: srcW, height: srcH, fill: fill, rowAlignment: 64)
        guard capture.store(buffer) else { return nil }
        darwin.imageArrived(id)
        return capture.storedSize
    }

    /// Returns the `WindowCapture`'s current stored pixel size for `id`.
    package func captureStoredSize(of id: WindowId) -> (width: Int, height: Int)? {
        guard let darwin = engine.pictures as? DarwinPictures,
            let capture = darwin.picture(id) as? DarwinPictures.WindowCapture
        else { return nil }
        return capture.storedSize
    }

    /// Allocates a thumbnail-format BGRA `CGImage` of `(width, height)` for benchmark frame delivery.
    package static func makeOverviewFrameImage(width: Int, height: Int) -> CGImage {
        DarwinPictures.downscale(SelfTest.plainImage(width: width, height: height), toWidth: width, height: height)
    }

    /// Measures `DarwinPictures.WindowCapture.store(_ frame: CVPixelBuffer)` for steady-state
    /// 1:1 copy (`source == target`) or transient mismatched-size scaling (`source != target`).
    package static func benchCaptureStore(
        targetWidth: Int,
        targetHeight: Int,
        sourceWidth: Int,
        sourceHeight: Int,
        iterations: Int
    ) -> (p50Us: Double, p95Us: Double) {
        let capture = DarwinPictures.WindowCapture(
            windowID: 996_999,
            pixelWidth: targetWidth,
            pixelHeight: targetHeight,
            streamWidth: targetWidth,
            streamHeight: targetHeight
        )
        let frameA = SelfTest.pixelFrame(width: sourceWidth, height: sourceHeight, fill: 140, rowAlignment: 64)
        let frameB = SelfTest.pixelFrame(width: sourceWidth, height: sourceHeight, fill: 180, rowAlignment: 64)
        for i in 0..<20 {
            _ = capture.store((i & 1) == 0 ? frameA : frameB)
        }
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        for i in 0..<iterations {
            let t0 = DispatchTime.now().uptimeNanoseconds
            _ = capture.store((i & 1) == 0 ? frameA : frameB)
            let t1 = DispatchTime.now().uptimeNanoseconds
            samples.append(Double(t1 &- t0) / 1_000.0)
        }
        samples.sort()
        let p50 = samples[samples.count / 2]
        let p95 = samples[min(samples.count - 1, Int(Double(samples.count - 1) * 0.95))]
        return (p50, p95)
    }

    /// How many wallpaper decodes ran, and how many of them on the main thread.
    public var wallpaperDecodes: String { decodeCounter.text }

    /// Asked and read on the main thread alone.
    package final class SessionAsks {
        package var count = 0
    }

    /// Decodes run on more than one thread and the bench reads on main.
    private final class DecodeCounter {
        private let lock = NSLock()
        private var value = 0
        private var onMain = 0

        func add(onMain main: Bool) {
            lock.lock()
            value += 1
            if main { onMain += 1 }
            lock.unlock()
        }

        var count: (Int, Int) {
            lock.lock()
            defer { lock.unlock() }
            return (value, onMain)
        }

        var text: String {
            let (value, onMain) = count
            return "\(value) on_main=\(onMain)"
        }
    }

}

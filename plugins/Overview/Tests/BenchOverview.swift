// A bench of the suite: its file sits under Tests/, so both builds link it into wm-diagnostics,
// never into the installed binary.
@testable import Overview
import AppKit
import CoreVideo
import Foundation
import QuartzCore
import WmCore
import WmSelfTests
import WmWidgets

// Opens the real overview over the bench fixture and holds it, so the panel backings and the
// wallpaper cache are visible to `vmmap` and `footprint` from outside the process. The fixture
// reads no live window and writes no AX: `Bench.buildFixture` stubs the scan and the frame writes.
// Each open prints the milliseconds from `open()` to the reveal the coordinator itself records
// (`after_ms`, the number the live `overview reveal` line carries), to the return of `open()` and to
// the Core Animation commit that hands the panel to the window server.
enum BenchOverview {
    static func run(_ arguments: [String]) -> Int32 {
        var hold = 4.0
        if let flag = arguments.firstIndex(of: "--bench-overview"), arguments.count > flag + 1 {
            guard let value = Double(arguments[flag + 1]), value >= 1 else {
                FileHandle.standardError.write(
                    Data("wm-diagnostics: --bench-overview takes a hold in seconds\n".utf8)
                )
                return 2
            }
            hold = min(value, 60)
        }

        let monitors = MonitorInfo.all()
        guard let presented = monitors.first else {
            print("overview: no display")
            return 1
        }
        // A picture that takes 150 ms to decode, as a large photograph does: a first open that
        // had to decode it could not stay under that.
        let kernel = BenchKernel(windows: 30, monitors: monitors, slowWallpaperDecodeSeconds: 0.15)
        kernel.pointer(at: Point(
            x: presented.frame.x + presented.frame.width / 2,
            y: presented.frame.y + presented.frame.height / 2
        ))
        // The feature as the daemon builds it: it claims the overview and owns the coordinator.
        let feature = kernel.construct {
            Feature(context: PluginContext(
                config: kernel.configuration, host: kernel.host,
                settings: PluginSettings.fixture([:], plugin: "overview"),
                stateDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            ))
        }
        guard let coordinator = feature.coordinator else {
            print("overview: the feature did not claim the overview")
            return 1
        }
        kernel.reconcile()

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        phase("fixture", windows: kernel.all.count, monitors: monitors.count)
        phase("baseline", windows: kernel.all.count, monitors: monitors.count)
        coordinator.prewarm()
        phase("prewarmed", windows: kernel.all.count, monitors: monitors.count, decodes: kernel.wallpaperDecodes)

        let openAt = 4.6
        let closeAt = openAt + hold
        let secondOpenAt = closeAt + 1.5
        let secondCloseAt = secondOpenAt + hold
        let openSampleAt = openAt + min(1, hold / 2)
        DispatchQueue.main.asyncAfter(deadline: .now() + openAt) {
            open(tag: "1", hold: hold, coordinator)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + openSampleAt) {
            phase(
                "open", windows: kernel.all.count, monitors: monitors.count,
                decodes: kernel.wallpaperDecodes, opened: coordinator.isOpen
            )
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + closeAt) {
            reveal(tag: "1", coordinator)
            coordinator.close()
            Trace.log("overview bench close owner=Bench fixture")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + secondOpenAt) {
            open(tag: "2", hold: hold, coordinator)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + secondCloseAt) {
            reveal(tag: "2", coordinator)
            coordinator.close()
            Trace.log("overview bench close owner=Bench fixture")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + secondCloseAt + 2) {
            phase("closed", windows: kernel.all.count, monitors: monitors.count, decodes: kernel.wallpaperDecodes)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + secondCloseAt + 6) {
            exit(0)
        }
        muteOverlayInput()
        app.run()
        return 0
    }

    // Reveal sets ignoresMouseEvents back to false, so the mute repeats until exit.
    private static func muteOverlayInput() {
        Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { _ in
            for window in NSApplication.shared.windows where window is OverlayPanel {
                window.ignoresMouseEvents = true
            }
        }
    }

    private static func open(tag: String, hold: Double, _ coordinator: OverviewCoordinator) {
        let startedAt = CFAbsoluteTimeGetCurrent()
        coordinator.open()
        let returnedAt = CFAbsoluteTimeGetCurrent()
        CATransaction.flush()
        let committedAt = CFAbsoluteTimeGetCurrent()
        print(
            "overview open tag=\(tag) open_ms=\(milliseconds(startedAt, returnedAt)) "
                + "commit_ms=\(milliseconds(startedAt, committedAt))"
        )
        fflush(stdout)
        Trace.log(
            "overview bench open tag=\(tag) monitor=\(coordinator.openMonitorID ?? 0) "
                + "hold_ms=\(Int(hold * 1000)) owner=Bench fixture"
        )
    }

    private static func reveal(tag: String, _ coordinator: OverviewCoordinator) {
        let muted = NSApplication.shared.windows.allSatisfy {
            !($0 is OverlayPanel) || $0.ignoresMouseEvents
        }
        guard let reveal = coordinator.lastReveal else {
            print("overview reveal-bench tag=\(tag) reveal_ms=- muted=\(muted ? 1 : 0)")
            fflush(stdout)
            return
        }
        print(
            "overview reveal-bench tag=\(tag) reveal_ms=\(String(format: "%.1f", reveal.afterMs)) "
                + "timed_out=\(reveal.timedOut) active_ready=\(reveal.activeReady)/\(reveal.activeTotal) "
                + "ready=\(reveal.ready)/\(reveal.wanted) muted=\(muted ? 1 : 0)"
        )
        fflush(stdout)
    }

    private static func milliseconds(_ from: CFAbsoluteTime, _ to: CFAbsoluteTime) -> String {
        String(format: "%.2f", (to - from) * 1000)
    }

    private static func phase(
        _ name: String, windows: Int, monitors: Int, decodes: String? = nil, opened: Bool? = nil
    ) {
        var line = "overview phase=\(name) footprint_bytes=\(Footprint.now()) windows=\(windows) monitors=\(monitors)"
        if let decodes { line += " wallpaper_decodes=\(decodes)" }
        if let opened { line += " opened=\(opened ? 1 : 0)" }
        print(line)
        fflush(stdout)
    }
}

extension BenchOverview {
    static func runDraw(_ arguments: [String]) -> Int32 {
        var iterations = 1000
        if let flag = arguments.firstIndex(of: "--iterations"), arguments.count > flag + 1,
            let value = Int(arguments[flag + 1]), value > 0
        {
            iterations = value
        }
        let width = 320, height = 400
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            pixels[index] = UInt8(index % 251)
            pixels[index + 1] = UInt8((index / 3) % 241)
            pixels[index + 2] = UInt8((index / 7) % 239)
            pixels[index + 3] = 255
        }
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
            )
        else {
            print("overview-draw: no image")
            return 1
        }
        let border = Config().border
        let rect = CGRect(x: 300, y: 200, width: 200, height: 160)
        let canvasWidth = 1200, canvasHeight = 900
        var backing = [UInt8](repeating: 0, count: canvasWidth * canvasHeight * 4)
        return backing.withUnsafeMutableBytes { raw -> Int32 in
            guard let context = CGContext(
                data: raw.baseAddress, width: canvasWidth, height: canvasHeight, bitsPerComponent: 8,
                bytesPerRow: canvasWidth * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                print("overview-draw: no context")
                return 1
            }
            func picture() {
                context.saveGState()
                context.clip(to: rect)
                context.translateBy(x: rect.minX, y: rect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.interpolationQuality = .high
                context.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
                context.restoreGState()
            }
            func median(_ values: [Double]) -> Double {
                let ordered = values.sorted()
                return ordered[ordered.count / 2]
            }
            func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
            func micros(_ from: UInt64) -> Double { Double(now() - from) / 1_000 }
            var active: [Double] = [], inactive: [Double] = [], pictures: [Double] = [], boxes: [Double] = []
            for index in 0..<(iterations + 100) {
                let boxStart = now()
                picture()
                let pictureEnd = now()
                BorderDrawing.drawBorder(border, active: true, radius: 10, scale: 0.5, in: context, rect: rect)
                let activeEnd = now()
                BorderDrawing.drawBorder(border, active: false, radius: 10, scale: 0.5, in: context, rect: rect)
                let boxEnd = now()
                guard index >= 100 else { continue }
                pictures.append(Double(pictureEnd - boxStart) / 1_000)
                active.append(Double(activeEnd - pictureEnd) / 1_000)
                inactive.append(Double(boxEnd - activeEnd) / 1_000)
                boxes.append(Double(boxEnd - boxStart) / 1_000)
            }
            context.clear(CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))
            picture()
            let bytes = raw.bindMemory(to: UInt8.self)
            var ink = 0
            for offset in stride(from: 3, to: raw.count, by: 4) where bytes[offset] != 0 { ink += 1 }
            print(
                String(
                    format: "overview-draw iterations=%d source=%dx%d box=%.0fx%.0f picture=%.1fus border-active=%.1fus border-inactive=%.1fus whole-box=%.1fus inked-pixels=%d",
                    iterations, width, height, rect.width, rect.height, median(pictures), median(active),
                    median(inactive), median(boxes), ink
                )
            )
            let canvas = CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight)
            var direct: [Double] = [], copies: [Double] = [], panelCopies: [Double] = []
            var start = now()
            var backdrop = OverviewAppearance.BackdropCache()
            backdrop.update(
                to: .init(
                    picture: image, size: canvas.size, scale: 1,
                    opacity: OverviewAppearance.backdropOpacity(progress: 1)))
            let composition = micros(start)
            // What the view copies into: the panel's backing format, an sRGB layer holding BGRA.
            var panelBacking = [UInt8](repeating: 0, count: canvasWidth * canvasHeight * 4)
            let panelCopied = panelBacking.withUnsafeMutableBytes { raw -> [Double] in
                guard let panel = CGContext(
                    data: raw.baseAddress, width: canvasWidth, height: canvasHeight, bitsPerComponent: 8,
                    bytesPerRow: canvasWidth * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                ) else { return [] }
                for index in 0..<(iterations + 100) {
                    start = now()
                    backdrop.draw(in: canvas, context: panel)
                    let copied = now()
                    guard index >= 100 else { continue }
                    panelCopies.append(Double(copied - start) / 1_000)
                }
                return panelCopies
            }
            for index in 0..<(iterations + 100) {
                start = now()
                OverviewAppearance.drawBackdrop(image, in: canvas, backingScale: 1, progress: 1, context: context)
                let drawn = now()
                backdrop.draw(in: canvas, context: context)
                let copied = now()
                guard index >= 100 else { continue }
                direct.append(Double(drawn - start) / 1_000)
                copies.append(Double(copied - drawn) / 1_000)
            }
            print(
                String(
                    format: "overview-backdrop canvas=%dx%d source=%dx%d direct=%.1fus compose=%.1fus copy=%.1fus copy-panel=%.1fus",
                    canvasWidth, canvasHeight, width, height, median(direct), composition, median(copies),
                    panelCopied.isEmpty ? -1 : median(panelCopied)
                )
            )
            return ink >= Int(rect.width * rect.height) ? 0 : 1
        }
    }

    private static func processUsage() -> rusage_info_v6? {
        var info = rusage_info_v6()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V6, $0)
            }
        }
        return status == 0 ? info : nil
    }

    private static func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
        return sorted[idx]
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }

    /// Deterministic benchmark covering live Overview runtime paths:
    /// 1. `live_frame`: streaming frame delivery (`captureFrameArrived` + display sync) across all windows
    /// 2. `idle_refresh`: `coordinator.refresh()` while layout is unchanged
    /// 3. `resize_relayout`: live column resize (`2 -> 3 -> 4`) + `refresh()` + display sync while open
    /// 4. `capture_copy` / `capture_scale`: `WindowCapture.store(_ frame:)` 1:1 copy vs transient resize scale
    /// 5. `session_30hz`: 5 rounds of a 2-second-equivalent (60-tick) live 30 Hz Overview session
    ///    with streaming frames, periodic refreshes, and column resizes, reporting CPU %, latency, and energy.
    static func runLive(_ arguments: [String]) -> Int32 {
        var iterations = 400
        if let flag = arguments.firstIndex(of: "--iterations"), arguments.count > flag + 1,
            let value = Int(arguments[flag + 1]), value > 0
        {
            iterations = value
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let hostBackingScale = Double(max(NSScreen.main?.backingScaleFactor ?? 2, 1))
        let displayA = MonitorInfo(
            id: 901,
            workArea: Box(x: 0, y: 0, width: 2560, height: 1440),
            frame: Box(x: 0, y: 0, width: 2560, height: 1440),
            backingScale: hostBackingScale
        )
        let displayB = MonitorInfo(
            id: 902,
            workArea: Box(x: 2560, y: 0, width: 2560, height: 1440),
            frame: Box(x: 2560, y: 0, width: 2560, height: 1440),
            backingScale: hostBackingScale
        )
        let kernel = BenchKernel(windows: 30, monitors: [displayA, displayB], wallpaperDecode: { _, _ in nil })
        kernel.pointer(at: Point(x: 1280, y: 720))
        let feature = kernel.construct {
            Feature(context: PluginContext(
                config: kernel.configuration, host: kernel.host,
                settings: PluginSettings.fixture([:], plugin: "overview"),
                stateDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            ))
        }
        guard let coordinator = feature.coordinator else {
            print("overview-live: feature did not claim overview")
            return 1
        }
        kernel.reconcile()
        coordinator.open()
        kernel.seedOverviewPictures(width: 640, height: 400)
        // Reveal the panel synchronously so live-frame and resize paths exercise visible-panel rendering.
        coordinator.revealWhenContentReady(timedOut: true)
        guard let panel = coordinator.panels[displayA.id], let contentView = panel.contentView else {
            print("overview-live: missing overlay panel")
            coordinator.close()
            return 1
        }
        panel.ignoresMouseEvents = true
        contentView.needsDisplay = true
        contentView.displayIfNeeded()
        CATransaction.flush()

        let frameA = BenchKernel.makeOverviewFrameImage(width: 640, height: 400)
        let frameB = BenchKernel.makeOverviewFrameImage(width: 640, height: 400)
        let allIDs = kernel.all

        func nowNs() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

        // 1. Live single-window frame arrival (`captureFrameArrived` + display sync).
        for i in 0..<30 {
            let id = allIDs[i % allIDs.count]
            kernel.deliverOverviewFrame(id, image: (i & 1) == 0 ? frameA : frameB)
            contentView.displayIfNeeded()
        }
        CATransaction.flush()
        var liveFrameSamples: [Double] = []
        liveFrameSamples.reserveCapacity(iterations)
        for i in 0..<iterations {
            let id = allIDs[i % allIDs.count]
            let img = (i & 1) == 0 ? frameA : frameB
            let t0 = nowNs()
            kernel.deliverOverviewFrame(id, image: img)
            contentView.displayIfNeeded()
            let t1 = nowNs()
            liveFrameSamples.append(Double(t1 &- t0) / 1_000.0)
        }
        CATransaction.flush()
        liveFrameSamples.sort()

        // 2. Idle `coordinator.refresh()` (unchanged layout).
        for _ in 0..<20 { coordinator.refresh() }
        var idleRefreshSamples: [Double] = []
        idleRefreshSamples.reserveCapacity(iterations)
        for _ in 0..<iterations {
            let t0 = nowNs()
            coordinator.refresh()
            let t1 = nowNs()
            idleRefreshSamples.append(Double(t1 &- t0) / 1_000.0)
        }
        idleRefreshSamples.sort()

        // 3. Live column resize (`2 -> 3 -> 4`) + `refresh()` + `displayIfNeeded()` while open.
        let columnCycle = [2, 3, 4]
        for i in 0..<12 {
            kernel.setColumns(columnCycle[i % 3], monitorID: displayA.id)
            coordinator.refresh()
            contentView.displayIfNeeded()
        }
        CATransaction.flush()
        let resizeIters = min(iterations, 200)
        var resizeSamples: [Double] = []
        resizeSamples.reserveCapacity(resizeIters)
        for i in 0..<resizeIters {
            let cols = columnCycle[i % 3]
            let t0 = nowNs()
            kernel.setColumns(cols, monitorID: displayA.id)
            coordinator.refresh()
            contentView.displayIfNeeded()
            let t1 = nowNs()
            resizeSamples.append(Double(t1 &- t0) / 1_000.0)
        }
        CATransaction.flush()
        resizeSamples.sort()

        // 4. Drag preview & cross-workspace window move (`drop_layout` + `drop_to_image`).
        //    Moves a tiled window back and forth between Workspace 1 (3-window column) and
        //    Workspace 2's right edge (new 1-window full-height column), changing workspace,
        //    card rect, aspect ratio, and backing pixel size on every move, and verifies that
        //    the card layer rect, `WindowCapture.storedSize`, and 1:1 rendered CGImage
        //    dimensions all settle with zero distortion or mismatch.
        let movedID = allIDs[0]
        func workspaceDropPoint(index: Int, xFraction: Double) -> Point? {
            guard let current = coordinator.currentPlan(for: displayA.id),
                current.workspaceCards.indices.contains(index)
            else { return nil }
            let card = current.workspaceCards[index]
            return Point(x: card.x + card.width * xFraction, y: card.y + card.height * 0.5)
        }
        let ws1Point = workspaceDropPoint(index: 0, xFraction: 0.15) ?? Point(x: 300, y: 360)
        let ws2Point = workspaceDropPoint(index: 1, xFraction: 0.85) ?? Point(x: 900, y: 1080)

        for i in 0..<20 {
            _ = coordinator.updatePlacementPreview(
                id: movedID,
                at: (i & 1) == 0 ? ws2Point : ws1Point,
                monitorID: displayA.id
            )
            contentView.needsDisplay = true
            contentView.displayIfNeeded()
        }
        coordinator.clearPlacementPreview()
        contentView.needsDisplay = true
        contentView.displayIfNeeded()
        CATransaction.flush()

        let dragIters = min(iterations, 200)
        var dragPreviewSamples: [Double] = []
        dragPreviewSamples.reserveCapacity(dragIters)
        for i in 0..<dragIters {
            let pt = (i & 1) == 0 ? ws2Point : ws1Point
            let t0 = nowNs()
            let changed = coordinator.updatePlacementPreview(id: movedID, at: pt, monitorID: displayA.id)
            if changed {
                contentView.needsDisplay = true
                contentView.displayIfNeeded()
            }
            let t1 = nowNs()
            dragPreviewSamples.append(Double(t1 &- t0) / 1_000.0)
        }
        coordinator.clearPlacementPreview()
        contentView.needsDisplay = true
        contentView.displayIfNeeded()
        CATransaction.flush()
        dragPreviewSamples.sort()

        let dropIters = min(iterations, 120)
        var pixelBufferPool: [Int: CVPixelBuffer] = [:]
        func pooledBuffer(width: Int, height: Int, fill: UInt8) -> CVPixelBuffer {
            let key = width * 100_000 + height
            if let existing = pixelBufferPool[key] { return existing }
            let created = BenchKernel.makeOverviewPixelBuffer(width: width, height: height, fill: fill)
            pixelBufferPool[key] = created
            return created
        }

        // Warmup drops (populates reusable CVPixelBuffers for both destination card sizes).
        for i in 0..<6 {
            let dest = (i & 1) == 0 ? ws2Point : ws1Point
            let oldSize = kernel.captureStoredSize(of: movedID) ?? (640, 400)
            coordinator.drop(id: movedID, at: dest, monitorID: displayA.id)
            contentView.displayIfNeeded()
            let newSize = kernel.captureStoredSize(of: movedID) ?? oldSize
            let oldBuf = pooledBuffer(width: oldSize.width, height: oldSize.height, fill: 140)
            let newBuf = pooledBuffer(width: newSize.width, height: newSize.height, fill: 180)
            _ = kernel.deliverOverviewPixelBuffer(movedID, buffer: oldBuf)
            _ = kernel.deliverOverviewPixelBuffer(movedID, buffer: newBuf)
            contentView.displayIfNeeded()
            CATransaction.flush()
        }

        var dropLayoutSamples: [Double] = []
        var dropToImageSamples: [Double] = []
        dropLayoutSamples.reserveCapacity(dropIters)
        dropToImageSamples.reserveCapacity(dropIters)
        var dropVerifyErrors = 0
        var dropResizeTransitions = 0
        var firstVerifyDiagnostic: String?
        let panelScale = max(panel.backingScaleFactor, 1)
        for i in 0..<dropIters {
            let targetWsIndex = (i & 1) == 0 ? 1 : 0
            let dest = targetWsIndex == 1 ? ws2Point : ws1Point
            let oldSize = kernel.captureStoredSize(of: movedID) ?? (640, 400)
            let oldBuf = pooledBuffer(width: oldSize.width, height: oldSize.height, fill: 140)
            let t0 = nowNs()
            coordinator.drop(id: movedID, at: dest, monitorID: displayA.id)
            contentView.displayIfNeeded()
            CATransaction.flush()
            let tLayout = nowNs()
            let newSize = kernel.captureStoredSize(of: movedID) ?? oldSize
            let newBuf = pooledBuffer(width: newSize.width, height: newSize.height, fill: 180)
            // Simulate 1 transient old-size frame followed by the crisp resized destination frame.
            _ = kernel.deliverOverviewPixelBuffer(movedID, buffer: oldBuf)
            _ = kernel.deliverOverviewPixelBuffer(movedID, buffer: newBuf)
            contentView.displayIfNeeded()
            CATransaction.flush()
            let tSettled = nowNs()
            dropLayoutSamples.append(Double(tLayout &- t0) / 1_000.0)
            dropToImageSamples.append(Double(tSettled &- t0) / 1_000.0)
            if oldSize.width != newSize.width || oldSize.height != newSize.height {
                dropResizeTransitions += 1
            }

            // Verify end-state integrity: card moved to target workspace, layer rect matches
            // layout placement, and rendered image matches backing pixels 1:1 (no stale size).
            if let assigned = kernel.host.assignment(of: movedID), assigned.index != targetWsIndex {
                dropVerifyErrors += 1
                if firstVerifyDiagnostic == nil {
                    firstVerifyDiagnostic = "ws_mismatch expected=\(targetWsIndex) got=\(assigned.index)"
                }
            } else if let view = contentView as? OverlayView,
                let state = view.renderedCardState(for: movedID),
                let expectedPlacement = coordinator.overviewPlacement(for: movedID)
            {
                let expectedRect = OverviewAppearance.pixelAlignedRect(
                    CGRect(
                        x: expectedPlacement.frame.x,
                        y: expectedPlacement.frame.y,
                        width: expectedPlacement.frame.width,
                        height: expectedPlacement.frame.height
                    ),
                    backingScale: panelScale
                )
                let expectedW = Int((expectedRect.width * panelScale).rounded())
                let expectedH = Int((expectedRect.height * panelScale).rounded())
                let rectMatches = abs(state.frame.origin.x - expectedRect.origin.x) <= 1
                    && abs(state.frame.origin.y - expectedRect.origin.y) <= 1
                    && abs(state.frame.width - expectedRect.width) <= 1
                    && abs(state.frame.height - expectedRect.height) <= 1
                let imageMatches = abs(state.imageWidth - expectedW) <= 2
                    && abs(state.imageHeight - expectedH) <= 2
                if !rectMatches || !imageMatches {
                    dropVerifyErrors += 1
                    if firstVerifyDiagnostic == nil {
                        firstVerifyDiagnostic = "card_mismatch scale=\(panelScale) hostScale=\(hostBackingScale) rect=\(state.frame) expRect=\(expectedRect) img=\(state.imageWidth)x\(state.imageHeight) expImg=\(expectedW)x\(expectedH) stored=\(newSize.width)x\(newSize.height)"
                    }
                }
            } else {
                dropVerifyErrors += 1
                if firstVerifyDiagnostic == nil {
                    firstVerifyDiagnostic = "missing_card_state"
                }
            }
        }
        if let firstVerifyDiagnostic {
            print("drop_verify_diag \(firstVerifyDiagnostic)")
        }
        dropLayoutSamples.sort()
        dropToImageSamples.sort()

        // 5. Capture store microbenchmarks (1:1 steady copy vs transient mismatched resize scale).
        let captureIters = min(iterations, 300)
        let copyStats = BenchKernel.benchCaptureStore(
            targetWidth: 640, targetHeight: 400, sourceWidth: 640, sourceHeight: 400, iterations: captureIters
        )
        let scaleStats = BenchKernel.benchCaptureStore(
            targetWidth: 640, targetHeight: 400, sourceWidth: 960, sourceHeight: 600, iterations: captureIters
        )

        print("overview-live windows=\(allIDs.count) displays=2 iterations=\(iterations)")
        print(String(
            format: "live_frame p50_us=%.2f p95_us=%.2f p99_us=%.2f",
            percentile(liveFrameSamples, 0.50),
            percentile(liveFrameSamples, 0.95),
            percentile(liveFrameSamples, 0.99)
        ))
        print(String(
            format: "idle_refresh p50_us=%.2f p95_us=%.2f p99_us=%.2f",
            percentile(idleRefreshSamples, 0.50),
            percentile(idleRefreshSamples, 0.95),
            percentile(idleRefreshSamples, 0.99)
        ))
        print(String(
            format: "resize_relayout p50_us=%.2f p95_us=%.2f p99_us=%.2f",
            percentile(resizeSamples, 0.50),
            percentile(resizeSamples, 0.95),
            percentile(resizeSamples, 0.99)
        ))
        print(String(
            format: "drag_preview p50_us=%.2f p95_us=%.2f p99_us=%.2f",
            percentile(dragPreviewSamples, 0.50),
            percentile(dragPreviewSamples, 0.95),
            percentile(dragPreviewSamples, 0.99)
        ))
        print(String(
            format: "drop_layout p50_us=%.2f p95_us=%.2f p99_us=%.2f resized=%d errors=%d",
            percentile(dropLayoutSamples, 0.50),
            percentile(dropLayoutSamples, 0.95),
            percentile(dropLayoutSamples, 0.99),
            dropResizeTransitions,
            dropVerifyErrors
        ))
        print(String(
            format: "drop_to_image p50_us=%.2f p95_us=%.2f p99_us=%.2f resized=%d errors=%d",
            percentile(dropToImageSamples, 0.50),
            percentile(dropToImageSamples, 0.95),
            percentile(dropToImageSamples, 0.99),
            dropResizeTransitions,
            dropVerifyErrors
        ))
        print(String(
            format: "capture_copy p50_us=%.2f p95_us=%.2f size=640x400",
            copyStats.p50Us, copyStats.p95Us
        ))
        print(String(
            format: "capture_scale p50_us=%.2f p95_us=%.2f size=960x600->640x400",
            scaleStats.p50Us, scaleStats.p95Us
        ))

        // 6. Simulated 2-second 30 Hz live Overview session (60 ticks × 30 windows streaming,
        //    periodic refreshes, 6 column resizes, and 2 cross-workspace window drops per
        //    2-second round; 1 warmup + 5 rounds).
        let ticksPerRound = 60
        let rounds = 5
        func runSessionRound() -> (
            wallMs: Double, cpuMs: Double, p50: Double, p95: Double, p99: Double,
            footprintMiB: Double, energyMj: Double
        ) {
            let u0 = processUsage()
            let cpuStart = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            let tStart = nowNs()
            var tickSamples: [Double] = []
            tickSamples.reserveCapacity(ticksPerRound)
            for tick in 0..<ticksPerRound {
                let t0 = nowNs()
                let img = (tick & 1) == 0 ? frameA : frameB
                for id in allIDs {
                    kernel.deliverOverviewFrame(id, image: img)
                }
                if tick % 3 == 0 {
                    coordinator.refresh()
                }
                if tick % 10 == 5 {
                    kernel.setColumns(columnCycle[(tick / 10) % 3], monitorID: displayA.id)
                    coordinator.refresh()
                }
                if tick == 15 || tick == 45 {
                    let dest = tick == 15 ? ws2Point : ws1Point
                    coordinator.drop(id: movedID, at: dest, monitorID: displayA.id)
                    if let sz = kernel.captureStoredSize(of: movedID) {
                        let buf = pooledBuffer(width: sz.width, height: sz.height, fill: 180)
                        _ = kernel.deliverOverviewPixelBuffer(movedID, buffer: buf)
                    }
                }
                contentView.displayIfNeeded()
                CATransaction.flush()
                let t1 = nowNs()
                tickSamples.append(Double(t1 &- t0) / 1_000.0)
            }
            let tEnd = nowNs()
            let cpuEnd = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            let u1 = processUsage()
            tickSamples.sort()
            let wallMs = Double(tEnd &- tStart) / 1_000_000.0
            let cpuMs = Double(cpuEnd &- cpuStart) / 1_000_000.0
            let energyMj: Double
            if let u0, let u1 {
                let energyNj = u1.ri_energy_nj >= u0.ri_energy_nj ? (u1.ri_energy_nj - u0.ri_energy_nj) : 0
                energyMj = Double(energyNj) / 1_000_000.0
            } else {
                energyMj = 0
            }
            let footprintMiB = Double(Footprint.now()) / (1024.0 * 1024.0)
            return (
                wallMs, cpuMs,
                percentile(tickSamples, 0.50),
                percentile(tickSamples, 0.95),
                percentile(tickSamples, 0.99),
                footprintMiB, energyMj
            )
        }

        _ = runSessionRound() // warmup
        for round in 1...rounds {
            let r = runSessionRound()
            let equivCpuPct = r.cpuMs / 2000.0 * 100.0
            let equivMw = r.energyMj / 2.0
            print(String(
                format: "mode=overview30hz round=%d ticks=%d windows=%d wall_ms=%.2f p50_us=%.2f p95_us=%.2f p99_us=%.2f cpu_ms=%.2f equiv_cpu_pct=%.2f footprint_mib=%.2f energy_mj=%.3f equiv_mw=%.2f",
                round, ticksPerRound, allIDs.count, r.wallMs, r.p50, r.p95, r.p99,
                r.cpuMs, equivCpuPct, r.footprintMiB, r.energyMj, equivMw
            ))
        }

        coordinator.close()
        withExtendedLifetime(feature) {}
        return 0
    }
}

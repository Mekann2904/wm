// A bench of the suite: its file sits under Tests/, so both builds link it into wm-diagnostics,
// never into the installed binary.
@testable import Overview
import AppKit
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
}

// A bench of the suite: its file sits under Tests/, so both builds link it into wm-diagnostics,
// never into the installed binary.
@testable import Overview
import AppKit
import Foundation
import QuartzCore
import WmCore
import WmSelfTests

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

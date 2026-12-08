import AppKit
import Foundation

@testable import WmCore

// Opens the real overview over the bench fixture and holds it, so the panel backings and the
// wallpaper cache are visible to `vmmap` and `footprint` from outside the process. The fixture
// reads no live window and writes no AX: `Bench.buildFixture` stubs the scan and the frame writes.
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
        let (engine, _, ids, _) = Bench.buildFixture(windows: 30, monitors: monitors)
        engine.readPointerLocation = {
            Point(
                x: presented.frame.x + presented.frame.width / 2,
                y: presented.frame.y + presented.frame.height / 2
            )
        }
        let coordinator = OverviewCoordinator(engine: engine)
        engine.overlay = coordinator
        engine.fullReconcile()

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        phase("fixture", windows: ids.count, monitors: monitors.count)
        coordinator.prewarm()

        let openAt = 4.6
        let closeAt = openAt + hold
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            phase("baseline", windows: ids.count, monitors: monitors.count)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + openAt) {
            coordinator.open()
            Trace.log(
                "overview bench open monitor=\(coordinator.openMonitorID ?? 0) "
                    + "hold_ms=\(Int(hold * 1000)) owner=Bench fixture"
            )
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + openAt + 1) {
            phase("open", windows: ids.count, monitors: monitors.count)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + closeAt) {
            coordinator.close()
            Trace.log("overview bench close owner=Bench fixture")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + closeAt + 2) {
            phase("closed", windows: ids.count, monitors: monitors.count)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + closeAt + 6) {
            exit(0)
        }
        app.run()
        return 0
    }

    private static func phase(_ name: String, windows: Int, monitors: Int) {
        print("overview phase=\(name) footprint_bytes=\(footprint()) windows=\(windows) monitors=\(monitors)")
        fflush(stdout)
    }

    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}

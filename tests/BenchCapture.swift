import AppKit
import Foundation
import WmSelfTests

import WmCore
import WmDarwin
import WmKernel

// Drives the capture path on real windows, without the engine or the overlay. A child process,
// the fixture, shows panels at the floating level, which a tiler leaves alone, and repaints a
// small square of each at the frame interval; this process streams each one through
// CaptureManager into a slot-sized thumbnail. The fixture's own drawing is in its own footprint,
// so the numbers here are the capture path's. The footprint and the frame count print through
// the hold, so a change to the path reads as a paired before and after. The screen recording
// grant is needed: tools/launch-trusted.sh run wm-diagnostics --bench-capture ...
enum BenchCapture {
    private struct Settings {
        var windows = 12
        var hold = 10.0
        var native = (width: 1440, height: 900)
        var slot = (width: 640, height: 400)
        var activeMs = 33.0
        var idleMs = 1000.0
        var ticking = true
    }

    /// Repaints one small square per tick, light and dark by turns: enough for a frame from the
    /// window server, little enough that the panel's own drawing stays small.
    private final class TickingView: NSView {
        var tick = 0

        override func draw(_ dirtyRect: NSRect) {
            NSColor(calibratedWhite: CGFloat(tick % 2), alpha: 1).setFill()
            NSBezierPath.fill(dirtyRect)
        }
    }

    static func run(_ arguments: [String]) -> Int32 {
        var settings = Settings()
        var mode = "capture"
        var index = 0
        func size(_ text: String) -> (width: Int, height: Int)? {
            let parts = text.split(separator: "x")
            guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]),
                width > 0, height > 0
            else { return nil }
            return (width, height)
        }
        while index < arguments.count {
            let flag = arguments[index]
            let value = index + 1 < arguments.count ? arguments[index + 1] : ""
            switch flag {
            case "--bench-capture", "--bench-capture-fixture":
                mode = flag == "--bench-capture" ? "capture" : "fixture"
                settings.windows = Int(value) ?? settings.windows
                settings.hold = Double(arguments.count > index + 2 ? arguments[index + 2] : "") ?? settings.hold
                index += 3
            case "--native":
                settings.native = size(value) ?? settings.native
                index += 2
            case "--slot":
                settings.slot = size(value) ?? settings.slot
                index += 2
            case "--active-ms":
                settings.activeMs = Double(value) ?? settings.activeMs
                index += 2
            case "--idle-ms":
                settings.idleMs = Double(value) ?? settings.idleMs
                index += 2
            case "--static":
                settings.ticking = false
                index += 1
            default:
                index += 1
            }
        }
        guard settings.windows > 0, settings.windows <= 60, settings.hold > 0, settings.hold <= 300 else {
            FileHandle.standardError.write(
                Data("wm-diagnostics: --bench-capture takes a window count and a hold in seconds\n".utf8)
            )
            return 2
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard let screen = NSScreen.screens.first else {
            print("capture: no display")
            return 1
        }
        if mode == "fixture" {
            return fixture(settings, screen: screen)
        }
        guard DarwinPictures.authorized else {
            FileHandle.standardError.write(
                Data("wm-diagnostics: --bench-capture needs the screen recording grant; run it through tools/launch-trusted.sh\n".utf8)
            )
            return 1
        }
        return capture(settings)
    }

    private static func fixture(_ settings: Settings, screen: NSScreen) -> Int32 {
        let views = (0..<settings.windows).map { _ in
            TickingView(frame: NSRect(x: 0, y: 0, width: settings.native.width, height: settings.native.height))
        }
        let panels = views.map { view -> NSPanel in
            let panel = NSPanel(
                contentRect: NSRect(origin: screen.frame.origin, size: view.frame.size),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
            )
            panel.level = .floating
            panel.isOpaque = true
            panel.backgroundColor = .black
            panel.ignoresMouseEvents = true
            panel.hasShadow = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.contentView = view
            panel.orderFrontRegardless()
            return panel
        }
        if settings.ticking {
            Timer.scheduledTimer(withTimeInterval: settings.activeMs / 1000.0, repeats: true) { _ in
                for view in views {
                    view.tick += 1
                    view.setNeedsDisplay(NSRect(x: 0, y: 0, width: 64, height: 64))
                }
            }
        }
        FileHandle.standardError.write(
            Data("capture-fixture pid=\(ProcessInfo.processInfo.processIdentifier) windows=\(panels.count) argv=\(CommandLine.arguments)\n".utf8)
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + settings.hold) {
            for panel in panels { panel.orderOut(nil) }
            exit(0)
        }
        NSApplication.shared.run()
        return 0
    }

    private static func floatingWindows(ownerPID: pid_t) -> [WindowId] {
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard (window[kCGWindowOwnerPID as String] as? Int32) == ownerPID,
                (window[kCGWindowLayer as String] as? Int) == Int(NSWindow.Level.floating.rawValue),
                (window[kCGWindowIsOnscreen as String] as? Bool) == true,
                let number = window[kCGWindowNumber as String] as? Int
            else { return nil }
            return WindowId(number)
        }
    }

    private static func capture(_ settings: Settings) -> Int32 {
        var config = "capture config windows=\(settings.windows) native=\(settings.native.width)x\(settings.native.height)"
        config += " slot=\(settings.slot.width)x\(settings.slot.height) active_ms=\(Int(settings.activeMs))"
        config += " idle_ms=\(Int(settings.idleMs)) ticking=\(settings.ticking ? 1 : 0) hold_s=\(settings.hold)"
        print(config)

        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        var arguments = ["--bench-capture-fixture", "\(settings.windows)", String(settings.hold + 30)]
        arguments += ["--native", "\(settings.native.width)x\(settings.native.height)"]
        if !settings.ticking { arguments.append("--static") }
        child.arguments = arguments
        do {
            try child.run()
        } catch {
            print("capture: the fixture could not start: \(error)")
            return 1
        }
        let fixturePID = child.processIdentifier
        print("capture parent_pid=\(ProcessInfo.processInfo.processIdentifier) fixture_pid=\(fixturePID)")
        var ids: [WindowId] = []
        let deadline = Date().addingTimeInterval(15)
        while ids.count < settings.windows && Date() < deadline {
            ids = floatingWindows(ownerPID: fixturePID)
            if ids.count < settings.windows { Thread.sleep(forTimeInterval: 0.05) }
        }
        guard ids.count == settings.windows else {
            print("capture: the fixture showed \(ids.count) of \(settings.windows) windows")
            child.terminate()
            return 1
        }

        let pictures = DarwinPictures()
        let lock = NSLock()
        var frames = 0
        let counter = FrameCounter()
        counter.onFrame = { _ in
            lock.lock()
            frames += 1
            lock.unlock()
        }
        pictures.arrivals = counter
        var cards: [WindowId: PictureCard] = [:]
        for id in ids {
            cards[id] = PictureCard(
                slot: PictureSize(width: settings.slot.width, height: settings.slot.height),
                native: PictureSize(width: settings.native.width, height: settings.native.height))
        }

        func sample(_ name: String, since open: CFAbsoluteTime) {
            lock.lock()
            let count = frames
            lock.unlock()
            let millis = Int((CFAbsoluteTimeGetCurrent() - open) * 1000)
            print(
                "capture phase=\(name) t_ms=\(millis) footprint_bytes=\(Footprint.now()) frames=\(count)"
            )
            fflush(stdout)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            let open = CFAbsoluteTimeGetCurrent()
            sample("windows", since: open)
            pictures.want(PictureWant(cards: cards, order: ids, frameIntervalMs: settings.activeMs, stage: .open(seeds: [:])))
            var at = 0.25
            while at < settings.hold - 0.1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + at) {
                    sample("open", since: open)
                }
                at = at < 1 ? at + 0.25 : at + 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + settings.hold) {
                sample("open-end", since: open)
                let statuses = pictures.status()
                pictures.want(
                    PictureWant(cards: cards, order: ids, frameIntervalMs: settings.activeMs, stage: .closed))
                sample("closed", since: open)
                let delivered = statuses.reduce(0) { $0 + $1.frames }
                let firsts = statuses.compactMap(\.firstFrameMs)
                print(
                    "capture result windows=\(statuses.count) frames=\(delivered) "
                        + "first_frame_ms_min=\(firsts.map { Int($0) }.min() ?? -1) "
                        + "first_frame_ms_max=\(firsts.map { Int($0) }.max() ?? -1)"
                )
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    sample("closed+1s", since: open)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                    sample("closed+3s", since: open)
                    for status in statuses {
                        print("capture window id=\(status.id) frames=\(status.frames) first_ms=\(Int(status.firstFrameMs ?? -1))")
                    }
                    child.terminate()
                    fflush(stdout)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
                }
            }
        }
        NSApplication.shared.run()
        return 0
    }
}

/// Counts the frames the picture port says arrived.
private final class FrameCounter: PictureArrivals {
    var onFrame: ((WindowId) -> Void)?

    func pictureArrived(_ id: WindowId) {
        onFrame?(id)
    }

    func pictureRefused(_ id: WindowId) {}
}

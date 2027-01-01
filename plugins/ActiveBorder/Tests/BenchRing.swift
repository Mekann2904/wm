// A bench of the suite: its file sits under Tests/, so both builds link it into wm-diagnostics
// alone, and a build without ActiveBorder has neither the module nor the benches.
@testable import ActiveBorder
import AppKit
import QuartzCore
import WmCore
import WmSelfTests

import WmWidgets
// Shows the ring twice in one process: drawn the way ActiveBorderView drew it until 2026-12-09
// (a view's draw) and as the layer tree it builds now. `vmmap` on this process then sees the
// drawable of the first next to the second's none, and a window capture of each compares pixels.
// Each panel prints its window number, so a driver can capture it.
final class DrawnRingView: NSView {
    var border = Config.BorderConfig()
    var radius: Double = 10
    var glowColor = ""
    var glow: Double = 0
    var occluders: [Box] = []

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let ringRect = bounds.insetBy(dx: glow, dy: glow)
        guard !ringRect.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        for occluder in occluders {
            let covered = CGMutablePath()
            covered.addRect(bounds)
            covered.addRect(
                CGRect(x: occluder.x, y: occluder.y, width: occluder.width, height: occluder.height)
            )
            context.addPath(covered)
            context.clip(using: .evenOdd)
        }
        if glow > 0, let components = Config.rgbaHex(glowColor) {
            context.setShadow(
                offset: .zero,
                blur: glow,
                color: CGColor(
                    srgbRed: CGFloat(components.red),
                    green: CGFloat(components.green),
                    blue: CGFloat(components.blue),
                    alpha: CGFloat(components.alpha)
                )
            )
        }
        BorderDrawing.drawBorder(
            border, active: true, radius: radius + border.size, scale: 1, in: context, rect: ringRect
        )
    }
}

enum BenchRing {
    /// Renders both rings off screen to <dir>-drawn.png and <dir>-layers.png, with the glow the
    /// bitmap path leaves out.
    static func bitmap(_ arguments: [String], flag: Int, size: NSSize, border: Config.BorderConfig, glow: Double) -> Int32 {
        guard arguments.count > flag + 1 else { return 2 }
        let prefix = arguments[flag + 1]
        let width = Double(size.width)
        let height = Double(size.height)
        let drawn = DrawnRingView(frame: NSRect(origin: .zero, size: size))
        drawn.border = border
        drawn.radius = 10
        drawn.glowColor = ""
        drawn.glow = glow
        drawn.occluders = [Box(x: width * 2 / 3, y: 0, width: width / 3, height: height - 2 * glow)]
        let occluders = [
            Box(x: width * 2 / 3, y: 0, width: width / 3, height: height - 2 * glow)
        ]
        for tag in ["drawn", "layers"] {
            guard
                let rep = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                ),
                let context = NSGraphicsContext(bitmapImageRep: rep)
            else { return 1 }
            rep.size = size
            if tag == "layers" {
                ActiveBorder.Feature.paintRingLayers(
                    into: context.cgContext, bounds: NSRect(origin: .zero, size: size), border: border,
                    radius: 10, glowColor: "", glow: glow, occluders: occluders
                )
            } else {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                drawn.draw(drawn.bounds)
                NSGraphicsContext.restoreGraphicsState()
            }
            guard let data = rep.representation(using: .png, properties: [:]) else { return 1 }
            do {
                try data.write(to: URL(fileURLWithPath: "\(prefix)-\(tag).png"))
            } catch {
                return 1
            }
            print("ring bitmap tag=\(tag) file=\(prefix)-\(tag).png")
        }
        return 0
    }

    // Ring replay: the shipped poll gates against a synthetic drag, so the frame
    // age can be attributed to the notification cadence, the AX round trip, or the
    // display frame without a live drag.
    static func runReplay(_ arguments: [String]) -> Int32 {
        var options = RingReplay.Options()
        if arguments.contains("--refresh") {
            guard let value = flag(arguments, "--refresh").flatMap(Int.init), (1...1000).contains(value) else {
                FileHandle.standardError.write(Data("--refresh must be 1...1000 Hz\n".utf8))
                return 2
            }
            options.refresh = value
        }
        if let value = flag(arguments, "--notify-ms").flatMap(Double.init) { options.notifyMS = value }
        if let value = flag(arguments, "--notify-jitter").flatMap(Double.init) {
            options.notifyJitterMS = value
        }
        if let value = flag(arguments, "--ax-ms").flatMap(Double.init) { options.axMS = value }
        if let value = flag(arguments, "--ax-jitter").flatMap(Double.init) { options.axJitterMS = value }
        if arguments.contains("--seconds") {
            guard let value = flag(arguments, "--seconds").flatMap(Double.init), value > 0, value <= 3600 else {
                FileHandle.standardError.write(Data("--seconds must be positive and at most 3600\n".utf8))
                return 2
            }
            options.seconds = value
        }
        if let value = flag(arguments, "--seed").flatMap(UInt64.init) { options.seed = value }
        let result = RingReplay.run(options)
        print(
            String(
                format: "ring refresh=%d notify-ms=%.1f notify-jitter-ms=%.1f ax-ms=%.1f ax-jitter-ms=%.1f seconds=%.1f seed=%llu ticks=%d frames=%d age-p50=%.0fms age-p90=%.0fms age-p99=%.0fms age-max=%.0fms query-rate=%.3f stride-reject=%.3f placements=%d redraws=%d",
                options.refresh, options.notifyMS, options.notifyJitterMS, options.axMS,
                options.axJitterMS, options.seconds, options.seed, result.ticks,
                result.agesMS.count, result.percentileMS(50), result.percentileMS(90),
                result.percentileMS(99), result.maxMS, result.queryRate,
                result.strideRejectRate, result.placements, result.redraws
            )
        )
        return result.agesMS.isEmpty ? 1 : 0
    }

    private static func flag(_ arguments: [String], _ name: String) -> String? {
        guard let index = arguments.firstIndex(of: name), arguments.count > index + 1 else {
            return nil
        }
        return arguments[index + 1]
    }

    static func run(_ arguments: [String]) -> Int32 {
        if arguments.contains("--bench-ring") { return runReplay(arguments) }
        if arguments.contains("--bench-ring-edge") { return RingEdge.run(arguments) }
        if arguments.contains("--bench-ring-grow") { return RingGrow.run(arguments) }
        var hold = 10.0
        if let flag = arguments.firstIndex(of: "--bench-ring-layers"), arguments.count > flag + 1 {
            guard let value = Double(arguments[flag + 1]), value >= 2 else { return 2 }
            hold = min(value, 60)
        }
        guard let screen = NSScreen.main else { return 1 }
        let width = (screen.frame.width - 60) / 2
        let size = NSSize(width: floor(width), height: 540)
        let glow: Double = 14
        var border = Config.BorderConfig()
        border.activeAngle = 45

        // The panel is the target plus the glow on every side.
        let outer = NSSize(width: size.width + CGFloat(2 * glow), height: size.height + CGFloat(2 * glow))
        if let flag = arguments.firstIndex(of: "--bench-ring-layers-bitmap") {
            return bitmap(arguments, flag: flag, size: outer, border: border, glow: glow)
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let targetWidth = Double(size.width)
        let targetHeight = Double(size.height)
        let occluders = [
            Box(x: targetWidth * 2 / 3, y: 0, width: targetWidth / 3, height: targetHeight),
            Box(x: targetWidth / 2, y: targetHeight * 2 / 3, width: targetWidth / 3, height: targetHeight / 3),
        ]
        let drawn = DrawnRingView(frame: .zero)
        drawn.border = border
        drawn.radius = 10
        drawn.glowColor = "#7aa2f7aa"
        drawn.glow = glow
        drawn.occluders = occluders
        let drawnPanel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false
        )
        drawnPanel.isOpaque = false
        drawnPanel.backgroundColor = .clear
        drawnPanel.level = .floating
        drawnPanel.ignoresMouseEvents = true
        drawnPanel.hasShadow = false
        drawnPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        drawnPanel.contentView = drawn
        let panels: [(String, NSPanel)] = [
            ("drawn", drawnPanel),
            ("layers", ActiveBorder.Feature.ringLayersPanel(
                border: border, radius: 10, glowColor: "#7aa2f7aa", glow: glow, occluders: occluders
            )),
        ]
        for (index, (tag, panel)) in panels.enumerated() {
            let view = panel.contentView!
            let rect = NSRect(
                x: screen.frame.minX + 20 + CGFloat(index) * (size.width + 20),
                y: screen.frame.minY + 200,
                width: outer.width, height: outer.height
            )
            panel.setFrame(rect, display: false)
            panel.orderFrontRegardless()
            view.needsDisplay = true
            print("ring window tag=\(tag) wid=\(panel.windowNumber) x=\(Int(rect.minX)) y=\(Int(rect.minY)) w=\(Int(rect.width)) h=\(Int(rect.height))")
        }
        fflush(stdout)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            print("ring phase=shown footprint_bytes=\(Footprint.now()) pid=\(getpid())")
            fflush(stdout)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) {
            print("ring phase=end footprint_bytes=\(Footprint.now())")
            fflush(stdout)
            exit(0)
        }
        app.run()
        return 0
    }
}

/// The controller's own ring, around a window the bench shows flush with a screen's edge or
/// under a window that covers part of it, looked at through a screen capture. The expectation is
/// computed here and not by the plugin: the ring is the target grown by the border on every side
/// the screen has room for, and cut where a window above the target meets it. Needs the screen
/// recording grant, so it runs through `tools/launch-trusted.sh`.
enum RingEdge {
    static func exitStatus(failures: Int, checked: Int) -> Int32 {
        failures == 0 ? (checked == 0 ? 2 : 0) : 1
    }

    static let border = 3.0
    static let screensPath = "/usr/sbin/screencapture"

    struct Case {
        var name: String
        var target: Box
        var cover: Box?
        var afterMove: Box?
        var glow: Double = 0
    }

    static func appKit(_ box: Box, primaryMaxY: CGFloat) -> NSRect {
        NSRect(
            x: box.x, y: primaryMaxY - (box.y + box.height), width: box.width, height: box.height
        )
    }

    static func screenCG(_ screen: NSScreen, primaryMaxY: CGFloat) -> Box {
        Box(
            x: screen.frame.minX, y: primaryMaxY - screen.frame.maxY,
            width: screen.frame.width, height: screen.frame.height
        )
    }

    /// What the ring should be: the target grown by the border, kept to the screen holding the
    /// target except for the glow, which is off here.
    /// The panel the ring sits in: the ring grown by the glow, kept to the screen with only the
    /// glow allowed past its edge.
    static func expectedPanel(_ ring: Box, screens: [Box], glow: Double) -> Box {
        guard glow > 0, let screen = screens.first(where: { $0.overlaps(ring) }) else { return ring }
        let left = max(ring.x - glow, screen.x - glow)
        let top = max(ring.y - glow, screen.y - glow)
        let right = min(ring.x + ring.width + glow, screen.x + screen.width + glow)
        let bottom = min(ring.y + ring.height + glow, screen.y + screen.height + glow)
        return Box(x: left, y: top, width: right - left, height: bottom - top)
    }

    static func expectedRing(_ target: Box, screens: [Box]) -> Box {
        let ring = Box(
            x: target.x - border, y: target.y - border,
            width: target.width + 2 * border, height: target.height + 2 * border
        )
        guard let screen = screens.first(where: { $0.overlaps(target) }) else { return ring }
        let left = max(ring.x, screen.x), top = max(ring.y, screen.y)
        let right = min(ring.x + ring.width, screen.x + screen.width)
        let bottom = min(ring.y + ring.height, screen.y + screen.height)
        return Box(x: left, y: top, width: right - left, height: bottom - top)
    }

    final class Window: NSPanel {
        convenience init(_ box: Box, primaryMaxY: CGFloat, color: NSColor) {
            self.init(
                contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                defer: false
            )
            isOpaque = true
            backgroundColor = color
            // Above every normal window, so whatever is frontmost on the machine does not cover
            // the bench; below the ring's floating level, so the ring is cut by the cover.
            level = NSWindow.Level(rawValue: 1)
            ignoresMouseEvents = true
            hasShadow = false
            collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            setFrame(RingEdge.appKit(box, primaryMaxY: primaryMaxY), display: false)
        }

        func place(_ box: Box, primaryMaxY: CGFloat) {
            setFrame(RingEdge.appKit(box, primaryMaxY: primaryMaxY), display: false)
        }
    }

    /// The process that owns the frontmost window at a point, read from the window list. A bench
    /// window on another space is not in this list, so the check also says the bench cannot run.
    static func owner(at point: Point) -> Int? {
        guard
            let raw = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
            ) as? [[String: Any]]
        else { return nil }
        for entry in raw {
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer < 1000,
                let b = entry[kCGWindowBounds as String] as? [String: Any],
                let x = b["X"] as? Double, let y = b["Y"] as? Double,
                let w = b["Width"] as? Double, let h = b["Height"] as? Double
            else { continue }
            if Box(x: x, y: y, width: w, height: h).contains(point) {
                return entry[kCGWindowOwnerPID as String] as? Int
            }
        }
        return nil
    }

    struct Capture {
        var pixels: [UInt8]
        var width: Int
        var height: Int
        var scale: Double
        var origin: CGPoint
    }

    static func capture(_ rect: CGRect, to file: URL) -> Capture? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: screensPath)
        task.arguments = [
            "-x", "-R", String(format: "%.0f,%.0f,%.0f,%.0f", rect.minX, rect.minY, rect.width, rect.height),
            file.path,
        ]
        guard (try? task.run()) != nil else { return nil }
        task.waitUntilExit()
        guard task.terminationStatus == 0, let src = CGImageSourceCreateWithURL(file as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(src, 0, nil)
        else { return nil }
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(
                data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        return Capture(pixels: pixels, width: w, height: h, scale: Double(w) / rect.width, origin: rect.origin)
    }

    /// A ring colour's distance from the line between the gradient's two ends.
    static func residual(_ r: Double, _ g: Double, _ b: Double) -> Double {
        let c1 = (122.0, 162.0, 247.0), c2 = (187.0, 154.0, 247.0)
        let dx = c2.0 - c1.0, dy = c2.1 - c1.1, dz = c2.2 - c1.2
        let len2 = dx * dx + dy * dy + dz * dz
        let t = max(0, min(1, ((r - c1.0) * dx + (g - c1.1) * dy + (b - c1.2) * dz) / len2))
        let ex = c1.0 + t * dx - r, ey = c1.1 + t * dy - g, ez = c1.2 + t * dz - b
        return (ex * ex + ey * ey + ez * ez).squareRoot()
    }

    /// The points of the ring's four straight sides a point inside `cover` is left out of. Each
    /// side is its middle line, away from the corners.
    static func probes(_ ring: Box, cover: Box?) -> [(side: String, point: Point, covered: Bool)] {
        let skip = 21.0
        var points: [(String, Point)] = []
        var x = ring.x + skip
        while x <= ring.x + ring.width - skip {
            points.append(("top", Point(x: x, y: ring.y + 1.5)))
            points.append(("bottom", Point(x: x, y: ring.y + ring.height - 1.5)))
            x += 1
        }
        var y = ring.y + skip
        while y <= ring.y + ring.height - skip {
            points.append(("left", Point(x: ring.x + 1.5, y: y)))
            points.append(("right", Point(x: ring.x + ring.width - 1.5, y: y)))
            y += 1
        }
        return points.map { side, point in
            (side, point, cover.map { box in box.contains(point) } ?? false)
        }
    }

    static func run(_ arguments: [String]) -> Int32 {
        guard let screen = NSScreen.screens.first else { return 1 }
        let primaryMaxY = screen.frame.maxY
        let screens = NSScreen.screens.map { screenCG($0, primaryMaxY: primaryMaxY) }
        let main = screens[0]
        let scratch = NSTemporaryDirectory() + "mac-overflow-ring-edge-\(getpid()).png"
        let free = Box(x: 1000, y: 600, width: 400, height: 300)
        var cases = [
            Case(name: "free", target: free, cover: nil, afterMove: nil),
            Case(
                name: "main top-left", target: Box(x: main.x, y: main.y, width: 400, height: 300),
                cover: nil, afterMove: nil
            ),
            Case(
                name: "main bottom-right",
                target: Box(x: main.x + main.width - 400, y: main.y + main.height - 300, width: 400, height: 300),
                cover: nil, afterMove: nil
            ),
        ]
        if screens.count > 1 {
            let other = screens[1]
            cases.append(
                Case(
                    name: "second top-left",
                    target: Box(x: other.x, y: other.y, width: 400, height: 300), cover: nil, afterMove: nil
                ))
        }
        cases.append(
            Case(
                name: "glow at the top-left", target: Box(x: main.x, y: main.y, width: 400, height: 300),
                cover: nil, afterMove: nil, glow: 10
            ))
        cases.append(
            Case(
                name: "glow in a corner", target: Box(x: main.x + main.width - 400, y: main.y + main.height - 300, width: 400, height: 300),
                cover: nil, afterMove: nil, glow: 10
            ))
        cases.append(
            Case(
                name: "covered", target: free, cover: Box(x: 1250, y: 650, width: 300, height: 200),
                afterMove: Box(x: 900, y: 700, width: 400, height: 300)
            ))

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let target = Window(cases[0].target, primaryMaxY: primaryMaxY, color: NSColor(white: 0.12, alpha: 1))
        let cover = Window(
            Box(x: 0, y: 0, width: 10, height: 10), primaryMaxY: primaryMaxY, color: NSColor(white: 0.3, alpha: 1)
        )
        target.orderFrontRegardless()
        let fixture = ActiveBorder.Feature.RingFixture(
            window: UInt64(target.windowNumber), frame: cases[0].target, glow: cases[0].glow
        )
        fixture.start()

        var failures = 0
        var skipped = 0
        var checked = 0
        var index = 0

        func look(_ name: String, target targetBox: Box, cover coverBox: Box?, glow: Double) {
            // A window of another space keeps the bench's window off this space: nothing to see.
            let middle = Point(x: targetBox.x + targetBox.width / 2, y: targetBox.y + targetBox.height / 2)
            if owner(at: middle) != Int(getpid()) {
                print("ring-edge case=\(name) skipped=the bench's window is not on the visible space")
                fflush(stdout)
                skipped += 1
                return
            }
            let expected = expectedRing(targetBox, screens: screens)
            let wanted = expectedPanel(expected, screens: screens, glow: glow)
            let area: Box
            if let coverBox {
                let left = min(targetBox.x, coverBox.x), top = min(targetBox.y, coverBox.y)
                let right = max(targetBox.x + targetBox.width, coverBox.x + coverBox.width)
                let bottom = max(targetBox.y + targetBox.height, coverBox.y + coverBox.height)
                area = Box(x: left, y: top, width: right - left, height: bottom - top)
            } else {
                area = targetBox
            }
            let rect = CGRect(
                x: area.x - 8, y: area.y - 8, width: area.width + 16, height: area.height + 16
            )
            // screencapture drops what lies outside the screens, so the image starts where the
            // screen holding the ring does. Probes outside the image are skipped.
            func overlapArea(_ box: CGRect) -> Double {
                let shared = box.intersection(rect)
                return shared.isNull ? 0 : Double(shared.width * shared.height)
            }
            let onScreen = screens.max { overlapArea(CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height))
                < overlapArea(CGRect(x: $1.x, y: $1.y, width: $1.width, height: $1.height)) }
            var visible = rect
            if let onScreen {
                visible = rect.intersection(
                    CGRect(x: onScreen.x, y: onScreen.y, width: onScreen.width, height: onScreen.height)
                )
            }
            guard let cap = capture(visible, to: URL(fileURLWithPath: scratch)) else {
                print("ring-edge case=\(name) error=capture")
                failures += 1
                return
            }

            var lit: [String: (expected: Int, lit: Int, coveredLit: Int)] = [:]
            for probe in probes(expected, cover: coverBox) {
                var s = lit[probe.side] ?? (0, 0, 0)
                let px = Int((probe.point.x - cap.origin.x) * cap.scale)
                let py = Int((probe.point.y - cap.origin.y) * cap.scale)
                guard px >= 0, py >= 0, px < cap.width, py < cap.height else { continue }
                let o = (py * cap.width + px) * 4
                let isLit = residual(Double(cap.pixels[o]), Double(cap.pixels[o + 1]), Double(cap.pixels[o + 2])) < 45
                if probe.covered {
                    if isLit { s.2 += 1 }
                } else {
                    s.0 += 1
                    if isLit { s.1 += 1 }
                }
                lit[probe.side] = s
            }
            let panel = fixture.panelFrame().map { box in
                Box(
                    x: box.minX, y: primaryMaxY - (box.minY + box.height), width: box.width, height: box.height
                )
            }
            let sides = ["top", "left", "right", "bottom"].map { side -> String in
                guard let s = lit[side] else { return "\(side)=none" }
                return "\(side)=\(s.1)/\(s.expected)" + (s.coveredLit > 0 ? " over-cover=\(s.coveredLit)" : "")
            }.joined(separator: " ")
            var ok = true
            for (_, s) in lit {
                if s.expected > 0, Double(s.expected - s.lit) / Double(s.expected) > 0.03 { ok = false }
                if s.coveredLit > 0, Double(s.coveredLit) / Double(s.expected + s.coveredLit) > 0.03 { ok = false }
            }
            if let panel, abs(panel.x - wanted.x) > 0.6 || abs(panel.y - wanted.y) > 0.6
                || abs(panel.width - wanted.width) > 0.6 || abs(panel.height - wanted.height) > 0.6
            {
                ok = false
            }
            if panel == nil { ok = false }
            checked += 1
            if !ok { failures += 1 }
            let shown = panel.map { box -> String in
                "\(Int(box.x)),\(Int(box.y)),\(Int(box.width)),\(Int(box.height))"
            } ?? "none"
            let verdict = ok ? "PASS" : "FAIL"
            print(
                "ring-edge case=\(name) target=\(Int(targetBox.x)),\(Int(targetBox.y)),\(Int(targetBox.width)),\(Int(targetBox.height)) panel=\(shown) ring=\(Int(expected.x)),\(Int(expected.y)),\(Int(expected.width)),\(Int(expected.height)) panel-wanted=\(Int(wanted.x)),\(Int(wanted.y)),\(Int(wanted.width)),\(Int(wanted.height)) \(sides) result=\(verdict)"
            )
            fflush(stdout)
        }

        func step() {
            guard index < cases.count else {
                fixture.stop()
                try? FileManager.default.removeItem(atPath: scratch)
                print("ring-edge summary failed=\(failures) skipped=\(skipped)")
                fflush(stdout)
                exit(exitStatus(failures: failures, checked: checked))
            }
            let c = cases[index]
            fixture.setGlow(c.glow)
            if let coverBox = c.cover {
                cover.place(coverBox, primaryMaxY: primaryMaxY)
                target.place(c.target, primaryMaxY: primaryMaxY)
            } else {
                target.place(c.target, primaryMaxY: primaryMaxY)
                cover.orderOut(nil)
            }
            target.orderFront(nil)
            if c.cover != nil { cover.orderFrontRegardless() }
            fixture.move(c.target)
            // A window newly above the target is read by the stacking refresh, once a second.
            DispatchQueue.main.asyncAfter(deadline: .now() + (c.cover == nil ? 0.6 : 1.4)) {
                look(c.name, target: c.target, cover: c.cover, glow: c.glow)
                if let after = c.afterMove {
                    target.place(after, primaryMaxY: primaryMaxY)
                    fixture.move(after)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        look("moved, just after", target: after, cover: nil, glow: c.glow)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                            look("moved, cut again", target: after, cover: c.cover, glow: c.glow)
                            index += 1
                            step()
                        }
                    }
                    return
                } else {
                    index += 1
                    step()
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { step() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            print("ring-edge error=timeout")
            exit(3)
        }
        app.run()
        return 0
    }
}


/// What happens to the ring when the window it wraps changes size: the panel is resized and the
/// view redraws, so Core Animation may animate the band's path from the old one to the new one,
/// which on screen is a ring that grows around the window. Reads the model and presented paths of
/// both layers for 400 ms after the resize, and the panel's frame.
enum RingGrow {
    static func run(_ arguments: [String]) -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        guard let screen = NSScreen.screens.first else { return 1 }
        let primaryMaxY = screen.frame.maxY
        let start = Box(x: 900, y: 600, width: 400, height: 300)
        let grown = Box(x: 900, y: 600, width: 900, height: 300)
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false
        )
        panel.isOpaque = true
        panel.backgroundColor = NSColor(white: 0.12, alpha: 1)
        panel.level = NSWindow.Level(rawValue: 1)
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.setFrame(
            NSRect(x: start.x, y: primaryMaxY - (start.y + start.height), width: start.width, height: start.height),
            display: false
        )
        panel.orderFrontRegardless()
        let fixture = ActiveBorder.Feature.RingFixture(window: UInt64(panel.windowNumber), frame: start)
        fixture.start()

        var samples = 0
        var resizedAt = 0
        var animated = 0
        var lastSize = ""
        func report(_ tag: String) {
            samples += 1
            let stateList = fixture.layerStates()
            let states = stateList
                .map { "\($0.layer)[model=\($0.model) shown=\($0.shown) anim=\($0.animations.joined(separator: ","))]" }
                .joined(separator: " ")
            let frame = fixture.panelFrame().map { "\(Int($0.width))x\(Int($0.height))" } ?? "none"
            if tag == "before" { resizedAt = samples }
            if tag == "frame", samples > resizedAt, stateList.contains(where: { !$0.animations.isEmpty }) {
                animated += 1
            }
            if tag == "frame" { lastSize = frame }
            if ProcessInfo.processInfo.environment["RING_GROW_VERBOSE"] != nil {
                print("ring-grow \(tag) t=\(samples) panel=\(frame) \(states)")
            }
            fflush(stdout)
        }

        var tick = 0
        Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { timer in
            tick += 1
            if tick == 60 {
                panel.setFrame(
                    NSRect(
                        x: grown.x, y: primaryMaxY - (grown.y + grown.height),
                        width: grown.width, height: grown.height
                    ),
                    display: false
                )
                fixture.move(grown)
                report("before")
            }
            if tick > 60, tick <= 84 { report("frame") }
            if tick == 90 {
                timer.invalidate()
                fixture.stop()
                let ok = animated == 0 && lastSize == "906x306"
                print(
                    "ring-grow resize_at=\(resizedAt) frames=\(samples) panel=\(lastSize) animated_frames=\(animated) result=\(ok ? "PASS" : "FAIL")"
                )
                fflush(stdout)
                exit(ok ? 0 : 1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { exit(3) }
        app.run()
        return 0
    }
}

import AppKit
import QuartzCore
import ActiveBorder
import WmCore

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
        OverviewAppearance.drawBorder(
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

    static func run(_ arguments: [String]) -> Int32 {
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
            print("ring phase=shown footprint_bytes=\(BenchOverview.footprint()) pid=\(getpid())")
            fflush(stdout)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + hold) {
            print("ring phase=end footprint_bytes=\(BenchOverview.footprint())")
            fflush(stdout)
            exit(0)
        }
        app.run()
        return 0
    }
}

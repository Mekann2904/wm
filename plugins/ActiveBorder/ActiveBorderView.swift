import AppKit
import Foundation
import WmCore

final class ActiveBorderView: NSView {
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
            border,
            active: true,
            radius: radius + border.size,
            scale: 1,
            in: context,
            rect: ringRect
        )
    }
}

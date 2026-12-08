import AppKit
import CoreGraphics
import Foundation

public enum OverviewAppearance {
    static func contentReadyToPresent(
        wanted: Set<WindowId>,
        ready: Set<WindowId>,
        timedOut: Bool
    ) -> Bool {
        timedOut || wanted.isSubset(of: ready)
    }

    /// The windows whose first thumbnails hold the overview back: the presented
    /// monitor's active workspace, or every wanted window when there is none.
    /// A card whose image request was refused cannot hold the reveal back: its stream may
    /// still fill it after the reveal, or never come, as for a window on another Space.
    static func revealGateWanted(
        all wanted: Set<WindowId>,
        activeWorkspace: Set<WindowId>?,
        imageRefused: Set<WindowId> = []
    ) -> Set<WindowId> {
        let gate = activeWorkspace.map { wanted.intersection($0) } ?? wanted
        return gate.subtracting(imageRefused)
    }

    static func backdropOpacity(progress _: Double) -> Double {
        1
    }

    static let drawsWorkspaceChrome = false

    // A border of size 0 is no border; any other size keeps 2 px so a shrunken preview stays ringed.
    static func borderWidth(size: Double, scale: Double) -> CGFloat {
        CGFloat(size == 0 ? 0 : max(2, (size * scale).rounded()))
    }

    static func cornerRadius(radius: Double, scale: Double) -> CGFloat {
        CGFloat(max(0, radius * scale))
    }

    static func color(_ hex: String) -> NSColor? {
        Config.rgbaHex(hex).map {
            NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha)
        }
    }

    public static func drawBorder(
        _ border: Config.BorderConfig,
        active: Bool,
        radius: Double,
        scale: Double,
        in context: CGContext,
        rect: CGRect
    ) {
        let width = borderWidth(size: border.size, scale: scale)
        guard width > 0, rect.width > width, rect.height > width else { return }
        let inner = rect.insetBy(dx: width, dy: width)
        guard !inner.isEmpty else { return }

        let outerRadius = cornerRadius(radius: radius, scale: scale)
        context.saveGState()
        context.addPath(
            CGPath(
                roundedRect: rect,
                cornerWidth: outerRadius,
                cornerHeight: outerRadius,
                transform: nil
            )
        )
        let innerRadius = max(0, outerRadius - width)
        context.addPath(
            CGPath(
                roundedRect: inner,
                cornerWidth: innerRadius,
                cornerHeight: innerRadius,
                transform: nil
            )
        )
        context.clip(using: .evenOdd)
        if active, let first = color(border.activeColor) {
            let second = color(border.activeColorSecondary) ?? first
            let angle = border.activeAngle * .pi / 180
            let dx = CGFloat(cos(angle))
            let dy = CGFloat(sin(angle))
            let reach = rect.width / 2 * abs(dx) + rect.height / 2 * abs(dy)
            let colors = [first.cgColor, second.cgColor] as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors,
                locations: [0, 1]
            ) {
                context.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: rect.midX - reach * dx, y: rect.midY - reach * dy),
                    end: CGPoint(x: rect.midX + reach * dx, y: rect.midY + reach * dy),
                    options: []
                )
            }
        } else {
            context.setFillColor((color(border.inactiveColor) ?? .black).cgColor)
            context.fill(rect)
        }
        context.restoreGState()
    }

    /// Fills the backdrop dark, then centres `image` on the backing grid, aspect-filling `bounds`
    /// (the longer axis is cropped, never letterboxed).
    static func drawBackdrop(
        _ image: CGImage?,
        in bounds: CGRect,
        backingScale: CGFloat,
        progress: Double,
        context: CGContext
    ) {
        context.setFillColor(
            NSColor.black.withAlphaComponent(
                CGFloat(backdropOpacity(progress: progress))
            ).cgColor
        )
        context.fill(bounds)
        guard let image, image.width > 0, image.height > 0, bounds.width > 0, bounds.height > 0
        else { return }
        let source = CGSize(width: image.width, height: image.height)
        let scale = max(bounds.width / source.width, bounds.height / source.height)
        let size = CGSize(width: source.width * scale, height: source.height * scale)
        let backing = max(backingScale, 1)
        let originX = ((bounds.midX - size.width / 2) * backing).rounded() / backing
        let originY = ((bounds.midY - size.height / 2) * backing).rounded() / backing
        context.saveGState()
        context.translateBy(x: originX, y: originY + size.height)
        context.scaleBy(x: 1, y: -1)
        context.setBlendMode(.copy)
        context.interpolationQuality = backdropInterpolation(scale: scale, backingScale: backing)
        context.draw(image, in: CGRect(origin: .zero, size: size))
        context.restoreGState()
    }

    /// Nearest-neighbour only when one picture pixel is one backing pixel; anything else resamples.
    static func backdropInterpolation(scale: CGFloat, backingScale: CGFloat) -> CGInterpolationQuality {
        scale == 1 / max(backingScale, 1) ? .none : .high
    }
}

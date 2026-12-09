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

    public static func color(_ hex: String) -> NSColor? {
        Config.rgbaHex(hex).map {
            NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha)
        }
    }

    /// The band a border paints around a rect: the path the even-odd rule leaves between the
    /// outer and the inner edge, and the axis the active gradient runs along. A drawing and a
    /// layer tree both read it, so the two cannot drift apart.
    public struct BorderBand: Equatable {
        public var outer: CGRect
        public var inner: CGRect
        public var outerRadius: CGFloat
        public var innerRadius: CGFloat
        public var start: CGPoint
        public var end: CGPoint

        /// Nil for a border of size 0, or a rect too small to hold it.
        public static func of(
            _ border: Config.BorderConfig,
            radius: Double,
            scale: Double,
            rect: CGRect
        ) -> BorderBand? {
            let width = borderWidth(size: border.size, scale: scale)
            guard width > 0, rect.width > width, rect.height > width else { return nil }
            let inner = rect.insetBy(dx: width, dy: width)
            guard !inner.isEmpty else { return nil }

            let outerRadius = cornerRadius(radius: radius, scale: scale)
            let angle = border.activeAngle * .pi / 180
            let dx = CGFloat(cos(angle))
            let dy = CGFloat(sin(angle))
            let reach = rect.width / 2 * abs(dx) + rect.height / 2 * abs(dy)
            return BorderBand(
                outer: rect,
                inner: inner,
                outerRadius: outerRadius,
                innerRadius: max(0, outerRadius - width),
                start: CGPoint(x: rect.midX - reach * dx, y: rect.midY - reach * dy),
                end: CGPoint(x: rect.midX + reach * dx, y: rect.midY + reach * dy)
            )
        }

        /// The gradient's two ends in the unit coordinates of a layer that covers `bounds`. A
        /// layer blends along the axis in unit space and a non-square layer stretches that space,
        /// so the ends are the centre plus the axis scaled by the bounds' sides, not the pixel
        /// ends divided by them: at any pixel both describe the same point of the blend.
        public func gradientEnds(in bounds: CGRect) -> (start: CGPoint, end: CGPoint) {
            let axis = CGPoint(x: end.x - start.x, y: end.y - start.y)
            let reach = hypot(axis.x, axis.y) / 2
            guard reach > 0 else { return (CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.5, y: 0.5)) }
            let dx = axis.x / (2 * reach)
            let dy = axis.y / (2 * reach)
            let scaled = CGPoint(x: bounds.width * dx, y: bounds.height * dy)
            let length = scaled.x * scaled.x + scaled.y * scaled.y
            let centre = CGPoint(
                x: ((start.x + end.x) / 2 - bounds.minX) / bounds.width,
                y: ((start.y + end.y) / 2 - bounds.minY) / bounds.height
            )
            return (
                CGPoint(x: centre.x - reach * scaled.x / length, y: centre.y - reach * scaled.y / length),
                CGPoint(x: centre.x + reach * scaled.x / length, y: centre.y + reach * scaled.y / length)
            )
        }

        /// The outer edge and the hole inside it.
        public func path() -> CGPath {
            let path = CGMutablePath()
            path.addRoundedRect(in: outer, cornerWidth: outerRadius, cornerHeight: outerRadius)
            path.addRoundedRect(in: inner, cornerWidth: innerRadius, cornerHeight: innerRadius)
            return path
        }
    }

    /// The colours a gradient from one colour to another shows at `count` evenly spaced points,
    /// the way Core Graphics blends the two in a drawing. A layer blends in linear light, so one
    /// that must look like the drawing lists these as its stops instead of the two ends.
    public static func gradientStops(
        from first: NSColor,
        to second: NSColor,
        count: Int
    ) -> [(color: CGColor, location: CGFloat)] {
        guard count > 1 else { return [(first.cgColor, 0)] }
        func parts(_ color: NSColor) -> [CGFloat] {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1
            (color.usingColorSpace(.sRGB) ?? color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
            return [red, green, blue, alpha]
        }
        let from = parts(first)
        let to = parts(second)
        return (0..<count).map { index in
            let t = CGFloat(index) / CGFloat(count - 1)
            let channel = { (c: Int) in from[c] + (to[c] - from[c]) * t }
            return (
                CGColor(
                    srgbRed: Double(channel(0)), green: Double(channel(1)), blue: Double(channel(2)),
                    alpha: Double(channel(3))
                ),
                t
            )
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
        guard let band = BorderBand.of(border, radius: radius, scale: scale, rect: rect) else {
            return
        }

        context.saveGState()
        context.addPath(band.path())
        context.clip(using: .evenOdd)
        if active, let first = color(border.activeColor) {
            let second = color(border.activeColorSecondary) ?? first
            let colors = [first.cgColor, second.cgColor] as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors,
                locations: [0, 1]
            ) {
                context.drawLinearGradient(gradient, start: band.start, end: band.end, options: [])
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

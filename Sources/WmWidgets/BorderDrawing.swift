import AppKit
import CoreGraphics
import Foundation

import WmCore
/// The border a panel draws around a preview: its width and corner radius at a scale, the band
/// it paints around a rect, and the gradient or flat colour it fills the band with. The
/// overview's cards and the wallpaper chooser draw with it.
public enum BorderDrawing {
    /// A border of size 0 is no border; any other size keeps 2 px so a shrunken preview stays ringed.
    public static func borderWidth(size: Double, scale: Double) -> CGFloat {
        CGFloat(size == 0 ? 0 : max(2, (size * scale).rounded()))
    }

    public static func cornerRadius(radius: Double, scale: Double) -> CGFloat {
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

            // Core Graphics folds a rounded rect whose corner passes half a side over itself;
            // the ring of a window narrower than its corner diameter is a capsule. (Dec 18)
            let outerRadius = min(
                cornerRadius(radius: radius, scale: scale), min(rect.width, rect.height) / 2)
            let angle = border.activeAngle * .pi / 180
            let dx = CGFloat(cos(angle))
            let dy = CGFloat(sin(angle))
            let reach = rect.width / 2 * abs(dx) + rect.height / 2 * abs(dy)
            return BorderBand(
                outer: rect,
                inner: inner,
                outerRadius: outerRadius,
                innerRadius: min(max(0, outerRadius - width), min(inner.width, inner.height) / 2),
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

    private static let deviceRGB = CGColorSpaceCreateDeviceRGB()
    private static let cacheLock = UnfairLock()
    private static var cachedGradientKey: (String, String)?
    private static var cachedGradient: CGGradient?
    private static var cachedInactiveKey: String?
    private static var cachedInactiveColor: CGColor?

    private static func activeGradient(firstHex: String, secondHex: String) -> CGGradient? {
        cacheLock.lock()
        if let key = cachedGradientKey, key.0 == firstHex, key.1 == secondHex, let gradient = cachedGradient {
            cacheLock.unlock()
            return gradient
        }
        cacheLock.unlock()
        guard let first = color(firstHex) else { return nil }
        let second = color(secondHex) ?? first
        let colors = [first.cgColor, second.cgColor] as CFArray
        guard let gradient = CGGradient(
            colorsSpace: deviceRGB,
            colors: colors,
            locations: [0, 1]
        ) else { return nil }
        cacheLock.lock()
        cachedGradientKey = (firstHex, secondHex)
        cachedGradient = gradient
        cacheLock.unlock()
        return gradient
    }

    private static func inactiveCGColor(_ hex: String) -> CGColor {
        cacheLock.lock()
        if cachedInactiveKey == hex, let cached = cachedInactiveColor {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()
        let resolved = (color(hex) ?? .black).cgColor
        cacheLock.lock()
        cachedInactiveKey = hex
        cachedInactiveColor = resolved
        cacheLock.unlock()
        return resolved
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

        if active, let gradient = activeGradient(
            firstHex: border.activeColor, secondHex: border.activeColorSecondary
        ) {
            context.saveGState()
            context.addPath(band.path())
            context.clip(using: .evenOdd)
            let pad: CGFloat = 1
            let holeMinX = ceil(band.inner.minX + band.innerRadius) + pad
            let holeMaxX = floor(band.inner.maxX - band.innerRadius) - pad
            let holeMinY = ceil(band.inner.minY + band.innerRadius) + pad
            let holeMaxY = floor(band.inner.maxY - band.innerRadius) - pad
            if holeMaxX > holeMinX && holeMaxY > holeMinY {
                let outerMinX = rect.minX - pad
                let outerMaxX = rect.maxX + pad
                let outerMinY = rect.minY - pad
                let outerMaxY = rect.maxY + pad
                let fullW = outerMaxX - outerMinX
                let midH = holeMaxY - holeMinY
                let strips = (
                    CGRect(x: outerMinX, y: outerMinY, width: fullW, height: holeMinY - outerMinY),
                    CGRect(x: outerMinX, y: holeMaxY, width: fullW, height: outerMaxY - holeMaxY),
                    CGRect(x: outerMinX, y: holeMinY, width: holeMinX - outerMinX, height: midH),
                    CGRect(x: holeMaxX, y: holeMinY, width: outerMaxX - holeMaxX, height: midH)
                )
                context.saveGState()
                context.clip(to: strips.0)
                context.drawLinearGradient(gradient, start: band.start, end: band.end, options: [])
                context.restoreGState()
                context.saveGState()
                context.clip(to: strips.1)
                context.drawLinearGradient(gradient, start: band.start, end: band.end, options: [])
                context.restoreGState()
                context.saveGState()
                context.clip(to: strips.2)
                context.drawLinearGradient(gradient, start: band.start, end: band.end, options: [])
                context.restoreGState()
                context.saveGState()
                context.clip(to: strips.3)
                context.drawLinearGradient(gradient, start: band.start, end: band.end, options: [])
                context.restoreGState()
            } else {
                context.drawLinearGradient(gradient, start: band.start, end: band.end, options: [])
            }
            context.restoreGState()
        } else {
            context.setFillColor(inactiveCGColor(border.inactiveColor))
            context.addPath(band.path())
            context.fillPath(using: .evenOdd)
        }
    }


}

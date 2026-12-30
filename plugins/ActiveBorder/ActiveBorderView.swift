import AppKit
import Foundation
import QuartzCore
import WmCore

import WmWidgets
/// The ring as a layer tree: a gradient masked to the band between the window's edge and its
/// inner edge, masked again once per window that covers it. Core Animation composites those
/// without a bitmap. A view that drew the same gradient got a drawable of the window's size in
/// 16-bit floats for as long as the ring showed (33 MB around a 1920x2176 window); this gets none.
final class ActiveBorderView: NSView {
    var border = Config.BorderConfig()
    var radius: Double = 10
    var glowColor = ""
    var glow: Double = 0
    /// Where the windows above the target cover the ring, in view coordinates.
    var occluders: [Box] = []

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    let fill = CAGradientLayer()
    let band = CAShapeLayer()
    #if DEBUG
    /// How many times the gradient and the glow were built (a suite reads it).
    private(set) var styleBuilds = 0
    #endif
    /// The colours the gradient was built from and the glow it was given; a layout builds them
    /// again only when they changed (Dec 18: a drag laid the ring out for every frame).
    private struct Colors: Equatable {
        let active: String
        let secondary: String
    }
    private struct Glow: Equatable {
        let radius: Double
        let color: String
    }
    private static let whiteCGColor = CGColor(gray: 1, alpha: 1)
    private var gradientFor: Colors?
    private var glowFor: Glow?
    private var lastOccluderState: (bounds: CGRect, occluders: [Box])?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        fill.mask = band
        layer?.addSublayer(fill)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func updateLayer() {
        layOut()
    }

    /// Drops occluder mask sublayers while the ring is hidden so offscreen mask chains do not stay
    /// resident across long hidden periods (e.g. fullscreen apps or overview).
    func releaseTransientMasks() {
        band.mask = nil
        lastOccluderState = nil
        occluders.removeAll(keepingCapacity: false)
    }

    /// How many masks the band is under, from the cover layers; 0 when no window covers the ring.
    var maskDepth: Int {
        var depth = 0
        var layer: CALayer? = band.mask
        while let next = layer {
            depth += 1
            layer = next.mask
        }
        return depth
    }

    /// Paints the ring into a bitmap context, for checks that run without a window. Core
    /// Animation's bitmap rendering leaves the glow out.
    func render(into context: CGContext) {
        layOut()
        fill.render(in: context)
    }

    private func layOut() {
        // Every property here is set from the window's current frame, so Core Animation's default
        // 0.25 s animations have nothing to say: a resized panel animated the band's bounds and the
        // gradient's ends, which on screen is a ring that grows around the window frame by frame.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard
            let ring = BorderDrawing.BorderBand.of(
                border,
                radius: radius + border.size,
                scale: 1,
                rect: bounds.insetBy(dx: glow, dy: glow)
            )
        else {
            fill.isHidden = true
            return
        }
        // A mask is placed in the space of the layer it masks, so every layer here starts
        // where the view does and every path is in view coordinates.
        fill.isHidden = false
        fill.frame = bounds
        band.frame = bounds
        band.path = ring.path()
        band.fillRule = .evenOdd
        band.fillColor = Self.whiteCGColor

        applyStyle()
        (fill.startPoint, fill.endPoint) = ring.gradientEnds(in: bounds)

        // One mask per occluder, each inside the one before. Every mask is the whole view minus
        // its window, and masks compose by intersection, so overlapping windows still leave the
        // ring cut once where either covers it.
        // A mask left from the last layout would stay in force: an empty occluder list must clear
        // the chain, not leave the band masked by a window that moved or closed.
        let occludersUnchanged = lastOccluderState.map {
            $0.bounds == bounds && $0.occluders == occluders
        } ?? false
        if !occludersUnchanged {
            lastOccluderState = (bounds, occluders)
            band.mask = nil
            var inner: CAShapeLayer = band
            for occluder in occluders {
                let cover = CAShapeLayer()
                let covered = CGMutablePath()
                covered.addRect(bounds)
                covered.addRect(
                    CGRect(x: occluder.x, y: occluder.y, width: occluder.width, height: occluder.height)
                )
                cover.frame = bounds
                cover.path = covered
                cover.fillRule = .evenOdd
                cover.fillColor = Self.whiteCGColor
                inner.mask = cover
                inner = cover
            }
        }

        applyGlow()
    }

    private func applyStyle() {
        let colors = Colors(active: border.activeColor, secondary: border.activeColorSecondary)
        guard colors != gradientFor else { return }
        gradientFor = colors
        #if DEBUG
        styleBuilds += 1
        #endif
        if let first = BorderDrawing.color(border.activeColor) {
            let second = BorderDrawing.color(border.activeColorSecondary) ?? first
            let stops = BorderDrawing.gradientStops(from: first, to: second, count: 9)
            fill.colors = stops.map { $0.color }
            fill.locations = stops.map { NSNumber(value: Double($0.location)) }
        }
    }

    private func applyGlow() {
        let wanted = Glow(radius: glow, color: glowColor)
        guard wanted != glowFor else { return }
        glowFor = wanted
        #if DEBUG
        styleBuilds += 1
        #endif
        if glow > 0, let components = Config.rgbaHex(glowColor) {
            fill.shadowColor = CGColor(
                srgbRed: CGFloat(components.red),
                green: CGFloat(components.green),
                blue: CGFloat(components.blue),
                alpha: 1
            )
            fill.shadowOpacity = Float(components.alpha)
            fill.shadowRadius = CGFloat(glow)
            fill.shadowOffset = .zero
        } else {
            fill.shadowOpacity = 0
        }
    }
}

import AppKit
import QuartzCore
import WmCore

final class PanEdgeSlide {
    let landings: [RevealRequest]
    private let viewport: Box
    private let window: NSWindow
    private let reference: TransitionEntry?
    private var layers: [WindowId: CALayer] = [:]
    private var sampledAt = -Double.infinity
    private var referenceX: Double?

    init(
        viewport: Box, snapshots: [(TransitionEntry, CGImage)], landings: [RevealRequest],
        reference: TransitionEntry?
    ) {
        self.viewport = viewport
        self.landings = landings
        self.reference = reference
        let bounds = NSRect(
            x: viewport.x,
            y: (NSScreen.screens.first?.frame.maxY ?? 0) - viewport.y - viewport.height,
            width: viewport.width, height: viewport.height
        )
        window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.level = .floating
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = NSView(frame: NSRect(origin: .zero, size: bounds.size))
        view.wantsLayer = true
        let root = CALayer()
        root.masksToBounds = true
        view.layer = root
        window.contentView = view
        for (entry, image) in snapshots {
            let layer = CALayer()
            layer.contents = image
            layer.frame = Self.localFrame(entry.from, in: viewport)
            root.addSublayer(layer)
            layers[entry.id] = layer
        }
    }

    func show() {
        window.orderFrontRegardless()
        window.contentView?.displayIfNeeded()
        CATransaction.flush()
    }
    func hide() { window.orderOut(nil) }

    func handOff(then: @escaping () -> Void) {
        for landing in landings { draw(landing.id, at: landing.target) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 3.0 / 60.0
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            window.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            self?.hide()
            then()
        }
    }

    func follow(_ entry: TransitionEntry, at planned: Box) {
        guard let reference else { return draw(entry.id, at: planned) }
        let now = CACurrentMediaTime()
        if now - sampledAt >= 1.0 / 120.0 {
            sampledAt = now
            let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(reference.id))
            let row = (windows as? [[String: Any]])?.first
            if let bounds = row?[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) {
                referenceX = Double(frame.minX)
            }
        }
        let visible = referenceX.map { Self.following(planned, target: entry.to, referenceX: $0, reference: reference) }
        draw(entry.id, at: visible ?? planned)
    }

    static func following(_ box: Box, target: Box, referenceX: Double, reference: TransitionEntry) -> Box {
        let x = min(max(referenceX, min(reference.from.x, reference.to.x)), max(reference.from.x, reference.to.x))
        return Box(x: target.x + x - reference.to.x, y: box.y, width: box.width, height: box.height)
    }

    private func draw(_ id: WindowId, at box: Box) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layers[id]?.frame = Self.localFrame(box, in: viewport)
        CATransaction.commit()
    }

    static func localFrame(_ box: Box, in viewport: Box) -> CGRect {
        CGRect(x: box.x - viewport.x, y: viewport.y + viewport.height - box.y - box.height,
               width: box.width, height: box.height)
    }
}

import AppKit
import QuartzCore
import WmCore

final class PanEdgeSlide {
    let landings: [RevealRequest]
    private let viewport: Box
    private let window: NSWindow
    private var layers: [WindowId: CALayer] = [:]

    init(viewport: Box, snapshots: [(TransitionEntry, CGImage)], landings: [RevealRequest]) {
        self.viewport = viewport
        self.landings = landings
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
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 3.0 / 60.0
            context.timingFunction = CAMediaTimingFunction(name: .linear)
            window.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            self?.hide()
            then()
        }
    }

    func draw(_ id: WindowId, at box: Box) {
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

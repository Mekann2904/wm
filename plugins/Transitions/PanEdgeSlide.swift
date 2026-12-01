import AppKit
import QuartzCore
import WmCore

final class PanEdgeSlide {
    let landings: [RevealRequest]
    private let window: NSWindow
    private let strip = CALayer()

    static func travel(of steps: [PanSlidePlan.Step]) -> Double? {
        let sliding = steps.filter { if case .sliding = $0.edge { return true }; return false }
        guard let first = sliding.first else { return nil }
        let dx = first.to.x - first.from.x
        guard abs(dx) >= 1, sliding.allSatisfy({ step in
            abs(step.to.x - step.from.x - dx) <= 1 && step.to.y == step.from.y
                && step.to.width == step.from.width && step.to.height == step.from.height
        }) else { return nil }
        return dx
    }

    static func sceneEntries(_ steps: [PanSlidePlan.Step], travel: Double) -> [TransitionEntry] {
        steps.map { step in
            let from: Box
            if case .entering = step.edge {
                from = Box(x: step.to.x - travel, y: step.to.y, width: step.to.width, height: step.to.height)
            } else {
                from = step.from
            }
            let to = Box(x: from.x + travel, y: from.y, width: from.width, height: from.height)
            return TransitionEntry(id: step.id, from: from, to: to)
        }
    }

    init(
        viewport: Box, screen: Box, wallpaper: CGImage,
        snapshots: [(TransitionEntry, CGImage)], landings: [RevealRequest]
    ) {
        self.landings = landings
        let bounds = NSRect(
            x: viewport.x,
            y: (NSScreen.screens.first?.frame.maxY ?? 0) - viewport.y - viewport.height,
            width: viewport.width, height: viewport.height
        )
        window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = true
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
        let backdrop = CALayer()
        backdrop.contents = wallpaper
        backdrop.frame = Self.localFrame(screen, in: viewport)
        root.addSublayer(backdrop)
        strip.frame = view.bounds
        root.addSublayer(strip)
        for (entry, image) in snapshots {
            let layer = CALayer()
            layer.contents = image
            layer.frame = Self.localFrame(entry.from, in: viewport)
            strip.addSublayer(layer)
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

    func draw(offset: Double) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.setAffineTransform(CGAffineTransform(translationX: offset, y: 0))
        CATransaction.commit()
    }

    static func localFrame(_ box: Box, in viewport: Box) -> CGRect {
        CGRect(x: box.x - viewport.x, y: viewport.y + viewport.height - box.y - box.height,
               width: box.width, height: box.height)
    }
}

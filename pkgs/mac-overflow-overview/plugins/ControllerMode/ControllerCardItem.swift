import AppKit
import OverflowKit

final class ControllerCardItem: NSView, BarItem {
    static let cardHeight: CGFloat = 58
    static let cardInset: CGFloat = 16

    var onExtentChanged: (() -> Void)?
    var onToggle: (() -> Void)?
    var onShown: (() -> Void)?
    var onHidden: (() -> Void)?

    var mode: ControllerModeViewState = .checking {
        didSet {
            guard mode != oldValue else { return }
            needsDisplay = true
        }
    }

    var extent: CGFloat { Self.cardHeight }

    private var cardFrame: NSRect {
        NSRect(x: Self.cardInset, y: 0, width: bounds.width - Self.cardInset * 2, height: Self.cardHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let controllerFrame = cardFrame
        let controllerCard = NSBezierPath(roundedRect: controllerFrame, xRadius: 8, yRadius: 8)
        let modeIsSteam = mode == .steam
        NSColor.white.withAlphaComponent(modeIsSteam ? 0.12 : 0.06).setFill()
        controllerCard.fill()
        NSColor.white.withAlphaComponent(mode == .unavailable ? 0.2 : 0.5).setStroke()
        controllerCard.lineWidth = 1
        controllerCard.stroke()
        let controllerTitleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(mode == .unavailable ? 0.58 : 0.95),
        ]
        let controllerDetailAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.58),
        ]
        (mode.title as NSString).draw(
            at: NSPoint(x: controllerFrame.minX + 14, y: controllerFrame.maxY - 25),
            withAttributes: controllerTitleAttributes
        )
        (mode.detail as NSString).draw(
            at: NSPoint(x: controllerFrame.minX + 14, y: controllerFrame.minY + 11),
            withAttributes: controllerDetailAttributes
        )
    }

    func press(_ button: BarPress, at point: NSPoint) {
        guard button == .left, cardFrame.contains(point) else { return }
        onToggle?()
    }

    func shown() {
        onShown?()
    }

    func hidden() {
        onHidden?()
    }
}

import AppKit
import Foundation

final class DropIndicator {
    private var panel: NSPanel?

    func show(box: Box) {
        guard let primaryMaxY = NSScreen.screens.first?.frame.maxY else { return }
        let appKitFrame = NSRect(
            x: box.x,
            y: primaryMaxY - (box.y + box.height),
            width: box.width,
            height: box.height
        )
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(appKitFrame, display: false)
        if !panel.isVisible { panel.orderFrontRegardless() }
        panel.contentView?.needsDisplay = true
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = DropIndicatorView(frame: .zero)
        return panel
    }
}

private final class DropIndicatorView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let inset = bounds.insetBy(dx: 1, dy: 1)
        guard !inset.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor)
        context.fill(inset)
        context.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor)
        context.setLineWidth(2)
        context.stroke(inset)
    }
}

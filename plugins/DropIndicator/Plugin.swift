import AppKit
import Foundation
import WmCore

/// When the kernel's drop reports become feedback: a started feature outlines the slot a
/// report names and hides on a report without one; a stopped feature shows nothing.
struct DropFeedbackPolicy {
    private(set) var started = false

    mutating func start() { started = true }

    mutating func stop() { started = false }

    /// The slot to outline for `target`; nil hides.
    func slot(for target: DropTarget?) -> Box? {
        guard started, let target else { return nil }
        return target.slot
    }
}

/// The outline: one floating panel, made on first use, at a slot given in the engine's
/// screen coordinates.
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
        let wasVisible = panel.isVisible
        let sizeChanged = panel.frame.size != appKitFrame.size
        if panel.frame != appKitFrame {
            panel.setFrame(appKitFrame, display: false)
        }
        if !wasVisible { panel.orderFrontRegardless() }
        if !wasVisible || sizeChanged {
            panel.contentView?.needsDisplay = true
        }
    }

    func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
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
        panel.colorSpace = .sRGB
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = DropIndicatorView(frame: .zero)
        return panel
    }
}

/// Layer-only outline view so showing a large drop slot allocates no CPU bitmap backing store.
private final class DropIndicatorView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func updateLayer() {
        guard let layer else { return }
        layer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor
        layer.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
        layer.borderWidth = 2
    }
}

/// The outline where a dragged window will land.
public final class Feature: WmPlugin {
    private let indicator = DropIndicator()
    private let host: any PluginHost
    private var policy = DropFeedbackPolicy()

    public init(context: PluginContext) {
        host = context.host
    }

    public func start() {
        guard !policy.started else { return }
        policy.start()
        host.observeDropTargets { [weak self] target in self?.report(target) }
    }

    public func stop() {
        policy.stop()
        indicator.hide()
    }

    private func report(_ target: DropTarget?) {
        if let slot = policy.slot(for: target) {
            indicator.show(box: slot)
        } else {
            indicator.hide()
        }
    }
}

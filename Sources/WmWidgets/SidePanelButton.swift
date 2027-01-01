import AppKit
import Foundation

import WmCore
public enum SidePanelEdge {
    case left
    case right
}

public final class SidePanelButtonController {
    private var panel: NSPanel?
    private var screenObserver: NSObjectProtocol?
    private var lastVisible = false
    private var monitor: MonitorInfo?
    private var edge: SidePanelEdge = .right
    private var pillWidth: Double = 8
    private var hitWidth: Double = 8

    public init() {}

    /// The points of one trackpad step, about one wheel detent.
    package static let scrollStepPoints: Double = 40

    /// The steps a scroll event turns into: a wheel keeps one step per detent, while a trackpad
    /// gesture arrives as many small deltas and is accumulated to one step per 40 pt, so a swipe
    /// is one step, not one per event. The momentum run after a gesture turns nothing. The sign
    /// follows the view's: scrolling content up moves to the next slot.
    package static func scrollSteps(
        deltaY: Double, precise: Bool, phase: NSEvent.Phase, momentumPhase: NSEvent.Phase,
        accumulator: inout Double
    ) -> Int {
        guard deltaY.isFinite else { return 0 }
        if !precise, phase.isEmpty {
            return deltaY < -0.5 ? 1 : (deltaY > 0.5 ? -1 : 0)
        }
        guard momentumPhase.isEmpty else { return 0 }
        if phase.contains(.began) || accumulator == 0 || (accumulator < 0) != (deltaY < 0) {
            accumulator = 0
        }
        accumulator += deltaY
        var steps = 0
        while abs(accumulator) >= scrollStepPoints {
            steps += accumulator > 0 ? -1 : 1
            accumulator += accumulator > 0 ? -scrollStepPoints : scrollStepPoints
        }
        if phase.contains(.ended) || phase.contains(.cancelled) { accumulator = 0 }
        return steps
    }

    var onToggle: (() -> Void)?
    var onScroll: ((Int) -> Void)?

    public var hitFrame: NSRect? { panel?.frame }

    public func start(
        onToggle: @escaping () -> Void,
        onScroll: ((Int) -> Void)? = nil,
        edge: SidePanelEdge = .right
    ) {
        self.onToggle = onToggle
        self.onScroll = onScroll
        self.edge = edge
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applyFrame()
        }
    }

    public func stop() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        screenObserver = nil
        panel?.orderOut(nil)
    }

    public func refresh(
        visible: Bool,
        monitors: [MonitorInfo],
        innerGap: Double,
        outerGap: Double
    ) {
        self.monitor = monitors.first
        self.pillWidth = SidePanelButtonController.pillWidth(innerGap: innerGap)
        self.hitWidth = SidePanelButtonController.hitWidth(
            pillWidth: self.pillWidth,
            outerGap: outerGap
        )
        lastVisible = visible
        guard visible else {
            panel?.orderOut(nil)
            return
        }
        if panel == nil { panel = makePanel() }
        applyFrame()
        panelPaint()
        if panel?.isVisible != true { panel?.orderFrontRegardless() }
    }

    package static func stripHeight(workAreaHeight: Double) -> Double {
        max(workAreaHeight - 24, 120)
    }

    package static func pillWidth(innerGap: Double) -> Double {
        max(innerGap, 1)
    }

    package static func hitWidth(pillWidth: Double, outerGap: Double) -> Double {
        min(max(pillWidth, outerGap), 20)
    }

    private func applyFrame() {
        guard lastVisible, let monitor else { return }
        guard let primaryMaxY = NSScreen.screens.first?.frame.maxY else { return }
        let width = hitWidth
        let height = SidePanelButtonController.stripHeight(workAreaHeight: monitor.workArea.height)
        let workArea = monitor.workArea
        let x: CGFloat
        switch edge {
        case .right:
            x = workArea.x + workArea.width - width
        case .left:
            x = workArea.x
        }
        let rect = NSRect(
            x: x,
            y: primaryMaxY - (workArea.y + workArea.height) + (workArea.height - height) / 2,
            width: width,
            height: height
        )
        panel?.setFrame(rect, display: false)
    }

    private func panelPaint() {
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
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.colorSpace = .sRGB
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = SidePanelButtonView(frame: .zero)
        view.onToggle = { [weak self] in self?.onToggle?() }
        view.onScroll = { [weak self] delta in self?.onScroll?(delta) }
        panel.contentView = view
        return panel
    }
}

private final class SidePanelButtonView: NSView {
    private static let hitSurfaceColor = NSColor.black.withAlphaComponent(0.01).cgColor
    var onToggle: (() -> Void)?
    var onScroll: ((Int) -> Void)?

    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func updateLayer() {
        layer?.backgroundColor = Self.hitSurfaceColor
    }

    override func mouseDown(with event: NSEvent) {
        onToggle?()
    }

    private var scrollAccumulator: Double = 0

    override func scrollWheel(with event: NSEvent) {
        let steps = SidePanelButtonController.scrollSteps(
            deltaY: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
            phase: event.phase, momentumPhase: event.momentumPhase, accumulator: &scrollAccumulator
        )
        guard steps != 0 else { return }
        onScroll?(steps)
    }

}

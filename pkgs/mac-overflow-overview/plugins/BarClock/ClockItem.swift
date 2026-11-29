import AppKit
import Foundation
import OverflowKit

final class ClockItem: NSView, BarItem {
    var onExtentChanged: (() -> Void)?

    var label: String? {
        didSet {
            guard label != oldValue else { return }
            let previous = frame
            onExtentChanged?()
            let region = ClockGeometry.dirtyRect(previous: previous, current: frame, bounds: superview?.bounds ?? frame)
            superview?.setNeedsDisplay(region)
            needsDisplay = true
        }
    }

    var extent: CGFloat {
        label.map { ClockGeometry.slotWidth(textWidth: Self.textWidth(of: $0)) } ?? 0
    }

    private var notchDepth: Double = 0

    static func textWidth(of label: String) -> CGFloat {
        (label as NSString).size(withAttributes: textAttributes).width
    }

    private static var textAttributes: [NSAttributedString.Key: Any] {
        [
            .font: ClockStyle.statusFont(),
            .foregroundColor: ClockStyle.textColor(alpha: ClockStyle.textAlpha),
        ]
    }

    func refresh() {
        label = ClockFormat.clock(Date())
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateNotchDepth()
    }

    private func updateNotchDepth() {
        guard let screen = window?.screen else {
            notchDepth = 0
            return
        }
        let inset = Double(screen.safeAreaInsets.top)
        let deepest = NSScreen.screens.map { Double($0.safeAreaInsets.top) }.max() ?? 0
        notchDepth = ClockGeometry.isNotchedScreen(topInset: inset, deepestScreenTopInset: deepest) ? inset : 0
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let label else { return }
        let attributes = Self.textAttributes
        let size = (label as NSString).size(withAttributes: attributes)
        let topInset = ClockGeometry.textTopInset(
            barHeight: Double(bounds.height),
            textHeight: Double(ceil(size.height)),
            notchDepth: notchDepth
        )
        let usableHeight = bounds.height - CGFloat(topInset)
        (label as NSString).draw(
            at: NSPoint(
                x: bounds.midX - size.width / 2,
                y: usableHeight / 2 - size.height / 2
            ),
            withAttributes: attributes
        )
    }
}

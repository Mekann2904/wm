import AppKit
import Foundation
import WmCore

final class ClockItem: NSView, BarItem {
    var onExtentChanged: (() -> Void)?

    private var cachedExtent: CGFloat = 0
    private var cachedSize: NSSize = .zero

    var label: String? {
        didSet {
            guard label != oldValue else { return }
            let previousExtent = cachedExtent
            let newSize: NSSize
            let newExtent: CGFloat
            if let label {
                newSize = (label as NSString).size(withAttributes: Self.textAttributes)
                newExtent = ClockGeometry.slotWidth(textWidth: newSize.width)
            } else {
                newSize = .zero
                newExtent = 0
            }
            cachedSize = newSize
            cachedExtent = newExtent
            if newExtent != previousExtent {
                let previous = frame
                onExtentChanged?()
                let region = ClockGeometry.dirtyRect(previous: previous, current: frame, bounds: superview?.bounds ?? frame)
                superview?.setNeedsDisplay(region)
            }
            needsDisplay = true
        }
    }

    var extent: CGFloat {
        cachedExtent
    }

    private var notchDepth: Double = 0

    static func textWidth(of label: String) -> CGFloat {
        (label as NSString).size(withAttributes: textAttributes).width
    }

    private static let textAttributes: [NSAttributedString.Key: Any] = [
        .font: ClockStyle.statusFont(),
        .foregroundColor: ClockStyle.textColor(alpha: ClockStyle.textAlpha),
    ]

    func refresh(now: Date = Date()) {
        label = ClockFormat.clock(now)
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
        let size = cachedSize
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

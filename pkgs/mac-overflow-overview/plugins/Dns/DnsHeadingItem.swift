import AppKit
import OverflowKit

final class DnsHeadingItem: NSView, BarItem {
    static let title = "DNS"
    private static let iconWidth: CGFloat = 22
    private static let textOrigin: CGFloat = 30

    var onExtentChanged: (() -> Void)?

    private static let titleAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 17, weight: .semibold),
        .foregroundColor: NSColor.white,
    ]

    var extent: CGFloat {
        Self.textOrigin + (Self.title as NSString).size(withAttributes: Self.titleAttributes).width
    }

    override func draw(_ dirtyRect: NSRect) {
        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 19, weight: .medium)
            .applying(NSImage.SymbolConfiguration(hierarchicalColor: .white))
        if let icon = NSImage(systemSymbolName: "network", accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfig) {
            icon.draw(in: NSRect(x: 0, y: 11, width: Self.iconWidth, height: Self.iconWidth))
        }
        (Self.title as NSString).draw(
            at: NSPoint(x: Self.textOrigin, y: 12),
            withAttributes: Self.titleAttributes
        )
    }
}

import AppKit
import OverflowKit

final class DnsSectionItem: NSView, BarItem {
    static let cardHeight: CGFloat = 48
    static let cardGap: CGFloat = 10
    static let cardInset: CGFloat = 16

    var onExtentChanged: (() -> Void)?
    var onSelected: ((DnsProvider) -> Void)?
    var onShown: (() -> Void)?

    var selection: DnsSelection = .pending {
        didSet {
            guard selection != oldValue else { return }
            needsDisplay = true
        }
    }

    var latency: [DnsProvider: Int?] = [:] {
        didSet {
            guard latency != oldValue else { return }
            needsDisplay = true
        }
    }

    var extent: CGFloat {
        let count = DnsProvider.allCases.count
        return CGFloat(count) * Self.cardHeight + CGFloat(max(count - 1, 0)) * Self.cardGap
    }

    private func cardFrame(at index: Int) -> NSRect {
        NSRect(
            x: Self.cardInset,
            y: bounds.height - Self.cardHeight - CGFloat(index) * (Self.cardHeight + Self.cardGap),
            width: bounds.width - Self.cardInset * 2,
            height: Self.cardHeight
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        let dimmed = selection == .pending
        for (index, provider) in DnsProvider.allCases.enumerated() {
            let frame = cardFrame(at: index)
            let active = selection == .provider(provider)
            let card = NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8)
            NSColor.white.withAlphaComponent((active ? 0.12 : 0.06) * (dimmed ? 0.5 : 1)).setFill()
            card.fill()
            NSColor.white.withAlphaComponent((active ? 0.85 : 0.30) * (dimmed ? 0.5 : 1)).setStroke()
            card.lineWidth = 1
            card.stroke()
            let cardTitleAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: NSColor.white.withAlphaComponent((active ? 1 : 0.85) * (dimmed ? 0.5 : 1)),
            ]
            let iconFrame = NSRect(x: frame.minX + 14, y: frame.midY - 9, width: 18, height: 18)
            switch provider {
            case .cloudflare:
                DnsAssets.cloudflareIcon?.draw(in: iconFrame)
            case .google:
                DnsAssets.googleIcon?.draw(in: iconFrame)
            case .dhcp:
                let routerConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
                    .applying(NSImage.SymbolConfiguration(hierarchicalColor: .white))
                NSImage(systemSymbolName: "wifi.router", accessibilityDescription: nil)?
                    .withSymbolConfiguration(routerConfig)?
                    .draw(in: iconFrame)
            }
            (provider.rawValue as NSString).draw(
                at: NSPoint(x: frame.minX + 40, y: frame.midY - 8),
                withAttributes: cardTitleAttributes
            )
            let latencyText: String
            if let sample = latency[provider] {
                latencyText = sample.map { "\($0) ms" } ?? "—"
            } else {
                latencyText = "…"
            }
            let latencyAttributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.7 * (dimmed ? 0.5 : 1)),
            ]
            let latencySize = (latencyText as NSString).size(withAttributes: latencyAttributes)
            (latencyText as NSString).draw(
                at: NSPoint(
                    x: frame.maxX - 16 - latencySize.width,
                    y: frame.midY - latencySize.height / 2
                ),
                withAttributes: latencyAttributes
            )
        }
    }

    func press(_ button: BarPress, at point: NSPoint) {
        guard button == .left else { return }
        for (index, provider) in DnsProvider.allCases.enumerated() where cardFrame(at: index).contains(point) {
            onSelected?(provider)
        }
    }

    func shown() {
        onShown?()
    }
}

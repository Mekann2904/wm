import AppKit

final class AgentCardsItem: NSView, BarItem {
    static let cardWidth: CGFloat = 178
    static let cardHeight: CGFloat = 46
    static let cardGap: CGFloat = 8

    var onExtentChanged: (() -> Void)?
    var onPress: ((Int, BarPress) -> Void)?

    var sessions: [CodingAgentSession] = [] {
        didSet {
            if Self.visibleCount(sessions) != Self.visibleCount(oldValue) {
                onExtentChanged?()
            }
            needsDisplay = true
        }
    }

    private static func visibleCount(_ sessions: [CodingAgentSession]) -> Int {
        sessions.filter(CodingAgentDetection.isCardVisible).count
    }

    private var visibleCards: [(offset: Int, element: CodingAgentSession)] {
        sessions.enumerated().filter { CodingAgentDetection.isCardVisible($0.element) }
    }

    var extent: CGFloat {
        let count = Self.visibleCount(sessions)
        return CGFloat(count) * Self.cardWidth + CGFloat(max(count - 1, 0)) * Self.cardGap
    }

    var cardFrames: [AgentCardFrame] {
        visibleCards.enumerated().map { position, card in
            AgentCardFrame(sessionIndex: card.offset, frame: cardFrame(at: position))
        }
    }

    private func cardFrame(at position: Int) -> NSRect {
        NSRect(
            x: CGFloat(position) * (Self.cardWidth + Self.cardGap),
            y: (bounds.height - Self.cardHeight) / 2,
            width: Self.cardWidth,
            height: Self.cardHeight
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        let edgeInset: CGFloat = 9
        let iconWidth: CGFloat = 24
        let iconHeight: CGFloat = 22
        let textGap: CGFloat = 7
        let verticalPad: CGFloat = 8
        let pillInnerPad: CGFloat = 4
        let pillHeight: CGFloat = 14

        let titleFont = BarStyle.agentTitleFont()
        let detailFont = BarStyle.agentDetailFont()
        let titleTopInset = verticalPad + titleFont.ascender
        let detailBottomInset = verticalPad - detailFont.descender
        let pillCenterInset = detailBottomInset + (detailFont.ascender + detailFont.descender) / 2

        for (position, card) in visibleCards.enumerated() {
            let session = card.element
            let frame = cardFrame(at: position)
            let textX = frame.minX + edgeInset + iconWidth + textGap
            let cardPath = NSBezierPath(roundedRect: frame, xRadius: 2, yRadius: 2)
            NSColor.white.withAlphaComponent(0.88).setStroke()
            cardPath.lineWidth = 1
            cardPath.stroke()

            let iconFrame = NSRect(
                x: frame.minX + edgeInset,
                y: frame.midY - iconHeight / 2,
                width: iconWidth,
                height: iconHeight
            )
            let embeddedIcon = session.kind == .pi ? BarAssets.piIcon : BarAssets.codexIcon
            if let icon = embeddedIcon {
                NSColor.white.set()
                icon.draw(in: iconFrame)
            } else {
                let symbolConfig = NSImage.SymbolConfiguration(pointSize: 19, weight: .semibold)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [.white, .white]))
                if let icon = NSImage(systemSymbolName: "sparkles", accessibilityDescription: session.kind.rawValue)?
                    .withSymbolConfiguration(symbolConfig) {
                    icon.draw(in: iconFrame)
                }
            }

            let title = session.kind == .pi ? "Pi Agent" : "Codex Agent"
            let titleAttributes: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: NSColor.white,
            ]
            (title as NSString).draw(
                at: NSPoint(x: textX, y: frame.maxY - titleTopInset),
                withAttributes: titleAttributes
            )

            let detail = session.label
            let detailAttributes: [NSAttributedString.Key: Any] = [
                .font: detailFont,
                .foregroundColor: NSColor.white.withAlphaComponent(0.72),
            ]
            (detail as NSString).draw(
                at: NSPoint(x: textX, y: frame.minY + detailBottomInset),
                withAttributes: detailAttributes
            )

            let status = CodingAgentDetection.statusPillText(for: session.state)
            let statusAttributes: [NSAttributedString.Key: Any] = [
                .font: BarStyle.agentStatusFont(),
                .foregroundColor: NSColor.white.withAlphaComponent(1),
            ]
            let statusSize = (status as NSString).size(withAttributes: statusAttributes)
            let statusFrame = NSRect(
                x: frame.maxX - edgeInset - statusSize.width - pillInnerPad * 2,
                y: frame.minY + pillCenterInset - pillHeight / 2,
                width: statusSize.width + pillInnerPad * 2,
                height: pillHeight
            )
            let statusPill = NSBezierPath(roundedRect: statusFrame, xRadius: pillHeight / 2, yRadius: pillHeight / 2)
            NSColor.white.withAlphaComponent(0.18).setFill()
            statusPill.fill()
            (status as NSString).draw(
                at: NSPoint(x: statusFrame.midX - statusSize.width / 2, y: statusFrame.midY - statusSize.height / 2),
                withAttributes: statusAttributes
            )
        }
    }

    func press(_ button: BarPress, at point: NSPoint) {
        for (position, card) in visibleCards.enumerated() where cardFrame(at: position).contains(point) {
            onPress?(card.offset, button)
        }
    }
}

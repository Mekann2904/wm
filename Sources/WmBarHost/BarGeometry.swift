import AppKit
import Foundation
import WmCore

package enum BarGeometry {
    package static let titleHeight: CGFloat = 44

    package static func estimateNotchWidth(
        screenWidth: Double,
        menuBarBandWindows: [(x: Double, width: Double)]
    ) -> Double {
        let center = screenWidth / 2
        let centered = menuBarBandWindows.filter { window in
            let midX = window.x + window.width / 2
            return abs(midX - center) <= window.width / 2 + 260 && window.width < 500
        }
        if !centered.isEmpty {
            let sorted = centered.sorted { $0.x < $1.x }
            var widestInteriorGap: Double = 0
            var rightEdge = sorted[0].x + sorted[0].width
            for window in sorted.dropFirst() {
                widestInteriorGap = max(widestInteriorGap, window.x - rightEdge)
                rightEdge = max(rightEdge, window.x + window.width)
            }
            if widestInteriorGap >= 140, widestInteriorGap <= 520 {
                return widestInteriorGap
            }
        }
        return max(205.0 * screenWidth / 1512.0, 150)
    }

    package static func popupWidth(screenWidth: Double, notchWidth: Double, columns: Int) -> Double {
        min(notchWidth * 1.5 * Double(columns), screenWidth)
    }

    package static func popupColumnWidth(totalWidth: CGFloat, columns: Int) -> CGFloat {
        (totalWidth / CGFloat(columns)).rounded(.down)
    }

    package static func popupHeight(bodyExtent: CGFloat, sectionExtents: [CGFloat], titleHeight: CGFloat) -> CGFloat {
        if bodyExtent > 0 {
            return titleHeight + bodyExtent
        }
        let shown = sectionExtents.filter { $0 > 0 }
        guard !shown.isEmpty else { return titleHeight }
        return titleHeight + 14 + shown.reduce(0, +) + 14 * CGFloat(shown.count - 1) + 16
    }

    package static func popupColumns(bodyExtent: CGFloat, sectionExtents: [CGFloat], titleHeight: CGFloat) -> Int {
        let titleBottom = popupHeight(
            bodyExtent: bodyExtent,
            sectionExtents: sectionExtents,
            titleHeight: titleHeight
        ) - titleHeight
        let sectionColumn = sectionTops(extents: sectionExtents, titleBottom: titleBottom).contains { $0 != nil }
        return (bodyExtent > 0 ? 1 : 0) + (sectionColumn ? 1 : 0)
    }

    package static func centerFrame(extent: CGFloat, bounds: NSRect) -> NSRect {
        NSRect(x: bounds.midX - extent / 2, y: 0, width: extent, height: bounds.height)
    }

    package static func leadingFrames(
        extents: [CGFloat],
        centerMinX: CGFloat?,
        notchLeftEdge: Double?,
        bounds: NSRect
    ) -> [NSRect?] {
        let gap: CGFloat = 8
        let right = min(centerMinX ?? bounds.midX, notchLeftEdge.map { CGFloat($0) } ?? .infinity) - gap
        let shown = extents.filter { $0 > 0 }
        let width = shown.reduce(0, +) + CGFloat(max(shown.count - 1, 0)) * gap
        var x = max(right - width, gap)
        return extents.map { extent in
            guard extent > 0 else { return nil }
            defer { x += extent + gap }
            return NSRect(x: x, y: 0, width: extent, height: bounds.height)
        }
    }

    package static func headingFrames(
        extents: [CGFloat],
        leftColumnWidth: CGFloat,
        titleBottom: CGFloat,
        sideColumn: Bool
    ) -> [NSRect?] {
        guard sideColumn else { return extents.map { _ in nil } }
        let gap: CGFloat = 24
        var x = leftColumnWidth + 20
        return extents.map { extent in
            guard extent > 0 else { return nil }
            defer { x += extent + gap }
            return NSRect(x: x, y: titleBottom, width: extent, height: Self.titleHeight)
        }
    }

    private static func sectionTops(extents: [CGFloat], titleBottom: CGFloat) -> [CGFloat?] {
        let gap: CGFloat = 14
        let bottomLimit: CGFloat = 16
        var top = titleBottom - gap
        return extents.map { extent in
            guard extent > 0, top - extent >= bottomLimit else { return nil }
            defer { top = top - extent - gap }
            return top
        }
    }

    /// `sideColumnX` is where the side column starts, past the body's column when there is
    /// one, and `sideColumnWidth` its width: the two are the same with a body, and not without.
    package static func sectionFrames(
        extents: [CGFloat],
        sideColumnX: CGFloat,
        sideColumnWidth: CGFloat,
        titleBottom: CGFloat
    ) -> [NSRect?] {
        let tops = sectionTops(extents: extents, titleBottom: titleBottom)
        return zip(extents, tops).map { extent, top in
            top.map { NSRect(x: sideColumnX, y: $0 - extent, width: sideColumnWidth, height: extent) }
        }
    }

    package static func isNotchedScreen(topInset: Double, deepestScreenTopInset: Double) -> Bool {
        topInset > 0 && topInset >= deepestScreenTopInset
    }

    package static func islandBadgePath(in bounds: NSRect) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: bounds.minX, y: bounds.maxY))
        path.addLine(to: CGPoint(x: bounds.maxX, y: bounds.maxY))
        path.addLine(to: CGPoint(x: bounds.maxX, y: bounds.minY + PopupBadgeShape.bottomRadius))
        path.addArc(
            tangent1End: CGPoint(x: bounds.maxX, y: bounds.minY),
            tangent2End: CGPoint(x: bounds.maxX - PopupBadgeShape.bottomRadius, y: bounds.minY),
            radius: PopupBadgeShape.bottomRadius
        )
        path.addLine(to: CGPoint(x: bounds.minX + PopupBadgeShape.bottomRadius, y: bounds.minY))
        path.addArc(
            tangent1End: CGPoint(x: bounds.minX, y: bounds.minY),
            tangent2End: CGPoint(x: bounds.minX, y: bounds.minY + PopupBadgeShape.bottomRadius),
            radius: PopupBadgeShape.bottomRadius
        )
        path.closeSubpath()
        return path
    }

    package static func barFrame(screenFrame: CGRect) -> NSRect {
        NSRect(
            x: screenFrame.origin.x,
            y: screenFrame.maxY - MonitorInfo.barHeight,
            width: screenFrame.width,
            height: MonitorInfo.barHeight
        )
    }
}

package enum PopupBadgeShape {
    package static let bottomRadius: CGFloat = 22
}

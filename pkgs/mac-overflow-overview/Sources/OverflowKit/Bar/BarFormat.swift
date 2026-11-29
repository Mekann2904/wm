import AppKit
import Foundation

extension BarGeometry {
    static func estimateNotchWidth(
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

    static func popupWidth(screenWidth: Double, notchWidth: Double, columns: Int) -> Double {
        min(notchWidth * 1.5 * Double(columns), screenWidth)
    }

    static func popupColumnWidth(totalWidth: CGFloat, columns: Int) -> CGFloat {
        (totalWidth / CGFloat(columns)).rounded(.down)
    }

    static func centerFrame(extent: CGFloat, bounds: NSRect) -> NSRect {
        NSRect(x: bounds.midX - extent / 2, y: 0, width: extent, height: bounds.height)
    }

    static func leadingFrames(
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

    static func headingFrames(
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
            return NSRect(x: x, y: titleBottom, width: extent, height: CalendarPopupView.titleHeight)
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

    static func sectionFrames(
        extents: [CGFloat],
        leftColumnWidth: CGFloat,
        titleBottom: CGFloat
    ) -> [NSRect?] {
        let tops = sectionTops(extents: extents, titleBottom: titleBottom)
        return zip(extents, tops).map { extent, top in
            top.map { NSRect(x: leftColumnWidth, y: $0 - extent, width: leftColumnWidth, height: extent) }
        }
    }

    static func popupColumns(extents: [CGFloat], titleBottom: CGFloat) -> Int {
        sectionTops(extents: extents, titleBottom: titleBottom).contains { $0 != nil } ? 2 : 1
    }

    static func isNotchedScreen(topInset: Double, deepestScreenTopInset: Double) -> Bool {
        topInset > 0 && topInset >= deepestScreenTopInset
    }

    static func clockSlotWidth(textWidth: CGFloat) -> CGFloat {
        (ceil(textWidth) + BarStyle.labelGap * 2) * 2
    }

    static func clockDirtyRect(previous: NSRect?, current: NSRect?, bounds: NSRect) -> NSRect {
        switch (previous, current) {
        case let (p?, c?): return p.union(c)
        case let (nil, c?): return c
        default: return bounds
        }
    }

    static func clockTextTopInset(
        barHeight: Double,
        textHeight: Double,
        notchDepth: Double
    ) -> Double {
        guard notchDepth > 0 else { return 0 }
        let safetyGap = 8.0
        let wanted = max(0, notchDepth - safetyGap)
        let maxInset = barHeight - textHeight - 3
        guard maxInset > 0 else { return 0 }
        return min(wanted, maxInset)
    }

    static func islandBadgePath(in bounds: NSRect) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: bounds.minX, y: bounds.maxY))
        path.addLine(to: CGPoint(x: bounds.maxX, y: bounds.maxY))
        path.addLine(to: CGPoint(x: bounds.maxX, y: bounds.minY + CalendarPopupBadgeShape.bottomRadius))
        path.addArc(
            tangent1End: CGPoint(x: bounds.maxX, y: bounds.minY),
            tangent2End: CGPoint(x: bounds.maxX - CalendarPopupBadgeShape.bottomRadius, y: bounds.minY),
            radius: CalendarPopupBadgeShape.bottomRadius
        )
        path.addLine(to: CGPoint(x: bounds.minX + CalendarPopupBadgeShape.bottomRadius, y: bounds.minY))
        path.addArc(
            tangent1End: CGPoint(x: bounds.minX, y: bounds.minY),
            tangent2End: CGPoint(x: bounds.minX, y: bounds.minY + CalendarPopupBadgeShape.bottomRadius),
            radius: CalendarPopupBadgeShape.bottomRadius
        )
        path.closeSubpath()
        return path
    }
}

enum CalendarPopupBadgeShape {
    static let bottomRadius: CGFloat = 22
}

enum BarFormat {
    private static func posixClockFormatter(timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy/MM/dd HH:mm:ss"
        return formatter
    }

    static func clock(_ date: Date, timeZone: TimeZone = .current) -> String {
        posixClockFormatter(timeZone: timeZone).string(from: date)
    }

}

struct BarCalendarSpec: Equatable {
    var year: Int
    var month: Int
}

enum BarCalendar {
    static func monthTitle(_ spec: BarCalendarSpec) -> String {
        "\(spec.year)年\(spec.month)月"
    }

    static func monthGrid(_ spec: BarCalendarSpec, timeZone: TimeZone) -> [[Int?]] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = 1
        guard
            spec.month >= 1, spec.month <= 12,
            let firstOfMonth = calendar.date(from: DateComponents(year: spec.year, month: spec.month)),
            let dayRange = calendar.range(of: .day, in: .month, for: firstOfMonth)
        else { return [] }

        var days = Array(dayRange).map { Optional($0) }
        let leading = calendar.component(.weekday, from: firstOfMonth) - 1
        days = Array(repeating: nil, count: leading) + days
        while days.count % 7 != 0 {
            days.append(nil)
        }
        return stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min($0 + 7, days.count)]) }
    }

    static func offset(_ spec: BarCalendarSpec, byMonths delta: Int, timeZone: TimeZone) -> BarCalendarSpec {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard
            let anchor = calendar.date(from: DateComponents(year: spec.year, month: spec.month, day: 1)),
            let shifted = calendar.date(byAdding: .month, value: delta, to: anchor)
        else { return spec }
        let components = calendar.dateComponents([.year, .month], from: shifted)
        return BarCalendarSpec(year: components.year ?? spec.year, month: components.month ?? spec.month)
    }
}

enum BarGeometry {
    static func barFrame(screenFrame: CGRect) -> NSRect {
        NSRect(
            x: screenFrame.origin.x,
            y: screenFrame.maxY - BarStyle.barHeight,
            width: screenFrame.width,
            height: BarStyle.barHeight
        )
    }
}

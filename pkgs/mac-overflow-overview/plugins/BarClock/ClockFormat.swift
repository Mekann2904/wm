import AppKit
import Foundation

enum ClockFormat {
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

enum ClockGeometry {
    static func isNotchedScreen(topInset: Double, deepestScreenTopInset: Double) -> Bool {
        topInset > 0 && topInset >= deepestScreenTopInset
    }

    static func slotWidth(textWidth: CGFloat) -> CGFloat {
        (ceil(textWidth) + ClockStyle.labelGap * 2) * 2
    }

    static func dirtyRect(previous: NSRect?, current: NSRect?, bounds: NSRect) -> NSRect {
        switch (previous, current) {
        case let (p?, c?): return p.union(c)
        case let (nil, c?): return c
        default: return bounds
        }
    }

    static func textTopInset(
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
}

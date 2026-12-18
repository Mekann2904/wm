import AppKit
import Foundation

enum ClockFormat {
    private static let lock = NSLock()
    private static var formatters: [Key: DateFormatter] = [:]
    private struct Key: Hashable {
        let format: String
        let timeZone: TimeZone
    }

    /// A formatter is made once per format and time zone: making one is 58 us and using one is
    /// 2 us, and the clock asked every second. (Dec 18)
    static func formatter(_ format: String, timeZone: TimeZone) -> DateFormatter {
        let key = Key(format: format, timeZone: timeZone)
        lock.lock()
        defer { lock.unlock() }
        if let formatter = formatters[key] { return formatter }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        formatters[key] = formatter
        return formatter
    }

    static func clock(_ date: Date, timeZone: TimeZone = .current) -> String {
        formatter("yyyy/MM/dd HH:mm:ss", timeZone: timeZone).string(from: date)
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

    static func month(containing date: Date, timeZone: TimeZone) -> BarCalendarSpec {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month], from: date)
        return BarCalendarSpec(year: components.year ?? 1970, month: components.month ?? 1)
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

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
        let unix = Int64(floor(date.timeIntervalSince1970))
        let offset = Int64(timeZone.secondsFromGMT(for: date))
        let adjusted = unix &+ offset
        var raw = time_t(adjusted)
        var broken = tm()
        if Int64(raw) == adjusted, gmtime_r(&raw, &broken) != nil {
            let year = Int(broken.tm_year) + 1900
            if year >= 0, year <= 9999 {
                let month = Int(broken.tm_mon) + 1
                let day = Int(broken.tm_mday)
                let hour = Int(broken.tm_hour)
                let minute = Int(broken.tm_min)
                let second = Int(broken.tm_sec)
                return String(unsafeUninitializedCapacity: 19) { buf in
                    let zero = UInt8(ascii: "0")
                    buf[0] = zero + UInt8(year / 1000)
                    buf[1] = zero + UInt8((year / 100) % 10)
                    buf[2] = zero + UInt8((year / 10) % 10)
                    buf[3] = zero + UInt8(year % 10)
                    buf[4] = UInt8(ascii: "/")
                    buf[5] = zero + UInt8(month / 10)
                    buf[6] = zero + UInt8(month % 10)
                    buf[7] = UInt8(ascii: "/")
                    buf[8] = zero + UInt8(day / 10)
                    buf[9] = zero + UInt8(day % 10)
                    buf[10] = UInt8(ascii: " ")
                    buf[11] = zero + UInt8(hour / 10)
                    buf[12] = zero + UInt8(hour % 10)
                    buf[13] = UInt8(ascii: ":")
                    buf[14] = zero + UInt8(minute / 10)
                    buf[15] = zero + UInt8(minute % 10)
                    buf[16] = UInt8(ascii: ":")
                    buf[17] = zero + UInt8(second / 10)
                    buf[18] = zero + UInt8(second % 10)
                    return 19
                }
            }
        }
        return formatter("yyyy/MM/dd HH:mm:ss", timeZone: timeZone).string(from: date)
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

    static func daysInMonth(_ spec: BarCalendarSpec) -> Int {
        switch spec.month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        case 2:
            let y = spec.year
            return (y % 4 == 0 && y % 100 != 0) || (y % 400 == 0) ? 29 : 28
        default: return 30
        }
    }

    static func offset(_ spec: BarCalendarSpec, byMonths delta: Int, timeZone: TimeZone) -> BarCalendarSpec {
        let totalMonths = spec.year * 12 + (spec.month - 1) + delta
        let year = totalMonths >= 0 ? totalMonths / 12 : (totalMonths - 11) / 12
        let month = totalMonths - year * 12 + 1
        return BarCalendarSpec(year: year, month: month)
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

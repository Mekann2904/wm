import AppKit
import Foundation
import WmCore

final class CalendarItem: NSView, BarItem {
    var onExtentChanged: (() -> Void)?

    var extent: CGFloat { ClockStyle.bodyExtent }

    var popupTitle: PopupTitle? {
        PopupTitle(symbol: "calendar.badge.clock", label: "Calendar")
    }

    private(set) var month: BarCalendarSpec
    private var weeks: [[Int?]]
    private let timeZone: TimeZone
    // True while the view shows today's month, which each tick may move; the arrows end it.
    private var followsToday = true
    /// Redraws the second tick asked for.
    private(set) var refreshRedraws = 0

    init(timeZone: TimeZone = .current) {
        month = Self.currentMonth(timeZone: timeZone)
        self.timeZone = timeZone
        weeks = BarCalendar.monthGrid(month, timeZone: timeZone)
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    func refresh(now: Date = Date()) {
        var monthChanged = false
        if followsToday {
            let current = Self.currentMonth(timeZone: timeZone, now: now)
            if current != month {
                month = current
                weeks = BarCalendar.monthGrid(month, timeZone: timeZone)
                monthChanged = true
            }
        }
        // The finest reading here is a minute: the second's tick redraws nothing inside one.
        // (Dec 18)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let minute = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        if monthChanged || minuteDrawn != minute {
            minuteDrawn = minute
            refreshRedraws += 1
            needsDisplay = true
        }
    }

    private var minuteDrawn: Int?

    // The grid, its title and its arrows are Gregorian; the system's calendar does not move them.
    static func currentMonth(timeZone: TimeZone = .current, now: Date = Date()) -> BarCalendarSpec {
        BarCalendar.month(containing: now, timeZone: timeZone)
    }

    private var titleBottom: CGFloat { bounds.height - ClockStyle.titleHeight }
    private var calendarTopY: CGFloat { titleBottom - ClockStyle.heroHeight }
    private var gridTop: CGFloat { calendarTopY - ClockStyle.headerHeight - ClockStyle.weekdayHeight }
    private var headerBottom: CGFloat { calendarTopY - ClockStyle.headerHeight }
    private var datesPerRow: CGFloat { 7 }

    private var todayFrame: NSRect {
        NSRect(x: bounds.width - 138, y: headerBottom, width: 56, height: ClockStyle.headerHeight)
    }

    private var previousFrame: NSRect {
        NSRect(x: bounds.width - 82, y: headerBottom, width: 38, height: ClockStyle.headerHeight)
    }

    private var nextFrame: NSRect {
        NSRect(x: bounds.width - 44, y: headerBottom, width: 38, height: ClockStyle.headerHeight)
    }

    private func cellWidth() -> CGFloat {
        (bounds.width - ClockStyle.paddingH * 2) / datesPerRow
    }

    private func cellFrame(row: Int, column: Int) -> NSRect {
        let width = cellWidth()
        let weekCount = max(1, CGFloat(weeks.count))
        let availableHeight = gridTop - ClockStyle.gridBottomPadding
        let height = min(ClockStyle.rowHeight, availableHeight / weekCount)
        return NSRect(
            x: ClockStyle.paddingH + CGFloat(column) * width,
            y: gridTop - CGFloat(row + 1) * height,
            width: width,
            height: height
        )
    }

    private func cellHeaderFrame(column: Int) -> NSRect {
        NSRect(
            x: ClockStyle.paddingH + CGFloat(column) * cellWidth(),
            y: gridTop,
            width: cellWidth(),
            height: ClockStyle.weekdayHeight
        )
    }

    private func isToday(_ day: Int) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let now = calendar.dateComponents([.year, .month, .day], from: Date())
        return now.year == month.year && now.month == month.month && now.day == day
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let textAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.95),
        ]
        let mutedAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.52),
        ]

        let now = Date()
        let heroTime = ClockFormat.formatter("HH:mm", timeZone: timeZone).string(from: now)
        let heroAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 62, weight: .regular),
            .foregroundColor: NSColor.white,
        ]
        let heroSize = (heroTime as NSString).size(withAttributes: heroAttributes)
        (heroTime as NSString).draw(
            at: NSPoint(x: bounds.midX - heroSize.width / 2, y: titleBottom - 76),
            withAttributes: heroAttributes
        )
        let longDate = ClockFormat.formatter("EEEE, MMMM d, yyyy", timeZone: timeZone).string(from: now)
        let dateAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.82),
        ]
        let dateSize = (longDate as NSString).size(withAttributes: dateAttributes)
        (longDate as NSString).draw(
            at: NSPoint(x: bounds.midX - dateSize.width / 2, y: titleBottom - 99),
            withAttributes: dateAttributes
        )
        context.setFillColor(NSColor.white.withAlphaComponent(0.16).cgColor)
        context.fill(CGRect(x: 16, y: calendarTopY, width: bounds.width - 32, height: 1))

        var titleComponents = DateComponents()
        titleComponents.year = month.year
        titleComponents.month = month.month
        titleComponents.day = 1
        var titleCalendar = Calendar(identifier: .gregorian)
        titleCalendar.timeZone = timeZone
        let title = titleCalendar.date(from: titleComponents)
            .map(ClockFormat.formatter("MMMM yyyy", timeZone: timeZone).string) ?? BarCalendar.monthTitle(month)
        (title as NSString).draw(
            at: NSPoint(x: 20, y: headerBottom + 13),
            withAttributes: textAttributes
        )

        let today = "Today"
        let todaySize = (today as NSString).size(withAttributes: mutedAttributes)
        (today as NSString).draw(
            at: NSPoint(x: todayFrame.midX - todaySize.width / 2, y: headerBottom + 14),
            withAttributes: mutedAttributes
        )
        ("‹" as NSString).draw(at: NSPoint(x: bounds.width - 68, y: headerBottom + 14), withAttributes: textAttributes)
        ("›" as NSString).draw(at: NSPoint(x: bounds.width - 30, y: headerBottom + 14), withAttributes: textAttributes)

        let weekdays = ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"]
        for (column, symbol) in weekdays.enumerated() {
            let size = (symbol as NSString).size(withAttributes: mutedAttributes)
            let frame = cellHeaderFrame(column: column)
            (symbol as NSString).draw(
                at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2),
                withAttributes: mutedAttributes
            )
        }

        let flatDays = weeks.flatMap { $0 }
        let leadingCount = flatDays.firstIndex(where: { $0 != nil }) ?? 0
        let currentDayCount = flatDays.compactMap { $0 }.count
        let previousMonth = BarCalendar.offset(month, byMonths: -1, timeZone: timeZone)
        let previousDayCount = BarCalendar.monthGrid(previousMonth, timeZone: timeZone)
            .flatMap { $0 }.compactMap { $0 }.count

        for (row, week) in weeks.enumerated() {
            for (column, day) in week.enumerated() {
                let frame = cellFrame(row: row, column: column)
                let flatIndex = row * 7 + column
                guard let day else {
                    let adjacentDay = flatIndex < leadingCount
                        ? previousDayCount - leadingCount + flatIndex + 1
                        : flatIndex - leadingCount - currentDayCount + 1
                    let label = "\(adjacentDay)"
                    let size = (label as NSString).size(withAttributes: mutedAttributes)
                    (label as NSString).draw(
                        at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2),
                        withAttributes: mutedAttributes
                    )
                    continue
                }
                let attributes = isToday(day)
                    ? [
                        NSAttributedString.Key.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold),
                        .foregroundColor: NSColor.black,
                    ] as [NSAttributedString.Key: Any]
                    : textAttributes
                let size = ("\(day)" as NSString).size(withAttributes: attributes)
                if isToday(day) {
                    let circle = NSBezierPath(
                        ovalIn: NSRect(x: frame.midX - 11, y: frame.midY - 11, width: 22, height: 22)
                    )
                    NSColor.white.withAlphaComponent(0.92).setFill()
                    circle.fill()
                }
                ("\(day)" as NSString).draw(
                    at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2),
                    withAttributes: attributes
                )
            }
        }
    }

    func press(_ button: BarPress, at point: NSPoint) {
        guard button == .left else { return }
        if todayFrame.contains(point) {
            month = Self.currentMonth(timeZone: timeZone)
            followsToday = true
        } else if previousFrame.contains(point) {
            month = BarCalendar.offset(month, byMonths: -1, timeZone: timeZone)
            followsToday = false
        } else if nextFrame.contains(point) {
            month = BarCalendar.offset(month, byMonths: 1, timeZone: timeZone)
            followsToday = false
        } else {
            return
        }
        weeks = BarCalendar.monthGrid(month, timeZone: timeZone)
        needsDisplay = true
    }
}

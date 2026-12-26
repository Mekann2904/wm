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
    private let calendar: Calendar
    private var cachedMonthTitle: NSString = ""
    private var leadingCount = 0
    private var currentDayCount = 0
    private var previousDayCount = 31
    // True while the view shows today's month, which each tick may move; the arrows end it.
    private var followsToday = true
    /// Redraws the second tick asked for.
    private(set) var refreshRedraws = 0

    private static let textAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
        .foregroundColor: NSColor.white.withAlphaComponent(0.95),
    ]
    private static let mutedAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium),
        .foregroundColor: NSColor.white.withAlphaComponent(0.52),
    ]
    private static let heroAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 62, weight: .regular),
        .foregroundColor: NSColor.white,
    ]
    private static let dateAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 14, weight: .medium),
        .foregroundColor: NSColor.white.withAlphaComponent(0.82),
    ]
    private static let todayAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold),
        .foregroundColor: NSColor.black,
    ]
    private static let dividerColor = NSColor.white.withAlphaComponent(0.16).cgColor
    private static let todayCircleColor = NSColor.white.withAlphaComponent(0.92).cgColor
    private static let weekdays: [NSString] = ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"]
    private static let todayLabel: NSString = "Today"
    private static let prevLabel: NSString = "‹"
    private static let nextLabel: NSString = "›"
    private static let dayLabels: [NSString] = (0...31).map { "\($0)" as NSString }
    private static let dayTextSizes: [NSSize] = dayLabels.map { $0.size(withAttributes: textAttributes) }
    private static let dayMutedSizes: [NSSize] = dayLabels.map { $0.size(withAttributes: mutedAttributes) }
    private static let dayTodaySizes: [NSSize] = dayLabels.map { $0.size(withAttributes: todayAttributes) }
    private static let weekdaySizes: [NSSize] = weekdays.map { $0.size(withAttributes: mutedAttributes) }
    private static let todayLabelSize: NSSize = todayLabel.size(withAttributes: mutedAttributes)

    init(timeZone: TimeZone = .current) {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        self.calendar = cal
        self.timeZone = timeZone
        let initial = Self.currentMonth(timeZone: timeZone)
        self.month = initial
        self.weeks = []
        super.init(frame: .zero)
        loadMonth(initial)
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    private func loadMonth(_ spec: BarCalendarSpec) {
        month = spec
        weeks = BarCalendar.monthGrid(spec, timeZone: timeZone)
        var leading = 0
        var foundFirst = false
        var count = 0
        for week in weeks {
            for day in week {
                if day != nil {
                    foundFirst = true
                    count += 1
                } else if !foundFirst {
                    leading += 1
                }
            }
        }
        leadingCount = leading
        currentDayCount = count
        let previousMonth = BarCalendar.offset(spec, byMonths: -1, timeZone: timeZone)
        previousDayCount = BarCalendar.daysInMonth(previousMonth)
        var titleComponents = DateComponents()
        titleComponents.year = spec.year
        titleComponents.month = spec.month
        titleComponents.day = 1
        let title = calendar.date(from: titleComponents)
            .map(ClockFormat.formatter("MMMM yyyy", timeZone: timeZone).string) ?? BarCalendar.monthTitle(spec)
        cachedMonthTitle = title as NSString
    }

    func refresh(now: Date = Date()) {
        var monthChanged = false
        if followsToday {
            let current = Self.currentMonth(timeZone: timeZone, now: now)
            if current != month {
                loadMonth(current)
                monthChanged = true
            }
        }
        let minute = calendar.ordinality(of: .minute, in: .era, for: now) ?? 0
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

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let now = Date()
        let nowComponents = calendar.dateComponents([.year, .month, .day], from: now)
        let todayDay: Int? = (nowComponents.year == month.year && nowComponents.month == month.month)
            ? nowComponents.day : nil

        let heroTime = ClockFormat.formatter("HH:mm", timeZone: timeZone).string(from: now) as NSString
        let heroSize = heroTime.size(withAttributes: Self.heroAttributes)
        heroTime.draw(
            at: NSPoint(x: bounds.midX - heroSize.width / 2, y: titleBottom - 76),
            withAttributes: Self.heroAttributes
        )
        let longDate = ClockFormat.formatter("EEEE, MMMM d, yyyy", timeZone: timeZone).string(from: now) as NSString
        let dateSize = longDate.size(withAttributes: Self.dateAttributes)
        longDate.draw(
            at: NSPoint(x: bounds.midX - dateSize.width / 2, y: titleBottom - 99),
            withAttributes: Self.dateAttributes
        )
        context.setFillColor(Self.dividerColor)
        context.fill(CGRect(x: 16, y: calendarTopY, width: bounds.width - 32, height: 1))

        cachedMonthTitle.draw(
            at: NSPoint(x: 20, y: headerBottom + 13),
            withAttributes: Self.textAttributes
        )

        let todaySize = Self.todayLabelSize
        Self.todayLabel.draw(
            at: NSPoint(x: todayFrame.midX - todaySize.width / 2, y: headerBottom + 14),
            withAttributes: Self.mutedAttributes
        )
        Self.prevLabel.draw(at: NSPoint(x: bounds.width - 68, y: headerBottom + 14), withAttributes: Self.textAttributes)
        Self.nextLabel.draw(at: NSPoint(x: bounds.width - 30, y: headerBottom + 14), withAttributes: Self.textAttributes)

        let width = cellWidth()
        let gridTopY = gridTop
        for (column, symbol) in Self.weekdays.enumerated() {
            let size = Self.weekdaySizes[column]
            let frameX = ClockStyle.paddingH + CGFloat(column) * width
            symbol.draw(
                at: NSPoint(
                    x: frameX + (width - size.width) / 2,
                    y: gridTopY + (ClockStyle.weekdayHeight - size.height) / 2
                ),
                withAttributes: Self.mutedAttributes
            )
        }

        let weekCount = max(1, CGFloat(weeks.count))
        let availableHeight = gridTopY - ClockStyle.gridBottomPadding
        let rowHeight = min(ClockStyle.rowHeight, availableHeight / weekCount)

        for (row, week) in weeks.enumerated() {
            let cellY = gridTopY - CGFloat(row + 1) * rowHeight
            let cellMidY = cellY + rowHeight / 2
            for (column, day) in week.enumerated() {
                let cellMidX = ClockStyle.paddingH + CGFloat(column) * width + width / 2
                let flatIndex = row * 7 + column
                guard let day else {
                    let adjacentDay = flatIndex < leadingCount
                        ? previousDayCount - leadingCount + flatIndex + 1
                        : flatIndex - leadingCount - currentDayCount + 1
                    let inRange = adjacentDay >= 0 && adjacentDay < Self.dayLabels.count
                    let label: NSString = inRange ? Self.dayLabels[adjacentDay] : "\(adjacentDay)" as NSString
                    let size = inRange ? Self.dayMutedSizes[adjacentDay] : label.size(withAttributes: Self.mutedAttributes)
                    label.draw(
                        at: NSPoint(x: cellMidX - size.width / 2, y: cellMidY - size.height / 2),
                        withAttributes: Self.mutedAttributes
                    )
                    continue
                }
                let isCurrentDay = todayDay == day
                let attributes = isCurrentDay ? Self.todayAttributes : Self.textAttributes
                let inRange = day >= 0 && day < Self.dayLabels.count
                let label: NSString = inRange ? Self.dayLabels[day] : "\(day)" as NSString
                let size: NSSize
                if inRange {
                    size = isCurrentDay ? Self.dayTodaySizes[day] : Self.dayTextSizes[day]
                } else {
                    size = label.size(withAttributes: attributes)
                }
                if isCurrentDay {
                    context.setFillColor(Self.todayCircleColor)
                    context.fillEllipse(in: CGRect(x: cellMidX - 11, y: cellMidY - 11, width: 22, height: 22))
                }
                label.draw(
                    at: NSPoint(x: cellMidX - size.width / 2, y: cellMidY - size.height / 2),
                    withAttributes: attributes
                )
            }
        }
    }

    func press(_ button: BarPress, at point: NSPoint) {
        guard button == .left else { return }
        let target: BarCalendarSpec
        if todayFrame.contains(point) {
            target = Self.currentMonth(timeZone: timeZone)
            followsToday = true
        } else if previousFrame.contains(point) {
            target = BarCalendar.offset(month, byMonths: -1, timeZone: timeZone)
            followsToday = false
        } else if nextFrame.contains(point) {
            target = BarCalendar.offset(month, byMonths: 1, timeZone: timeZone)
            followsToday = false
        } else {
            return
        }
        loadMonth(target)
        needsDisplay = true
    }
}

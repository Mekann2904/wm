@testable import BarClock
import AppKit
import Foundation
import WmCore
import WmSelfTests

extension Feature: PluginSelfTests {
    public static let benches: [PluginBench] = [
        PluginBench("--bench-clock", BenchClock.run)
    ]

    public static let selfTests: [SelfTestSuite] = [
        { test in clockFormatting(&test) },
        { test in clockGeometryRules(&test) },
        { test in calendarRules(&test) },
        { test in calendarItemRules(&test) },
        { test in clockStyleRules(&test) },
        { test in clockSlotRules(&test) },
        { test in clockItemRules(&test) },
    ]
}

private func clockFormatting(_ test: inout SelfTest) {
    var components = DateComponents()
    components.year = 2026; components.month = 8; components.day = 27
    components.hour = 13; components.minute = 5
    components.second = 7
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
    let date = calendar.date(from: components)!
    test.check(
        ClockFormat.clock(date, timeZone: TimeZone(identifier: "Asia/Tokyo")!) == "2026/08/27 13:05:07",
        "clock must render %Y/%m/%d %H:%M:%S with zero padding"
    )
    for tzID in ["UTC", "Asia/Tokyo", "America/New_York"] {
        let tz = TimeZone(identifier: tzID)!
        for timestamp in [0.0, 1_709_164_799.0, 1_767_225_600.0, 1_787_803_507.0] {
            let sample = Date(timeIntervalSince1970: timestamp)
            let fast = ClockFormat.clock(sample, timeZone: tz)
            let reference = ClockFormat.formatter("yyyy/MM/dd HH:mm:ss", timeZone: tz).string(from: sample)
            test.check(
                fast == reference,
                "fast clock format matches DateFormatter for \(tzID) at \(timestamp) (\(fast) vs \(reference))"
            )
        }
    }
}

private func clockGeometryRules(_ test: inout SelfTest) {
    test.check(
        ClockGeometry.isNotchedScreen(topInset: 56, deepestScreenTopInset: 56)
            && !ClockGeometry.isNotchedScreen(topInset: 0, deepestScreenTopInset: 56)
            && !ClockGeometry.isNotchedScreen(topInset: 0, deepestScreenTopInset: 0),
        "the clock item's notch rule matches the strip's: only the screen with the deepest top inset is notched"
    )

    let legacy = CGFloat(120) + ClockStyle.labelGap * 2
    test.check(
        ClockGeometry.slotWidth(textWidth: 120) == legacy * 2,
        "clock slot doubles the legacy hit width"
    )

    test.check(ClockGeometry.textTopInset(barHeight: 57, textHeight: 12, notchDepth: 0) == 0, "no notch keeps centered clock")
    test.check(ClockGeometry.textTopInset(barHeight: 57, textHeight: 12, notchDepth: 16) == 8, "shallow notch drops by depth minus safety gap")
    test.check(ClockGeometry.textTopInset(barHeight: 57, textHeight: 12, notchDepth: 24) == 16, "medium notch still respects the gap formula")
    test.check(ClockGeometry.textTopInset(barHeight: 57, textHeight: 12, notchDepth: 56) == 42, "live machine notch depth drops the clock but caps before the bottom margin (57-12-3)")
    test.check(ClockGeometry.textTopInset(barHeight: 40, textHeight: 12, notchDepth: 56) == 25, "deep notch caps before eating the bottom margin")
    test.check(ClockGeometry.textTopInset(barHeight: 10, textHeight: 12, notchDepth: 30) == 0, "degenerate band keeps centering instead of clipping")

    let steady = NSRect(x: 100, y: 0, width: 220, height: 57)
    let shifted = NSRect(x: 100, y: 0, width: 230, height: 57)
    let full = NSRect(x: 0, y: 0, width: 3000, height: 57)
    test.check(
        ClockGeometry.dirtyRect(previous: steady, current: steady, bounds: full) == steady,
        "a steady tick repaints only the clock slot"
    )
    test.check(
        ClockGeometry.dirtyRect(previous: steady, current: shifted, bounds: full) == steady.union(shifted),
        "a width change repaints both the old and new slot pixels"
    )
    test.check(
        ClockGeometry.dirtyRect(previous: nil, current: steady, bounds: full) == steady,
        "the first label after layout repaints the slot only"
    )
    test.check(
        ClockGeometry.dirtyRect(previous: nil, current: nil, bounds: full) == full,
        "before the first layout the whole strip is the region"
    )
}

private func calendarRules(_ test: inout SelfTest) {
    let utc = TimeZone(identifier: "UTC")!

    let august = BarCalendarSpec(year: 2026, month: 8)
    let grid = BarCalendar.monthGrid(august, timeZone: utc)
    test.check(grid.first?.prefix(6).allSatisfy { $0 == nil } == true, "2026-08 pads 6 leading cells before the Saturday first day")
    test.check(grid.first?[6] == 1, "2026-08 first day lands on the Sunday-start grid column 6")
    test.check(grid.flatMap { $0 }.compactMap { $0 } == Array(1...31), "grid carries every day of the month exactly once, in order")
    test.check(grid.allSatisfy { $0.count == 7 }, "every week row has exactly 7 cells")
    test.check(grid.count == 5 || grid.count == 6, "month grids span 5 or 6 weeks")

    test.check(BarCalendar.monthGrid(BarCalendarSpec(year: 2024, month: 3), timeZone: utc).flatMap { $0 }.count % 7 == 0, "all rows are uniform length regardless of trailing padding")
    test.check(BarCalendar.monthGrid(BarCalendarSpec(year: 2026, month: 13), timeZone: utc) == [], "invalid months render no grid")

    test.check(BarCalendar.monthTitle(august) == "2026年8月", "month title is yyyy年M月 without zero padding")

    test.check(BarCalendar.offset(august, byMonths: 1, timeZone: utc) == BarCalendarSpec(year: 2026, month: 9), "next month advances")
    test.check(BarCalendar.offset(BarCalendarSpec(year: 2016, month: 12), byMonths: 1, timeZone: utc) == BarCalendarSpec(year: 2017, month: 1), "december wraps into january of next year")
    test.check(BarCalendar.offset(BarCalendarSpec(year: 2025, month: 1), byMonths: -1, timeZone: utc) == BarCalendarSpec(year: 2024, month: 12), "january wraps back into december of previous year")
    test.check(
        BarCalendar.offset(BarCalendar.offset(august, byMonths: -17, timeZone: utc), byMonths: 17, timeZone: utc) == august,
        "round-trip month offsets restore the original month"
    )
}

private func clockStyleRules(_ test: inout SelfTest) {
    test.check(ClockStyle.fontFamily == "Hack Nerd Font", "fonts use the bar style font family")
    test.check(test.near(Double(ClockStyle.statusFontSize), 10), "right cluster font size 10 (--default)")
    test.check(
        ClockStyle.titleHeight == 44 && ClockStyle.bodyExtent == 456,
        "the calendar body is 456 pt tall under the popup's 44 pt title strip"
    )
}

private func calendarItemRules(_ test: inout SelfTest) {
    let utc = TimeZone(identifier: "UTC")!
    let december = Date(timeIntervalSince1970: 1_765_000_000)
    test.check(
        CalendarItem.currentMonth(timeZone: utc, now: december) == BarCalendarSpec(year: 2025, month: 12),
        "the month view opens on the Gregorian month whatever calendar the system uses"
    )
    let item = CalendarItem()
    item.frame = NSRect(x: 0, y: 0, width: 520, height: 500)
    let thisMonth = item.month
    let previous = NSPoint(x: 457, y: 310)
    let next = NSPoint(x: 495, y: 310)
    let today = NSPoint(x: 410, y: 310)
    item.press(.left, at: previous)
    let steppedBack = item.month
    item.press(.left, at: next)
    let steppedForward = item.month
    item.press(.left, at: today)
    test.check(
        item.extent == 456
            && steppedBack == BarCalendar.offset(thisMonth, byMonths: -1, timeZone: .current)
            && steppedForward == thisMonth
            && item.month == thisMonth,
        "a calendar body is 456 pt tall and its month arrows step one month while Today returns to this month"
    )

    let rolling = CalendarItem(timeZone: utc)
    rolling.frame = NSRect(x: 0, y: 0, width: 520, height: 500)
    let newYear = Date(timeIntervalSince1970: 1_767_225_600)
    rolling.refresh(now: newYear)
    test.check(
        rolling.month == BarCalendarSpec(year: 2026, month: 1),
        "a calendar left open over a month boundary rolls to the new month (got \(rolling.month))"
    )
    rolling.press(.left, at: previous)
    let chosen = rolling.month
    rolling.refresh(now: newYear.addingTimeInterval(40 * 86_400))
    test.check(
        rolling.month == chosen,
        "a month chosen with the arrows stays chosen across refreshes (got \(rolling.month), kept \(chosen))"
    )
    // The calendar's finest reading is a minute: a second inside the same minute redraws it
    // nothing. (Dec 18: every tick redrew the calendar, three formatters made per draw.)
    let redrawsBefore = rolling.refreshRedraws
    rolling.refresh(now: newYear.addingTimeInterval(40 * 86_400 + 1))
    let sameMinute = rolling.refreshRedraws - redrawsBefore
    rolling.refresh(now: newYear.addingTimeInterval(40 * 86_400 + 59))
    let sameMinuteStill = rolling.refreshRedraws - redrawsBefore
    rolling.refresh(now: newYear.addingTimeInterval(40 * 86_400 + 60))
    let nextMinute = rolling.refreshRedraws - redrawsBefore
    test.check(
        sameMinute == 0 && sameMinuteStill == 0 && nextMinute == 1,
        "a calendar redraws on a new minute, not on every second (redraws \(sameMinute), \(sameMinuteStill), \(nextMinute))"
    )
    let day = Date(timeIntervalSince1970: 1_767_225_600)
    let daily = CalendarItem(timeZone: utc)
    daily.frame = NSRect(x: 0, y: 0, width: 520, height: 500)
    daily.refresh(now: day)
    let beforeNextDay = daily.refreshRedraws
    daily.refresh(now: day.addingTimeInterval(86_400))
    test.check(
        daily.refreshRedraws - beforeNextDay == 1,
        "a calendar redraws on a new day at the same minute (redraws \(daily.refreshRedraws - beforeNextDay))"
    )
    test.check(
        CalendarItem().popupTitle == PopupTitle(symbol: "calendar.badge.clock", label: "Calendar"),
        "the calendar body titles the popup Calendar"
    )
}

private func clockSlotRules(_ test: inout SelfTest) {
    let feature = Feature(context: BarContext(settings: .fixture([:], plugin: "bar-clock")))
    test.check(
        feature.makeItem(for: .center) is ClockItem
            && feature.makeItem(for: .body) is CalendarItem
            && feature.makeItem(for: .leading) == nil
            && feature.makeItem(for: .heading) == nil
            && feature.makeItem(for: .section) == nil,
        "the clock plugin supplies the centre item and the popup's body, and nothing for the strip or the popup's right column"
    )
}

private func clockItemRules(_ test: inout SelfTest) {
    let item = ClockItem()
    var extentChanges = 0
    item.onExtentChanged = { extentChanges += 1 }
    let empty = item.extent == 0 && item.label == nil
    let label = "2026/08/27 13:05:07"
    item.label = label
    let afterFirst = extentChanges
    item.label = "2026/08/27 13:05:08"
    test.check(
        empty && item.extent == (ceil(ClockItem.textWidth(of: label)) + ClockStyle.labelGap * 2) * 2,
        "a clock item with no label takes no space, and its extent doubles the label's hit width"
    )
    test.check(
        afterFirst == 1 && extentChanges == 1,
        "a same-width second tick does not re-trigger bar relayout via onExtentChanged (changes \(extentChanges))"
    )
    test.check(
        ClockItem.differsOnlyInDigits("2026/08/27 13:05:07", "2026/12/31 23:59:59")
            && !ClockItem.differsOnlyInDigits("2026/08/27 13:05:07", "2026-08-27 13:05:07")
            && !ClockItem.differsOnlyInDigits("2026/08/27 13:05:07", "short"),
        "digit-only diff detector matches timestamp ticks and rejects punctuation or length changes"
    )
    test.check(
        item.sizeMeasurements == 1,
        "monospaced-digit second ticks reuse cached text bounds without re-measuring (measured \(item.sizeMeasurements))"
    )
}

enum BenchClock {
    static func run(_ arguments: [String]) -> Int32 {
        var iterations = 200
        if let flag = arguments.firstIndex(of: "--iterations") {
            guard arguments.count > flag + 1, let value = Int(arguments[flag + 1]),
                (1...100_000).contains(value)
            else {
                FileHandle.standardError.write(Data("--iterations must be 1...100000\n".utf8))
                return 2
            }
            iterations = value
        }
        let item = CalendarItem()
        item.frame = NSRect(x: 0, y: 0, width: 520, height: 500)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1040, pixelsHigh: 1000, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ) else {
            print("clock: no bitmap")
            return 1
        }
        bitmap.size = NSSize(width: 520, height: 500)
        func draw() -> Bool {
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return false }
            NSGraphicsContext.current = context
            item.draw(item.bounds)
            return true
        }
        func inked() -> Int {
            guard let data = bitmap.bitmapData else { return -1 }
            var count = 0
            var offset = 3
            let end = bitmap.bytesPerRow * bitmap.pixelsHigh
            while offset < end {
                if data[offset] != 0 { count += 1 }
                offset += 4
            }
            return count
        }
        func median(_ values: [Double]) -> Double {
            let ordered = values.sorted()
            return ordered[ordered.count / 2]
        }
        func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
        func micros(_ from: UInt64) -> Double { Double(now() - from) / 1_000 }
        var labels: [Double] = [], refreshes: [Double] = [], draws: [Double] = [], arrows: [Double] = []
        var moment = Date()
        var errors = 0
        var pixels = 0
        for index in 0..<(iterations + 20) {
            let labelStart = now()
            let label = ClockFormat.clock(moment)
            let refreshStart = now()
            item.refresh(now: moment)
            let drawStart = now()
            guard draw() else {
                print("clock: no graphics context")
                return 1
            }
            let drawEnd = now()
            if index % 7 == 6 {
                let arrowStart = now()
                item.press(.left, at: NSPoint(x: 495, y: 310))
                item.press(.left, at: NSPoint(x: 410, y: 310))
                if index >= 20 { arrows.append(micros(arrowStart)) }
                if item.month != CalendarItem.currentMonth() { errors += 1 }
            }
            if index == 20 { pixels = inked() }
            moment = moment.addingTimeInterval(1)
            guard index >= 20 else { continue }
            labels.append(Double(refreshStart - labelStart) / 1_000)
            refreshes.append(Double(drawStart - refreshStart) / 1_000)
            draws.append(Double(drawEnd - drawStart) / 1_000)
            if label.count != 19 { errors += 1 }
        }
        print(
            String(
                format: "clock iterations=%d frame=%.0fx%.0f label=%.1fus refresh=%.1fus draw=%.1fus arrows=%.1fus inked=%d errors=%d",
                iterations, item.frame.width, item.frame.height, median(labels), median(refreshes), median(draws),
                median(arrows), pixels, errors
            )
        )
        return errors == 0 && pixels > 0 ? 0 : 1
    }
}

import AppKit
import Foundation
import OverflowKit
import OverflowSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in clockFormatting(&test) },
        { test in clockGeometryRules(&test) },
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

private func clockStyleRules(_ test: inout SelfTest) {
    test.check(ClockStyle.fontFamily == "Hack Nerd Font", "fonts use the bar style font family")
    test.check(test.near(Double(ClockStyle.statusFontSize), 10), "right cluster font size 10 (--default)")
}

private func clockSlotRules(_ test: inout SelfTest) {
    let feature = Feature(context: BarContext(settings: .fixture([:], plugin: "clock")))
    test.check(
        feature.makeItem(for: .center) is ClockItem
            && feature.makeItem(for: .leading) == nil
            && feature.makeItem(for: .heading) == nil
            && feature.makeItem(for: .section) == nil,
        "the clock plugin supplies the centre item and nothing for the strip or the popup's columns"
    )
}

private func clockItemRules(_ test: inout SelfTest) {
    let item = ClockItem()
    let empty = item.extent == 0 && item.label == nil
    let label = "2026/08/27 13:05:07"
    item.label = label
    test.check(
        empty && item.extent == (ceil(ClockItem.textWidth(of: label)) + ClockStyle.labelGap * 2) * 2,
        "a clock item with no label takes no space, and its extent doubles the label's hit width"
    )
}

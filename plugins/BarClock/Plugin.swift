import AppKit
import Foundation
import WmCore

public final class Feature: BarPlugin {
    private final class ItemBox<T: AnyObject> {
        weak var item: T?

        init(_ item: T) {
            self.item = item
        }
    }

    private var timer: Timer?
    private var clocks: [ItemBox<ClockItem>] = []
    private var calendars: [ItemBox<CalendarItem>] = []

    public init(context: BarContext) {}

    public func start() {
        refresh()
        armNextTick()
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    public func makeItem(for slot: BarSlot) -> (any BarItem)? {
        switch slot {
        case .center:
            let item = ClockItem()
            item.label = ClockFormat.clock(Date())
            clocks.append(ItemBox(item))
            return item
        case .body:
            let item = CalendarItem()
            calendars.append(ItemBox(item))
            return item
        case .leading, .heading, .section:
            return nil
        }
    }

    private func refresh() {
        let now = Date()
        clocks.removeAll { $0.item == nil }
        for box in clocks {
            box.item?.refresh(now: now)
        }
        if !calendars.isEmpty {
            calendars.removeAll { $0.item == nil }
            for box in calendars {
                box.item?.refresh(now: now)
            }
        }
    }

    private func armNextTick() {
        let now = Date()
        let nanos = Double(Calendar.current.component(.nanosecond, from: now)) / 1_000_000_000
        let delay = max(0.05, 1 - nanos + 0.02)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            self?.refresh()
            self?.armNextTick()
        }
        timer.tolerance = 0.08
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}

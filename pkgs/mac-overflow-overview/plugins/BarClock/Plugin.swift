import AppKit
import Foundation
import OverflowKit

public final class Feature: BarPlugin {
    private final class ItemBox<T: AnyObject> {
        weak var item: T?

        init(_ item: T) {
            self.item = item
        }
    }

    private var timer: Timer?
    private var clocks: [ItemBox<ClockItem>] = []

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
        guard slot == .center else { return nil }
        let item = ClockItem()
        item.label = ClockFormat.clock(Date())
        clocks.append(ItemBox(item))
        return item
    }

    private func refresh() {
        clocks.removeAll { $0.item == nil }
        for box in clocks {
            box.item?.refresh()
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
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
}

import AppKit
import OverflowKit

public final class Feature: BarPlugin {
    private let switcher = DnsSwitchController()
    private let latency = DnsLatencyController()

    public init(context: BarContext) {}

    public func start() {}

    public func stop() {}

    public func makeItem(for slot: BarSlot) -> (any BarItem)? {
        switch slot {
        case .leading, .center, .body:
            return nil
        case .heading:
            return DnsHeadingItem()
        case .section:
            let item = DnsSectionItem()
            item.selection = switcher.selection
            item.latency = latency.milliseconds
            item.onSelected = { [weak self, weak item] provider in
                self?.select(provider, in: item)
            }
            item.onShown = { [weak self, weak item] in
                guard let self else { return }
                self.read(into: item)
                self.measure(into: item)
            }
            return item
        }
    }

    private func select(_ provider: DnsProvider, in item: DnsSectionItem?) {
        switcher.apply(provider) { [weak item] selection in
            item?.selection = selection
        }
    }

    private func read(into item: DnsSectionItem?) {
        switcher.read { [weak item] selection in
            item?.selection = selection
        }
    }

    private func measure(into item: DnsSectionItem?) {
        latency.measure { [weak item] results in
            item?.latency = results
        }
    }
}

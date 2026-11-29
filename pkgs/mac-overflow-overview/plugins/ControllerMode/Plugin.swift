import AppKit
import Foundation
import OverflowKit

public final class Feature: BarPlugin {
    private let client = ControllerModeClient()
    private var state: ControllerModeViewState = .checking
    private var pollTimer: Timer?
    private var requestInFlight = false
    private var isShown = false
    private var card: ControllerCardItem?

    public init(context: BarContext) {}

    public func start() {}

    public func stop() {
        hide()
    }

    public func makeItem(for slot: BarSlot) -> (any BarItem)? {
        guard slot == .section else { return nil }
        let item = ControllerCardItem()
        item.mode = state
        item.onToggle = { [weak self] in self?.request(toggle: true) }
        item.onShown = { [weak self, weak item] in self?.show(into: item) }
        item.onHidden = { [weak self] in self?.hide() }
        card = item
        return item
    }

    private func show(into item: ControllerCardItem?) {
        isShown = true
        state = .checking
        item?.mode = .checking
        pollTimer?.invalidate()
        request(toggle: false)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            self?.request(toggle: false)
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func hide() {
        isShown = false
        pollTimer?.invalidate()
        pollTimer = nil
        card = nil
    }

    private func request(toggle: Bool) {
        guard isShown, !requestInFlight else { return }
        requestInFlight = true
        if toggle {
            card?.mode = .checking
        }
        let completion: (ControllerModeViewState) -> Void = { [weak self] state in
            guard let self else { return }
            self.requestInFlight = false
            self.state = state
            self.card?.mode = state
        }
        if toggle {
            client.toggle(completion: completion)
        } else {
            client.status(completion: completion)
        }
    }
}

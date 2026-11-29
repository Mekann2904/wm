import AppKit
import Foundation
import OverflowKit
import OverflowSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in controllerModeRules(&test) },
        { test in controllerModeSlotRules(&test) },
        { test in controllerModeItemRules(&test) },
    ]
}

private func controllerModeRules(_ test: inout SelfTest) {
    test.check(
        ControllerModeViewState.from(modeName: "desktop") == .cursor
            && ControllerModeViewState.from(modeName: "game") == .steam
            && ControllerModeViewState.from(modeName: nil) == .unavailable,
        "controller popup reflects desktop/game companion modes and unavailable state"
    )
}

private func controllerModeSlotRules(_ test: inout SelfTest) {
    let feature = Feature(context: BarContext(settings: .fixture([:], plugin: "controller-mode")))
    test.check(
        feature.makeItem(for: .section) is ControllerCardItem
            && feature.makeItem(for: .heading) == nil
            && feature.makeItem(for: .leading) == nil,
        "the controller plugin supplies a popup section and nothing for the heading or the strip"
    )
}

private func controllerModeItemRules(_ test: inout SelfTest) {
    let card = ControllerCardItem()
    card.frame = NSRect(x: 0, y: 0, width: 300, height: 58)
    var toggles = 0
    card.onToggle = { toggles += 1 }
    card.press(.left, at: NSPoint(x: 40, y: 20))
    let afterLeft = toggles
    card.press(.right, at: NSPoint(x: 40, y: 20))
    test.check(
        card.extent == 58 && afterLeft == 1 && toggles == 1,
        "a controller card is 58 pt tall and reports a left press as a toggle, not a right press"
    )
}

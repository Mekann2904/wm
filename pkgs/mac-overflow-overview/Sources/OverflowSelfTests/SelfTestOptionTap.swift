@testable import OverflowKit
import Foundation

extension SelfTest {
    mutating func optionTaps() {
        let registry = PluginTaps()
        var doubleEnabled = true
        let double = PluginTapSpec(
            count: 2,
            request: Ipc.Request(command: "launcher:double-tap"),
            isEnabled: { doubleEnabled }
        )
        let triple = PluginTapSpec(
            count: 3,
            request: Ipc.Request(command: "launcher:triple-tap"),
            isEnabled: { true }
        )
        var acceptedDouble = true
        var acceptedTriple = true
        let lines = capturedStderr {
            acceptedDouble = registry.add(double, owner: "launcher")
            acceptedTriple = registry.add(triple, owner: "launcher")
        }
        check(
            acceptedDouble && acceptedTriple && lines.isEmpty,
            "a plugin registers an option tap for 2 and for 3 without a line"
        )
        check(
            registry.request(count: 2) == double.request && registry.request(count: 3) == triple.request,
            "a registered tap count answers the request of the plugin that registered it"
        )
        doubleEnabled = false
        check(
            registry.request(count: 2) == nil && registry.request(count: 3) == triple.request,
            "a tap whose plugin reports it disabled answers nothing while the other count keeps answering"
        )
        doubleEnabled = true
        check(
            registry.request(count: 1) == nil && registry.request(count: 4) == nil,
            "an unregistered tap count answers nothing"
        )

        var acceptedZero = true
        var acceptedFour = true
        let countLines = capturedStderr {
            acceptedZero = registry.add(
                PluginTapSpec(count: 0, request: double.request, isEnabled: { true }), owner: "wallpaper"
            )
            acceptedFour = registry.add(
                PluginTapSpec(count: 4, request: double.request, isEnabled: { true }), owner: "wallpaper"
            )
        }
        check(
            !acceptedZero && !acceptedFour && registry.request(count: 1) == nil,
            "a tap count outside 2 or 3 is refused and leaves the table as it was"
        )
        check(
            countLines == [
                "[mac-overflow-overview] plugin wallpaper: option tap count 0 refused: tap counts are 2 or 3",
                "[mac-overflow-overview] plugin wallpaper: option tap count 4 refused: tap counts are 2 or 3",
            ],
            "that refusal names the owner, the count and the two counts a plugin may take"
        )

        var tookTwice = true
        let second = PluginTapSpec(
            count: 3,
            request: Ipc.Request(command: "wallpaper:toggle"),
            isEnabled: { true }
        )
        let twiceLines = capturedStderr { tookTwice = registry.add(second, owner: "wallpaper") }
        check(
            !tookTwice && registry.request(count: 3) == triple.request,
            "a second owner of a tap count is refused and the first owner keeps it"
        )
        check(
            twiceLines == [
                "[mac-overflow-overview] plugin wallpaper: option tap 3 refused: "
                    + "plugin launcher registered it first (launcher:triple-tap)",
            ],
            "that refusal names both owners and the first owner's command"
        )

        let engine = Self.isolatedEngine(config: Config(), monitors: [])
        var outside = false
        let outsideLines = capturedStderr { outside = engine.add(optionTap: double) }
        check(
            !outside && outsideLines == [
                "[mac-overflow-overview] option tap 2 refused: a plugin registers its taps while it is constructed",
            ],
            "a tap added outside the plugin's construction is refused with one line"
        )
        var inside = false
        let served = engine.serving("launcher") { () -> String? in
            inside = engine.add(optionTap: double)
            return engine.pluginBeingServed
        }
        check(
            inside && served == "launcher" && engine.pluginBeingServed == nil
                && engine.optionTaps.request(count: 2) == double.request,
            "inside engine.serving the tap is registered for that plugin, and no plugin is served afterwards"
        )
    }
}

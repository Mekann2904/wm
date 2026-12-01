@testable import WmCore
import ApplicationServices
import Foundation

extension SelfTest {
    mutating func stackingPassRules() {
        func surface(_ id: Int, tiled: Bool?, prompt: Bool = false) -> StackingPass.Surface {
            StackingPass.Surface(id: WindowId(id), pid: 1, tiled: tiled, systemPrompt: prompt)
        }
        let frontToBack = [
            surface(1, tiled: nil, prompt: true),
            surface(2, tiled: false),
            surface(3, tiled: true),
            surface(4, tiled: false),
            surface(5, tiled: nil),
            surface(6, tiled: true),
        ]
        check(
            StackingPass.raises(frontToBack, raised: 6).map(\.id) == [4, 2, 1],
            "a tiled raise lifts the floating windows and the system prompt back, back to front, and nothing else"
        )
        check(
            StackingPass.raises(frontToBack, raised: 4).map(\.id) == [2, 1],
            "raising a floating window itself keeps it on top of the other floaters"
        )
        check(
            StackingPass.raises([surface(1, tiled: true), surface(2, tiled: nil)], raised: 1).isEmpty,
            "tiled windows and strangers are left alone"
        )
        check(
            WindowCatalog.systemPromptBundleIdentifiers.contains("com.apple.accessibility.universalAccessAuthWarn"),
            "the Accessibility prompt's agent is a system prompt owner"
        )
        check(
            !WindowCatalog.systemPromptBundleIdentifiers.contains("com.apple.finder"),
            "an app is never a system prompt owner"
        )
        check(
            StackingPass.revealRaises(covers: [1, 2, 7], frontToBack: [9, 3, 1, 8, 2]) == [7, 2, 1],
            "a reveal raises the covering windows back to front in their current order, strangers first"
        )
    }
}

extension SelfTest {
    mutating func viewportDirectionRules() {
        check(
            Engine.viewportDirection(from: 1701, to: 4267) == 1 && Engine.viewportDirection(from: 4267, to: 1701) == -1,
            "a viewport that grows moves the content left, one that shrinks moves it right"
        )
        check(
            Engine.viewportDirection(from: nil, to: 1701) == 0 && Engine.viewportDirection(from: 1701, to: 1701.4) == 0,
            "a viewport without a predecessor, or one that barely moved, gives no direction"
        )
    }
}

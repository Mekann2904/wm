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
    mutating func revealMaskRules() {
        let engine = Self.isolatedEngine(config: Config(), monitors: [])
        engine.revealMasks[4] = RevealMask(subjects: [3, 7], covers: [2, 9])
        check(
            engine.revealCovers(for: 3) == [2, 9] && engine.revealCovers(for: 7) == [2, 9]
                && engine.revealCovers(for: 2).isEmpty && engine.revealCovers(for: 5).isEmpty,
            "only a window being revealed keeps covers above it; a cover or a stranger keeps none"
        )

        let monitor = Self.isolatedDisplay(941, x: 0)
        let focused = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        func fixture(_ id: WindowId) -> WindowRecord {
            WindowRecord(
                windowID: id, pid: 995_001, element: element, appElement: element,
                ownerName: "Fixture", title: "", classification: .tiled,
                frame: Box(x: 0, y: 0, width: 400, height: 700)
            )
        }
        focused.catalog.register(fixture(71))
        focused.catalog.register(fixture(72))
        let workspace = focused.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, 71, nil, policy: LayoutPolicy(visibleColumns: 1))
        focused.focusArbiter.focus(fixture(71))
        focused.revealMasks[monitor.id] = RevealMask(subjects: [71], covers: [72])
        let absorbed = focused.focusArbiter.absorbActivationEcho(72)
        check(
            absorbed && focused.focusArbiter.remainingFocusRetries == 2,
            "an activation echo while a glide reveals the focused window is absorbed without raising it again"
        )
        focused.revealMasks[monitor.id] = nil
        _ = focused.focusArbiter.absorbActivationEcho(72)
        check(
            focused.focusArbiter.remainingFocusRetries == 1,
            "the same echo outside a glide re-asserts the focus once"
        )
        let settled = Self.isolatedEngine(config: Config(), monitors: [monitor])
        settled.revealMasks[monitor.id] = RevealMask(subjects: [71], covers: [72])
        let generation = settled.publicationCoordinator.begin(on: monitor.id)
        settled.animationDidComplete(generation: generation, cancelled: true, on: monitor.id)
        check(
            settled.revealMasks[monitor.id] == nil,
            "a glide that ends, cut short or not, releases its reveal mask"
        )
    }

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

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
        let displays = [
            Box(x: 0, y: 0, width: 2560, height: 1440), Box(x: 2560, y: 0, width: 2560, height: 1440),
        ]
        let onLeft = Box(x: 200, y: 100, width: 600, height: 400)
        let onRight = Box(x: 3000, y: 100, width: 600, height: 400)
        check(
            !StackingPass.sharesDisplay(onLeft, with: onRight, monitors: displays),
            "a window on another display is not put back above a raise it never met"
        )
        check(
            StackingPass.sharesDisplay(
                onRight, with: Box(x: 2700, y: 300, width: 600, height: 400), monitors: displays),
            "a window on the same display is put back above the raise"
        )
        check(
            StackingPass.sharesDisplay(
                Box(x: 2400, y: 100, width: 300, height: 400), with: onRight, monitors: displays),
            "a window hanging past the shared edge reaches the display of the raise"
        )
        check(
            !StackingPass.sharesDisplay(
                Box(x: 2000, y: 100, width: 560, height: 400), with: onRight, monitors: displays),
            "a window that stops at the shared edge is left where it is"
        )
        check(
            StackingPass.sharesDisplay(Box(x: 0, y: 0, width: 0, height: 0), with: onRight, monitors: displays),
            "a frame with no size puts the window back"
        )
        check(
            StackingPass.sharesDisplay(nil, with: onRight, monitors: displays)
                && StackingPass.sharesDisplay(onLeft, with: onRight, monitors: []),
            "a missing frame, or no display at all, puts the window back"
        )
        check(
            WindowCatalog.systemPromptBundleIdentifiers.contains("com.apple.accessibility.universalAccessAuthWarn"),
            "the Accessibility prompt's agent is a system prompt owner"
        )
        check(
            !WindowCatalog.systemPromptBundleIdentifiers.contains("com.apple.finder"),
            "an app is never a system prompt owner"
        )
        coalescerRules()
    }

    private mutating func coalescerRules() {
        var coalescer = StackingPass.Coalescer()
        check(coalescer.admit(now: 1.000), "the first request runs at once")
        check(!coalescer.admit(now: 1.030), "a request inside the window waits")
        check(
            coalescer.settled(now: 1.040) == .wait(until: 1.060),
            "a pass that lands before the window closes waits for it")
        check(coalescer.settled(now: 1.060) == .run, "one more pass runs when the window closes")
        check(!coalescer.admit(now: 1.070), "the window opens again with that pass")
        check(coalescer.settled(now: 1.080) == .wait(until: 1.120), "and a request inside it waits again")
        check(coalescer.settled(now: 1.120) == .run, "and runs once at its close")
        check(coalescer.settled(now: 1.200) == .none, "no request, no pass")
        check(coalescer.admit(now: 1.200), "a request after the window runs at once")
        check(coalescer.settled(now: 1.210) == .none, "a lone request is served by its own pass")
    }

    /// A grid cascade lands its windows in one stack, so the engine raises the windows in the
    /// order it stacked them rather than in the order the window server happens to show them.
    mutating func theCascadeRaisesItsStackInSlotOrder() {
        let onScreen: [WindowId: pid_t] = [1: 10, 2: 11, 3: 12, 4: 13]
        let order: [WindowId] = [4, 1, 3]
        let pass = StackingPass.inOrder(order, onScreen: onScreen)
        check(
            pass.map(\.id) == order,
            "the cascade raise keeps the slot order it is given, not the window server's"
        )
        check(
            pass.map(\.pid) == [13, 10, 12],
            "every window of the pass names the process that owns it"
        )
        check(
            pass.allSatisfy { $0.tiled == nil && !$0.systemPrompt },
            "a cascade raise claims nothing about a window being tiled or a system prompt"
        )
        check(
            StackingPass.inOrder([4, 9, 1], onScreen: onScreen).map(\.id) == [4, 1],
            "a window the window server does not show is skipped"
        )
        check(
            StackingPass.inOrder([], onScreen: onScreen).isEmpty,
            "an empty stack raises nothing"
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

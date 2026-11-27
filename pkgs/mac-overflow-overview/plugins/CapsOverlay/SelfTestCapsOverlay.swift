import ApplicationServices
import Foundation
import OverflowKit
import OverflowSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in capsOverlayLadderRules(&test) },
        { test in capsOverlayLiftReleaseRules(&test) },
        { test in capsOverlayZenOwnershipRule(&test) },
        { test in capsOverlayPrefersTheKeyWindow(&test) },
        { test in capsOverlayClaimsRefuseASecondOwner(&test) },
    ]
}

private final class OverlayClaimant: LayoutExtension, InputExtension {
    func expectsNewcomer(_ record: WindowRecord) -> Bool { false }
    func interactionFrame() -> Box? { nil }
    func overlayDismissed() {}
    func holdsFocus() -> Bool { false }
    func releaseFocusHold() {}
}

func capsOverlayLadderRules(_ test: inout SelfTest) {
    test.check(
        !CapsOverlayRules.captureNeeded(heldWindow: true, frameReadable: true),
        "a live owned window needs no capture"
    )
    let readable = CapsOverlayRules.ownedWindowLadder(
        frameReadable: true, heldID: 7, ownedID: 7, misses: 2
    )
    test.check(
        readable.misses == 0 && !readable.release,
        "a readable frame clears the owned window's miss count"
    )

    test.check(
        CapsOverlayRules.captureNeeded(heldWindow: true, frameReadable: false),
        "a held owned window whose frame no longer reads goes back to the capture"
    )
    let relisted = CapsOverlayRules.ownedWindowLadder(
        frameReadable: false, heldID: 7, ownedID: 7, misses: 2
    )
    test.check(
        relisted.misses == 0 && !relisted.release,
        "a capture that lists the owned window again clears the miss count"
    )

    func closedPass(misses: Int) -> (misses: Int, release: Bool) {
        let capture = CapsOverlayRules.captureNeeded(heldWindow: true, frameReadable: false)
        let heldID: WindowId? = capture ? nil : 7
        return CapsOverlayRules.ownedWindowLadder(
            frameReadable: false, heldID: heldID, ownedID: 7, misses: misses
        )
    }
    let first = closedPass(misses: 0)
    test.check(first.misses == 1 && !first.release, "a closed owned window's first pass counts one miss")
    let second = closedPass(misses: first.misses)
    test.check(second.misses == 2 && !second.release, "a second pass counts two misses and keeps the overlay")
    let third = closedPass(misses: second.misses)
    test.check(
        third.release && third.misses == 0,
        "the third consecutive miss of a closed owned window hides the overlay and releases it"
    )

    let newcomer = CapsOverlayRules.ownedWindowLadder(
        frameReadable: false, heldID: 9, ownedID: 7, misses: 2
    )
    test.check(
        newcomer.misses == 0 && !newcomer.release,
        "a capture that settles on another window clears the miss count"
    )
}

func capsOverlayLiftReleaseRules(_ test: inout SelfTest) {
    let now = CFAbsoluteTimeGetCurrent()
    let fresh = now + 2.5
    test.check(
        CapsOverlayRules.liftWhileFresh(
            shown: true, liftAssertUntil: fresh, now: now,
            releasedThisSummon: false, overlayWindowIsFront: false
        ),
        "a fresh summon that sits behind a sibling lifts again"
    )
    test.check(
        !CapsOverlayRules.liftWhileFresh(
            shown: true, liftAssertUntil: fresh, now: now,
            releasedThisSummon: false, overlayWindowIsFront: true
        ),
        "the app's own key window needs no lift"
    )
    test.check(
        !CapsOverlayRules.liftWhileFresh(
            shown: true, liftAssertUntil: now - 1, now: now,
            releasedThisSummon: false, overlayWindowIsFront: false
        ),
        "the tick stops lifting once the assert window expired"
    )
    test.check(
        !CapsOverlayRules.liftWhileFresh(
            shown: true, liftAssertUntil: fresh, now: now,
            releasedThisSummon: true, overlayWindowIsFront: false
        ),
        "a mouse-down inside the assert window keeps the focus"
    )
}

func capsOverlayZenOwnershipRule(_ test: inout SelfTest) {
    let idle = Workspace(id: 1)
    let zen = Workspace(id: 2)
    zen.zen = WindowId(9)
    test.check(
        !CapsOverlayRules.zenOwnsSummonMonitor(workspaces: [idle, zen], activeWorkspaceID: 1),
        "a zen target on another workspace does not own the summon monitor"
    )
    test.check(
        CapsOverlayRules.zenOwnsSummonMonitor(workspaces: [idle, zen], activeWorkspaceID: 2),
        "a zen target on the active workspace owns the summon monitor"
    )
}

func capsOverlayPrefersTheKeyWindow(_ test: inout SelfTest) {
    let large = AXUIElementCreateApplication(994_013)
    let key = AXUIElementCreateApplication(994_014)
    let candidates = [
        CapsOverlayRules.SummonCandidate(
            element: large,
            id: WindowId(13),
            frame: Box(x: 0, y: 0, width: 1200, height: 800)
        ),
        CapsOverlayRules.SummonCandidate(
            element: key,
            id: WindowId(14),
            frame: Box(x: 0, y: 0, width: 800, height: 600)
        ),
    ]

    let target = CapsOverlayRules.keyWindowTarget(
        candidates: candidates,
        mainID: WindowId(14)
    )
    test.check(
        target?.id == WindowId(14) && target?.frame.width == 800,
        "the summon targets the key window, not the larger sibling"
    )

    let fallback = CapsOverlayRules.keyWindowTarget(
        candidates: candidates,
        mainID: WindowId(15)
    )
    test.check(
        fallback?.id == WindowId(13) && fallback?.frame.width == 1200,
        "a key-window id outside the candidates keeps the largest fallback"
    )

    let unread = CapsOverlayRules.keyWindowTarget(
        candidates: candidates,
        mainID: nil
    )
    test.check(
        unread?.id == WindowId(13) && unread?.frame.width == 1200,
        "an unreadable key window keeps the largest fallback"
    )
}

func capsOverlayClaimsRefuseASecondOwner(_ test: inout SelfTest) {
    let engine = Engine(
        config: Config(), monitors: [], windowList: { _ in [] }, appIsRunning: { _ in false }
    )
    let first = OverlayClaimant()
    let second = OverlayClaimant()
    test.check(engine.claim(layoutExtension: first), "the first layout claimant owns the extension")
    test.check(!engine.claim(layoutExtension: second), "a second layout claimant is refused")
}

import AppKit
import CoreGraphics
import Foundation

enum CapsOverlayRules {
    struct SummonCandidate {
        let element: AXUIElement
        let id: WindowId
        let frame: Box
    }

    static func keyDecision(enabled: Bool) -> (toggle: Bool, consume: Bool) {
        guard enabled else { return (false, false) }
        return (true, true)
    }

    static func captureNeeded(heldWindow: Bool, frameReadable: Bool) -> Bool {
        !heldWindow || !frameReadable
    }

    static func zenOwnsSummonMonitor(
        workspaces: [Workspace],
        activeWorkspaceID: Int?
    ) -> Bool {
        workspaces.first { $0.id == activeWorkspaceID }?.zen != nil
    }

    static func liftWhileFresh(
        shown: Bool,
        liftAssertUntil: CFAbsoluteTime?,
        now: CFAbsoluteTime,
        releasedThisSummon: Bool,
        overlayWindowIsFront: @autoclosure () -> Bool
    ) -> Bool {
        guard shown, !releasedThisSummon, let liftAssertUntil, now < liftAssertUntil else {
            return false
        }
        return !overlayWindowIsFront()
    }

    static func keyWindowTarget(
        candidates: [SummonCandidate],
        mainID: WindowId?
    ) -> SummonCandidate? {
        if let mainID, let key = candidates.first(where: { $0.id == mainID }) {
            return key
        }
        return candidates.max {
            $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height
        }
    }

    static func ownedWindowLadder(
        frameReadable: Bool,
        heldID: WindowId?,
        ownedID: WindowId?,
        misses: Int
    ) -> (misses: Int, release: Bool) {
        if heldID != nil { return (0, false) }
        guard ownedID != nil else { return (misses, false) }
        let next = misses + 1
        return next >= 3 ? (0, true) : (next, false)
    }
}

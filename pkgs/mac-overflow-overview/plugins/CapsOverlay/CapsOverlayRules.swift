import AppKit
import CoreGraphics
import Foundation
import OverflowKit

enum CapsOverlayRules {
    struct SummonCandidate {
        let element: AXUIElement
        let id: WindowId
        let frame: Box
    }

    static func captureNeeded(heldWindow: Bool, frameReadable: Bool) -> Bool {
        !heldWindow || !frameReadable
    }

    /// The work area less the outer gap: the box the overlay takes when it centers.
    static func overlayArea(of monitor: MonitorInfo, outerGap: Double) -> Box {
        monitor.workArea.insetBy(max(outerGap, 0))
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

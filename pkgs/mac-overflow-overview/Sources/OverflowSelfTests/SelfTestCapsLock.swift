@testable import OverflowKit
import Foundation

extension SelfTest {
    mutating func capsLockKeyPolicy() {
        let bound = InputController.capsLockDecision(chord: Ipc.Request(command: "caps-overlay:toggle"))
        check(bound.toggle && bound.consume, "Caps Lock that a plugin's chord claims toggles and consumes")
        let unclaimed = InputController.capsLockDecision(chord: nil)
        check(!unclaimed.toggle && !unclaimed.consume, "Caps Lock that no plugin's chord claims is native")
        check(
            InputController.capsCorrectionFlags(.maskAlphaShift).isEmpty,
            "correction clears a lone alpha-shift"
        )
        check(
            InputController.capsCorrectionFlags([.maskAlphaShift, .maskAlternate, .maskShift])
                == [.maskAlternate, .maskShift],
            "correction keeps non-alpha bits"
        )
    }
}

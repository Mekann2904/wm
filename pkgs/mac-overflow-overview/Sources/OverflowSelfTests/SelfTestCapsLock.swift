@testable import OverflowKit
import Foundation

extension SelfTest {
    mutating func capsLockKeyPolicy() {
        let enabled = InputController.capsLockDecision(enabled: true)
        check(enabled.toggle && enabled.consume, "enabled caps lock toggles and consumes")
        let disabled = InputController.capsLockDecision(enabled: false)
        check(!disabled.toggle && !disabled.consume, "disabled caps lock is native")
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

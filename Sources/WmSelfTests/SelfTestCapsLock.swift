@testable import WmCore
import CoreGraphics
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

    mutating func tapCallbackReturnsTheBorrowedEvent() {
        let input = InputController()
        let userInfo = Unmanaged.passUnretained(input).toOpaque()
        for type: CGEventType in [.leftMouseUp, .leftMouseDragged, .mouseMoved] {
            guard
                let event = CGEvent(
                    mouseEventSource: nil,
                    mouseType: type,
                    mouseCursorPosition: .zero,
                    mouseButton: .left
                )
            else {
                check(false, "the tap callback test creates an event of type \(type.rawValue)")
                continue
            }
            let owned = CFGetRetainCount(event)
            var passed: Unmanaged<CGEvent>?
            withExtendedLifetime(input) {
                passed = InputController.relay(type: type, event: event, userInfo: userInfo)
            }
            check(passed != nil, "an unclaimed event of type \(type.rawValue) passes through the tap")
            check(
                CFGetRetainCount(event) == owned,
                "the tap callback returns the borrowed event of type \(type.rawValue) with no reference of its own"
            )
        }
        if let event = CGEvent(source: nil) {
            check(
                InputController.relay(type: .mouseMoved, event: event, userInfo: nil) == nil,
                "a tap callback without a controller drops the event"
            )
        }
    }
}

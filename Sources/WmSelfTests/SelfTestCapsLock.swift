@testable import WmCore
import CoreGraphics
import Foundation
@testable import WmKernel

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

    mutating func heldToggleChordFiresOnce() {
        let input = InputController()
        var fired: [Ipc.Request] = []
        input.keyHandler = { fired.append($0) }
        input.keyMap = KeyMap(
            user: [
                Chord(modifiers: .command, keyCode: 48): Ipc.Request(command: "overview", args: ["toggle"]),
                Chord(modifiers: .command, keyCode: 124): Ipc.Request(command: "focus", args: ["right"]),
            ],
            plugins: PluginChords()
        )
        let userInfo = Unmanaged.passUnretained(input).toOpaque()
        func keyDown(_ keyCode: UInt16, repeat repeated: Bool) -> Unmanaged<CGEvent>? {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true) else { return nil }
            event.flags = .maskCommand
            if repeated { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
            return withExtendedLifetime(input) {
                InputController.relay(type: .keyDown, event: event, userInfo: userInfo)
            }
        }
        _ = keyDown(48, repeat: false)
        _ = keyDown(48, repeat: true)
        _ = keyDown(48, repeat: true)
        _ = keyDown(124, repeat: false)
        _ = keyDown(124, repeat: true)
        let toggles = fired.filter { $0.command == "overview" }.count
        let moves = fired.filter { $0.command == "focus" }.count
        check(toggles == 1, "a held toggle chord fires once per press (fired \(toggles))")
        check(moves == 2, "a held direction chord keeps firing while the key repeats (fired \(moves))")
        check(keyDown(48, repeat: true) == nil, "the repeat of a toggle chord is swallowed, not passed to the app")
    }
}

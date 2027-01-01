@testable import Launcher
import Carbon.HIToolbox
import Cocoa

enum KeyBindingsSelfTest {
    static func run() -> Int32 {
        var failures = 0

        func check(_ condition: Bool, _ label: String) {
            if condition {
                print("[PASS] \(label)")
            } else {
                failures += 1
                print("[FAIL] \(label)")
            }
        }

        func resolve(
            _ keyCode: Int,
            _ modifiers: NSEvent.ModifierFlags = []
        ) -> LauncherAction? {
            LauncherKeyBindings.action(keyCode: keyCode, modifiers: modifiers)
        }

        // Navigation.
        check(resolve(kVK_DownArrow) == .moveSelection(1), "Down moves selection down")
        check(resolve(kVK_UpArrow) == .moveSelection(-1), "Up moves selection up")
        check(
            resolve(kVK_PageDown) == .moveSelection(LauncherKeyBindings.pageJumpItems),
            "PageDown jumps page_jump_items"
        )

        // Launch modifiers — driven by the shared action catalog.
        check(
            resolve(kVK_Return, .shift) == .launch(.openNext),
            "shift+return resolves to openNext (keep-open)"
        )
        check(
            resolve(kVK_ANSI_KeypadEnter, .control) == .launch(.newInstance),
            "ctrl+keypad-enter resolves to newInstance"
        )
        // Regression: ctrl+alt+return is newNext and must keep the panel
        // open (the pre-catalog key path closed it).
        check(
            resolve(kVK_Return, [.control, .option]) == .launch(.newNext),
            "ctrl+alt+return resolves to newNext"
        )
        check(DesktopAppAction.newNext.keepOpen, "newNext keeps the launcher open")
        check(
            DesktopAppAction.allCases.map(\.label)
                == ["start", "open+next", "new instance", "new+next"],
            "action catalog matches upstream config order"
        )
        check(resolve(kVK_Escape) == .close, "Escape closes")

        // Pin / actions.
        check(resolve(kVK_ANSI_P, .control) == .togglePin, "ctrl+p toggles pin")
        check(resolve(kVK_ANSI_J, .option) == .showActions, "alt+j shows actions")
        check(resolve(kVK_ANSI_J, .control) == .movePin(-1), "ctrl+j pins up")
        check(resolve(kVK_ANSI_K, .control) == .movePin(1), "ctrl+k pins down")

        // Quick activation: F-keys in slot order.
        check(resolve(kVK_F1) == .quickActivate(0), "F1 activates slot 0")
        check(resolve(kVK_F5) == .quickActivate(4), "F5 activates slot 4")
        check(resolve(kVK_F12) == .quickActivate(11), "F12 activates slot 11")

        // Quick activation fallback: the digit keycodes are NOT linear —
        // regression tests for the old `keyCode - 18` arithmetic that made
        // ctrl+5/ctrl+6 hit the wrong slots.
        check(resolve(kVK_ANSI_1, .control) == .quickActivate(0), "ctrl+1 activates slot 0")
        check(resolve(kVK_ANSI_5, .control) == .quickActivate(4), "ctrl+5 activates slot 4")
        check(resolve(kVK_ANSI_6, .control) == .quickActivate(5), "ctrl+6 activates slot 5")
        check(resolve(kVK_ANSI_0, .control) == .quickActivate(9), "ctrl+0 activates slot 9")

        check(resolve(kVK_F1, [.function, .capsLock]) == .quickActivate(0), "Fn+F1 with Caps Lock activates F1")
        check(resolve(kVK_ANSI_P, [.control, .capsLock]) == .togglePin, "Caps Lock does not block pinning")
        check(resolve(kVK_F1, [.function, .command]) == nil, "Cmd+Fn+F1 does not launch a pin")
        check(resolve(kVK_ANSI_P, [.control, .function]) == nil, "Fn is not ignored on letter shortcuts")

        // Unmapped input passes through to the text field.
        check(resolve(kVK_ANSI_S) == nil, "plain characters pass through")
        check(resolve(kVK_ANSI_J) == nil, "plain j passes through")

        return Int32(failures)
    }
}

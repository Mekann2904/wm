import Carbon.HIToolbox
import Cocoa

/// Actions the launcher performs in response to a key event while the panel
/// is open. Pure data, so the key map is testable without AppKit.
enum LauncherAction: Equatable {
    case moveSelection(Int)
    case launch(DesktopAppAction)
    case quickActivate(Int)
    case togglePin
    case movePin(Int)
    case showActions
    case close
}

/// Walker's desktopapplications action catalog — a faithful port of the
/// upstream config.toml `[providers.actions] desktopapplications` section.
/// ONE table drives the footer hints, the alt+j action menu, AND the
/// Return-key mapping, so the three surfaces cannot drift apart (they
/// previously did: ctrl+alt+Return was advertised as "new+next" but the
/// key path left keepOpen=false and closed the panel).
/// Since every launch now opens a new window (see SearchPanelController.launch), the
/// new_instance actions no longer differ from start/openNext — they remain
/// as upstream-compatible key aliases whose only distinction is keepOpen.
enum DesktopAppAction: CaseIterable, Equatable {
    case start
    case openNext
    case newInstance
    case newNext

    /// Keep the launcher open and advance to the next result (after = KeepOpen).
    var keepOpen: Bool {
        switch self {
        case .start, .newInstance: false
        case .openNext, .newNext: true
        }
    }

    /// Upstream action label.
    var label: String {
        switch self {
        case .start: "start"
        case .openNext: "open+next"
        case .newInstance: "new instance"
        case .newNext: "new+next"
        }
    }

    /// Keyhint glyph shown in the footer and menu.
    var keyLabel: String {
        switch self {
        case .start: "return"
        case .openNext: "⇧ return"
        case .newInstance: "⌃ return"
        case .newNext: "⌃⌥ return"
        }
    }

    /// Resolves the action bound to a Return press with these modifiers.
    static func resolve(modifiers: NSEvent.ModifierFlags) -> DesktopAppAction {
        let mods = modifiers.intersection(.deviceIndependentFlagsMask)
        switch (mods.contains(.shift), mods.contains(.control), mods.contains(.option)) {
        case (true, _, _): return .openNext
        case (false, true, true): return .newNext
        case (false, true, false): return .newInstance
        case (false, false, _): return .start
        }
    }
}

/// Declarative Walker-style key map. All keyCodes use Carbon `kVK_`
/// constants: the raw-number switch this replaces derived the ctrl+digit
/// fallback with linear arithmetic, but keycodes are NOT linear
/// (5→23, 6→22, 9→25, 0→29…), so ctrl+5 and beyond launched the wrong slot.
enum LauncherKeyBindings {
    /// Walker's `page_jump_items` default.
    static let pageJumpItems = 10

    /// F1...F12 in quick-slot order.
    static let functionSlots: [Int] = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
        kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
    ]

    /// ctrl+1..9, ctrl+0, ctrl+-, ctrl+= fallback in quick-slot order. The
    /// fallback exists because macOS function-key rows default to hardware
    /// actions (brightness, media) that can swallow F1-F12 keyDowns.
    static let digitSlots: [Int] = [
        kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6,
        kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0, kVK_ANSI_Minus, kVK_ANSI_Equal,
    ]

    static func action(keyCode: Int, modifiers: NSEvent.ModifierFlags) -> LauncherAction? {
        let mods = modifiers.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        switch keyCode {
        case kVK_DownArrow:
            return .moveSelection(1)
        case kVK_UpArrow:
            return .moveSelection(-1)
        case kVK_PageDown:
            return .moveSelection(pageJumpItems)
        case kVK_PageUp:
            return .moveSelection(-pageJumpItems)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            return .launch(.resolve(modifiers: mods))
        case kVK_Escape:
            return .close
        case kVK_ANSI_P where mods == .control:
            return .togglePin
        case kVK_ANSI_J where mods == .option:
            // Walker's show_actions (upstream default: alt j).
            return .showActions
        case kVK_ANSI_J where mods == .control:
            // pinup alias; Walker binds ctrl n, but that fights macOS input.
            return .movePin(-1)
        case kVK_ANSI_K where mods == .control:
            // pindown alias; Walker binds ctrl m.
            return .movePin(1)
        default:
            break
        }
        if mods.subtracting(.function).isEmpty, let slot = functionSlots.firstIndex(of: keyCode) {
            return .quickActivate(slot)
        }
        if mods == .control, let slot = digitSlots.firstIndex(of: keyCode) {
            return .quickActivate(slot)
        }
        return nil
    }
}

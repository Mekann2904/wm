import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// The accessibility reads a plugin may make itself: questions to one element that need no state.
/// The kernel's lanes, timeouts and window-server queries extend this enum in WmKernel.
public enum AXKernel {
    private static let getWindowIDFromElement: (AXUIElement) -> WindowId? = {
        let path = "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices"
        guard
            let handle = dlopen(path, RTLD_LAZY),
            let symbol = dlsym(handle, "_AXUIElementGetWindow")
        else {
            FileHandle.standardError.write(Data("[wm] _AXUIElementGetWindow unavailable\n".utf8))
            return { _ in nil }
        }
        let function = unsafeBitCast(
            symbol,
            to: (@convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError).self
        )
        return { element in
            var id: UInt32 = 0
            guard function(element, &id) == .success, id != 0 else { return nil }
            return WindowId(id)
        }
    }()

    public static func windowID(of element: AXUIElement) -> WindowId? {
        getWindowIDFromElement(element)
    }

    public static func windowIDIfWindow(_ element: AXUIElement) -> WindowId? {
        windowIDIfWindow(role: stringValue(element, kAXRoleAttribute as String) ?? "", element)
    }

    package static func windowIDIfWindow(role: String, _ element: AXUIElement) -> WindowId? {
        guard role == kAXWindowRole as String else { return nil }
        return getWindowIDFromElement(element)
    }

    public static func isTrusted(prompt: Bool = false) -> Bool {
        if prompt {
            let options: CFDictionary = [
                kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true,
            ] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    public static func stringValue(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
            let value
        else { return nil }
        return value as? String
    }

    public static func elementValue(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
            let value
        else { return nil }
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    public static func elementArrayValue(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == CFArrayGetTypeID()
        else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private static let frameAttributes: CFArray = [
        kAXPositionAttribute as CFString,
        kAXSizeAttribute as CFString,
    ] as CFArray

    private static let axValueTypeID = AXValueGetTypeID()

    public static func frame(of element: AXUIElement) -> Box? {
        var rawValues: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, frameAttributes, [], &rawValues) == .success,
            let array = rawValues,
            CFArrayGetCount(array) >= 2,
            let posPtr = CFArrayGetValueAtIndex(array, 0),
            let sizePtr = CFArrayGetValueAtIndex(array, 1)
        else { return nil }
        let posRef = Unmanaged<CFTypeRef>.fromOpaque(posPtr).takeUnretainedValue()
        let sizeRef = Unmanaged<CFTypeRef>.fromOpaque(sizePtr).takeUnretainedValue()
        guard CFGetTypeID(posRef) == axValueTypeID,
            CFGetTypeID(sizeRef) == axValueTypeID
        else { return nil }
        let position = unsafeBitCast(posRef, to: AXValue.self)
        let size = unsafeBitCast(sizeRef, to: AXValue.self)
        var point = CGPoint.zero
        var cgSize = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &point),
            AXValueGetValue(size, .cgSize, &cgSize)
        else { return nil }
        return Box(x: Double(point.x), y: Double(point.y), width: Double(cgSize.width), height: Double(cgSize.height))
    }

    /// The window an app reports as focused, by its identifier.
    public static func focusedWindow(of appElement: AXUIElement) -> WindowId? {
        guard let element = elementValue(appElement, kAXFocusedWindowAttribute as String) else {
            return nil
        }
        return windowIDIfWindow(element)
    }
}

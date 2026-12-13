import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import WmCore

let kAXFullScreenAttribute = "AXFullScreen" as CFString

extension AXKernel {
    public static let queue = DispatchQueue(label: "wm.ax-coordination")

    static func windowID(_ element: AXUIElement) -> WindowId? {
        windowID(of: element)
    }

    static func windowElement(pid: pid_t, windowID target: WindowId) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        applyMessagingTimeout(appElement)
        for element in elementArrayValue(appElement, kAXWindowsAttribute as String) {
            if windowID(element) == target {
                applyMessagingTimeout(element)
                return element
            }
        }
        return nil
    }

    static func applyMessagingTimeout(
        _ element: AXUIElement,
        seconds: Float = InteractionLatencyPolicy.axMessagingTimeoutSeconds
    ) {
        AXUIElementSetMessagingTimeout(element, seconds)
    }

    static func boolValue(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
            let value
        else { return nil }
        return value as? Bool
    }

    static func isMinimized(_ element: AXUIElement) -> Bool {
        boolValue(element, kAXMinimizedAttribute as String) == true
    }

    static func hasAttribute(_ element: AXUIElement, _ attribute: String) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
    }

    static func hasMainWindowControls(_ element: AXUIElement) -> Bool {
        hasAttribute(element, kAXMinimizeButtonAttribute as String)
            && hasAttribute(element, kAXZoomButtonAttribute as String)
    }

    /// The window server's answer to a window list query; a slow one is traced,
    /// since the window server serialises them behind the writes it is applying
    /// and a caller on the main queue stalls every glide with it.
    static func windowList(
        _ options: CGWindowListOption, _ relativeTo: CGWindowID, caller: String = #function
    ) -> [CGWindowSnapshot]? {
        let startedAt = CFAbsoluteTimeGetCurrent()
        guard let raw = CGWindowListCopyWindowInfo(options, relativeTo) else { return nil }
        let parsed = WindowList.parse(raw)
        let elapsed = CFAbsoluteTimeGetCurrent() - startedAt
        if elapsed > 0.02 {
            Trace.log(
                "window list slow caller=\(caller) windows=\(parsed.count) main=\(Thread.isMainThread) \(Trace.ms(startedAt))"
            )
        }
        return parsed
    }

    static func windowServerInfo(
        _ id: WindowId, caller: String = #function
    ) -> (bounds: Box, ownerName: String, layer: Int, ownerPID: pid_t)? {
        guard
            let info = windowList([.optionIncludingWindow], CGWindowID(truncatingIfNeeded: id), caller: caller)?
                .first(where: { $0.id == id }),
            let bounds = info.bounds
        else { return nil }
        return (bounds, info.ownerName ?? "", info.layer, info.pid)
    }

    public static func windowList() -> [CGWindowSnapshot]? {
        windowList([], kCGNullWindowID)
    }

    /// Per-window queries: listing every window costs most of a millisecond on a busy desktop
    /// (177 descriptions serialized and parsed) to read back a handful of frames.
    /// (`CGWindowListCreateDescriptionFromArray` looked cheaper still but returned nothing
    /// for other apps' windows here, which left frame verification pending.)
    package static func windowServerFrames(_ ids: Set<WindowId>) -> [WindowId: Box] {
        var frames: [WindowId: Box] = [:]
        let listStartedAt = CFAbsoluteTimeGetCurrent()
        defer { Trace.log("verify probe windows=\(ids.count) \(Trace.ms(listStartedAt))") }
        for id in ids {
            guard let bounds = windowList([.optionIncludingWindow], CGWindowID(truncatingIfNeeded: id))?
                .first(where: { $0.id == id })?.bounds
            else { continue }
            frames[id] = bounds
        }
        return frames
    }

    private struct WindowServerCornerQuery {
        let connectionID: () -> Int32
        let queryWindows: (Int32, CFArray, UInt32) -> CFTypeRef?
        let copyIterator: (CFTypeRef) -> CFTypeRef?
        let advance: (CFTypeRef) -> Bool
        let cornerRadii: (CFTypeRef) -> CFArray?
    }

    private static let windowServerCornerQuery: WindowServerCornerQuery? = {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        guard let handle = dlopen(path, RTLD_LAZY) else { return nil }
        func symbol<T>(_ name: String) -> T? {
            guard let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: T.self)
        }
        guard
            let connectionID: (@convention(c) () -> Int32) = symbol("SLSMainConnectionID"),
            let queryWindows: (@convention(c) (Int32, CFArray, UInt32) -> CFTypeRef?) =
                symbol("SLSWindowQueryWindows"),
            let copyIterator: (@convention(c) (CFTypeRef) -> CFTypeRef?) =
                symbol("SLSWindowQueryResultCopyWindows"),
            let advance: (@convention(c) (CFTypeRef) -> Bool) = symbol("SLSWindowIteratorAdvance"),
            let cornerRadii: (@convention(c) (CFTypeRef) -> CFArray?) =
                symbol("SLSWindowIteratorGetCornerRadii")
        else { return nil }
        return WindowServerCornerQuery(
            connectionID: connectionID,
            queryWindows: queryWindows,
            copyIterator: copyIterator,
            advance: advance,
            cornerRadii: cornerRadii
        )
    }()

    public static func windowCornerRadius(_ id: WindowId) -> Double? {
        guard let query = windowServerCornerQuery else { return nil }
        var window = UInt32(truncatingIfNeeded: id)
        guard let number = CFNumberCreate(nil, .sInt32Type, &window) else { return nil }
        var values: [UnsafeRawPointer?] = [
            UnsafeRawPointer(Unmanaged.passUnretained(number as CFTypeRef).toOpaque())
        ]
        let list = values.withUnsafeMutableBufferPointer { buffer in
            CFArrayCreate(nil, buffer.baseAddress, buffer.count, nil)
        }
        guard
            let list,
            let queryResult = query.queryWindows(query.connectionID(), list, 0),
            let iterator = query.copyIterator(queryResult),
            query.advance(iterator),
            let radii = query.cornerRadii(iterator),
            CFArrayGetCount(radii) > 0,
            let first = CFArrayGetValueAtIndex(radii, 0)
        else { return nil }
        let firstNumber = Unmanaged<CFNumber>.fromOpaque(first).takeUnretainedValue()
        var radius = -1.0
        guard CFNumberGetValue(firstNumber, .float64Type, &radius), radius >= 0 else {
            return nil
        }
        return radius
    }

}


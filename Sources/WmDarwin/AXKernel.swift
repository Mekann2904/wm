import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import WmCore

let kAXFullScreenAttribute = "AXFullScreen" as CFString

extension AXKernel {
    public static let queue = DispatchQueue(label: "wm.ax-coordination", qos: .userInteractive)

    static func windowID(_ element: AXUIElement) -> WindowId? {
        windowID(of: element)
    }

    static func windowElement(
        pid: pid_t, windowID target: WindowId, seconds: Float
    ) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        applyMessagingTimeout(appElement, seconds: seconds)
        for element in elementArrayValue(appElement, kAXWindowsAttribute as String) {
            if windowID(element) == target {
                applyMessagingTimeout(element, seconds: seconds)
                return element
            }
        }
        return nil
    }

    static func applyMessagingTimeout(_ element: AXUIElement, seconds: Float) {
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
        frames.reserveCapacity(ids.count)
        let listStartedAt = CFAbsoluteTimeGetCurrent()
        defer { Trace.log("verify probe windows=\(ids.count) \(Trace.ms(listStartedAt))") }
        let dictTypeID = CFDictionaryGetTypeID()
        let numberTypeID = CFNumberGetTypeID()
        let numberKey = Unmanaged.passUnretained(kCGWindowNumber).toOpaque()
        let boundsKey = Unmanaged.passUnretained(kCGWindowBounds).toOpaque()
        for id in ids {
            guard let windowID = CGWindowID(exactly: id),
                let raw = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID)
            else { continue }
            let count = CFArrayGetCount(raw)
            for index in 0..<count {
                guard let entryPtr = CFArrayGetValueAtIndex(raw, index) else { continue }
                let entryRef = Unmanaged<CFTypeRef>.fromOpaque(entryPtr).takeUnretainedValue()
                guard CFGetTypeID(entryRef) == dictTypeID else { continue }
                let dict = unsafeBitCast(entryRef, to: CFDictionary.self)
                guard let idPtr = CFDictionaryGetValue(dict, numberKey) else { continue }
                let idRef = Unmanaged<CFTypeRef>.fromOpaque(idPtr).takeUnretainedValue()
                guard CFGetTypeID(idRef) == numberTypeID else { continue }
                var foundID: Int64 = 0
                guard CFNumberGetValue(unsafeBitCast(idRef, to: CFNumber.self), .sInt64Type, &foundID),
                    WindowId(bitPattern: foundID) == id
                else { continue }
                if let boundsPtr = CFDictionaryGetValue(dict, boundsKey) {
                    let boundsRef = Unmanaged<CFTypeRef>.fromOpaque(boundsPtr).takeUnretainedValue()
                    if CFGetTypeID(boundsRef) == dictTypeID {
                        var rect = CGRect.zero
                        if CGRectMakeWithDictionaryRepresentation(
                            unsafeBitCast(boundsRef, to: CFDictionary.self), &rect
                        ) {
                            frames[id] = Box(
                                x: Double(rect.origin.x),
                                y: Double(rect.origin.y),
                                width: Double(rect.size.width),
                                height: Double(rect.size.height)
                            )
                        }
                    }
                }
                break
            }
        }
        return frames
    }

    private struct WindowServerCornerQuery {
        let connectionID: () -> Int32
        let queryWindows: (Int32, CFArray, UInt32) -> Unmanaged<CFTypeRef>?
        let copyIterator: (CFTypeRef) -> Unmanaged<CFTypeRef>?
        let advance: (CFTypeRef) -> Bool
        let cornerRadii: (CFTypeRef) -> Unmanaged<CFArray>?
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
            let queryWindows: (@convention(c) (Int32, CFArray, UInt32) -> Unmanaged<CFTypeRef>?) =
                symbol("SLSWindowQueryWindows"),
            let copyIterator: (@convention(c) (CFTypeRef) -> Unmanaged<CFTypeRef>?) =
                symbol("SLSWindowQueryResultCopyWindows"),
            let advance: (@convention(c) (CFTypeRef) -> Bool) = symbol("SLSWindowIteratorAdvance"),
            let cornerRadii: (@convention(c) (CFTypeRef) -> Unmanaged<CFArray>?) =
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
        // The array retains its elements, and the pointer is all it has until then: `number` is
        // kept alive through the creation, as Swift may release it after the line above.
        var callbacks = kCFTypeArrayCallBacks
        let list = values.withUnsafeMutableBufferPointer { buffer in
            withExtendedLifetime(number) {
                CFArrayCreate(nil, buffer.baseAddress, buffer.count, &callbacks)
            }
        }
        guard
            let list,
            let queryResult = query.queryWindows(query.connectionID(), list, 0)?.takeRetainedValue(),
            let iterator = query.copyIterator(queryResult)?.takeRetainedValue(),
            query.advance(iterator),
            let radii = query.cornerRadii(iterator)?.takeRetainedValue(),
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


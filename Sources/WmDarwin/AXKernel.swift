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

    #if DEBUG
    package nonisolated(unsafe) static var windowListReader: (() -> [CGWindowSnapshot])?
    #endif

    private final class InFlightOnScreenQuery {
        let group = DispatchGroup()
        var result: [CGWindowSnapshot]?
    }

    private static let onScreenCacheLock = UnfairLock()
    private static var onScreenCache: (at: CFAbsoluteTime, windows: [CGWindowSnapshot])?
    private static var onScreenGeneration: UInt64 = 0
    private static var onScreenInFlight: InFlightOnScreenQuery?
    package static let onScreenCacheTTL: CFTimeInterval = 0.04

    /// Filters a full WindowServer listing into the equivalent on-screen non-desktop view so
    /// `WindowCatalog` scans populate the shared on-screen snapshot cache for free.
    package static func filterOnScreenNonDesktop(_ windows: [CGWindowSnapshot]) -> [CGWindowSnapshot] {
        windows.filter { $0.onScreen && $0.layer >= 0 }
    }

    /// Stores a freshly captured on-screen non-desktop snapshot into the shared cache.
    package static func publishOnScreenWindowList(
        _ windows: [CGWindowSnapshot], at timestamp: CFAbsoluteTime = CFAbsoluteTimeGetCurrent(),
        generation: UInt64? = nil
    ) {
        onScreenCacheLock.lock()
        defer { onScreenCacheLock.unlock() }
        if let generation, generation != onScreenGeneration { return }
        onScreenGeneration &+= 1
        onScreenInFlight = nil
        onScreenCache = (at: timestamp, windows: windows)
    }

    /// Returns the currently cached on-screen window list if it is still fresh within TTL.
    package static func freshCachedOnScreenWindowList(
        now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    ) -> [CGWindowSnapshot]? {
        onScreenCacheLock.lock()
        defer { onScreenCacheLock.unlock() }
        guard let cached = onScreenCache, now - cached.at < onScreenCacheTTL else { return nil }
        return cached.windows
    }

    /// Short-TTL shared on-screen window list with singleflight coalescing so concurrent
    /// subsystems (`EngineStacking`, `EngineFocus.followMouseBlocked`, `DarwinPictures`, etc.)
    /// share one WindowServer round trip and also reuse fresh full-catalog scans.
    static func cachedOnScreenWindowList(caller: String = #function) -> [CGWindowSnapshot]? {
        let now = CFAbsoluteTimeGetCurrent()
        onScreenCacheLock.lock()
        if let cached = onScreenCache, now - cached.at < onScreenCacheTTL {
            let windows = cached.windows
            onScreenCacheLock.unlock()
            Trace.Metrics.record(.wsWindowListCacheHit)
            return windows
        }
        if let existing = onScreenInFlight {
            onScreenCacheLock.unlock()
            existing.group.wait()
            Trace.Metrics.record(.wsWindowListCacheHit)
            return existing.result
        }
        let query = InFlightOnScreenQuery()
        query.group.enter()
        onScreenInFlight = query
        onScreenCacheLock.unlock()

        let fresh = windowList([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID, caller: caller)
        let finishedAt = CFAbsoluteTimeGetCurrent()
        onScreenCacheLock.lock()
        query.result = fresh
        if onScreenInFlight === query {
            onScreenInFlight = nil
            if let fresh {
                onScreenGeneration &+= 1
                onScreenCache = (at: finishedAt, windows: fresh)
            }
        }
        onScreenCacheLock.unlock()
        query.group.leave()
        return fresh
    }

    package static func invalidateOnScreenWindowListCache() {
        onScreenCacheLock.lock()
        onScreenGeneration &+= 1
        onScreenInFlight = nil
        onScreenCache = nil
        onScreenCacheLock.unlock()
    }

    /// The window server's answer to a window list query; a slow one is traced,
    /// since the window server serialises them behind the writes it is applying
    /// and a caller on the main queue stalls every glide with it.
    static func windowList(
        _ options: CGWindowListOption, _ relativeTo: CGWindowID, caller: String = #function
    ) -> [CGWindowSnapshot]? {
        let startedAt = CFAbsoluteTimeGetCurrent()
        Trace.Metrics.record(.wsWindowList)
        let generation: UInt64?
        if options.isEmpty && relativeTo == kCGNullWindowID {
            onScreenCacheLock.lock()
            generation = onScreenGeneration
            onScreenCacheLock.unlock()
        } else {
            generation = nil
        }
        func read() -> [CGWindowSnapshot]? {
            #if DEBUG
            if let reader = windowListReader { return reader() }
            #endif
            guard let raw = CGWindowListCopyWindowInfo(options, relativeTo) else { return nil }
            return WindowList.parse(raw)
        }
        guard let parsed = read() else { return nil }
        let finishedAt = CFAbsoluteTimeGetCurrent()
        if let generation {
            publishOnScreenWindowList(filterOnScreenNonDesktop(parsed), at: finishedAt, generation: generation)
        }
        let elapsed = finishedAt - startedAt
        if elapsed > 0.02 {
            logSlowWindowList(caller: caller, windows: parsed.count, startedAt: startedAt)
        }
        return parsed
    }

    static func logSlowWindowList(caller: String, windows: Int, startedAt: CFAbsoluteTime) {
        Trace.log(
            "window list slow caller=\(caller) windows=\(windows) main=\(Thread.isMainThread) \(Trace.ms(startedAt))"
        )
    }

    private static let dictTypeID = CFDictionaryGetTypeID()
    private static let numberTypeID = CFNumberGetTypeID()
    private static let stringTypeID = CFStringGetTypeID()

    static func windowServerInfo(
        _ id: WindowId, caller: String = #function
    ) -> (bounds: Box, ownerName: String, layer: Int, ownerPID: pid_t)? {
        guard let windowID = CGWindowID(exactly: id) else { return nil }
        let startedAt = CFAbsoluteTimeGetCurrent()
        Trace.Metrics.record(.wsWindowInfo)
        guard let raw = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) else { return nil }
        let elapsed = CFAbsoluteTimeGetCurrent() - startedAt
        if elapsed > 0.02 {
            logSlowWindowList(caller: caller, windows: CFArrayGetCount(raw), startedAt: startedAt)
        }
        let count = CFArrayGetCount(raw)
        let dictTypeID = Self.dictTypeID
        let numberTypeID = Self.numberTypeID
        let stringTypeID = Self.stringTypeID
        let numberKey = Unmanaged.passUnretained(kCGWindowNumber).toOpaque()
        let boundsKey = Unmanaged.passUnretained(kCGWindowBounds).toOpaque()
        let pidKey = Unmanaged.passUnretained(kCGWindowOwnerPID).toOpaque()
        let layerKey = Unmanaged.passUnretained(kCGWindowLayer).toOpaque()
        let ownerKey = Unmanaged.passUnretained(kCGWindowOwnerName).toOpaque()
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
            guard let boundsPtr = CFDictionaryGetValue(dict, boundsKey) else { return nil }
            let boundsRef = Unmanaged<CFTypeRef>.fromOpaque(boundsPtr).takeUnretainedValue()
            guard CFGetTypeID(boundsRef) == dictTypeID else { return nil }
            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(
                unsafeBitCast(boundsRef, to: CFDictionary.self), &rect
            ) else { return nil }
            var pid: pid_t = -1
            if let pidPtr = CFDictionaryGetValue(dict, pidKey) {
                let pidRef = Unmanaged<CFTypeRef>.fromOpaque(pidPtr).takeUnretainedValue()
                if CFGetTypeID(pidRef) == numberTypeID {
                    var rawPid: Int32 = -1
                    if CFNumberGetValue(unsafeBitCast(pidRef, to: CFNumber.self), .sInt32Type, &rawPid) {
                        pid = rawPid
                    }
                }
            }
            var layer = 0
            if let layerPtr = CFDictionaryGetValue(dict, layerKey) {
                let layerRef = Unmanaged<CFTypeRef>.fromOpaque(layerPtr).takeUnretainedValue()
                if CFGetTypeID(layerRef) == numberTypeID {
                    var rawLayer: Int = 0
                    if CFNumberGetValue(unsafeBitCast(layerRef, to: CFNumber.self), .longType, &rawLayer) {
                        layer = rawLayer
                    }
                }
            }
            var ownerName = ""
            if let ownerPtr = CFDictionaryGetValue(dict, ownerKey) {
                let ownerRef = Unmanaged<CFTypeRef>.fromOpaque(ownerPtr).takeUnretainedValue()
                if CFGetTypeID(ownerRef) == stringTypeID {
                    ownerName = unsafeBitCast(ownerRef, to: CFString.self) as String
                }
            }
            return (
                Box(x: Double(rect.origin.x), y: Double(rect.origin.y),
                    width: Double(rect.size.width), height: Double(rect.size.height)),
                ownerName, layer, pid
            )
        }
        return nil
    }

    public static func windowList() -> [CGWindowSnapshot]? {
        windowList([], kCGNullWindowID)
    }

    /// Reads the bounds of `ids` from the window server: a single window asks
    /// `CGWindowListCopyWindowInfo`, and a batch asks `CGWindowListCreateDescriptionFromArray`
    /// with raw `CGWindowID` values (NULL array callbacks, as CoreGraphics expects) in one IPC
    /// round trip instead of N.
    package static func windowServerFrames(_ ids: Set<WindowId>) -> [WindowId: Box] {
        guard !ids.isEmpty else { return [:] }
        var frames: [WindowId: Box] = [:]
        frames.reserveCapacity(ids.count)
        let listStartedAt = CFAbsoluteTimeGetCurrent()
        Trace.Metrics.record(.wsWindowFrames)
        defer { Trace.log("verify probe windows=\(ids.count) \(Trace.ms(listStartedAt))") }
        let dictTypeID = Self.dictTypeID
        let numberTypeID = Self.numberTypeID
        let numberKey = Unmanaged.passUnretained(kCGWindowNumber).toOpaque()
        let boundsKey = Unmanaged.passUnretained(kCGWindowBounds).toOpaque()

        func extractFrames(from raw: CFArray, matching filter: WindowId? = nil) {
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
                guard CFNumberGetValue(unsafeBitCast(idRef, to: CFNumber.self), .sInt64Type, &foundID)
                else { continue }
                let id = WindowId(bitPattern: foundID)
                if let filter, id != filter { continue }
                if filter == nil, !ids.contains(id) { continue }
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
                if filter != nil { break }
            }
        }

        if ids.count == 1, let id = ids.first {
            if let windowID = CGWindowID(exactly: id),
                let raw = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID)
            {
                extractFrames(from: raw, matching: id)
            }
            return frames
        }

        var rawIDs: [UnsafeRawPointer?] = []
        rawIDs.reserveCapacity(ids.count)
        for id in ids {
            if let windowID = CGWindowID(exactly: id), windowID != 0 {
                rawIDs.append(UnsafeRawPointer(bitPattern: Int(windowID)))
            }
        }
        if !rawIDs.isEmpty,
            let idArray = rawIDs.withUnsafeMutableBufferPointer({ buffer in
                CFArrayCreate(nil, buffer.baseAddress, buffer.count, nil)
            }),
            let raw = CGWindowListCreateDescriptionFromArray(idArray)
        {
            extractFrames(from: raw)
            return frames
        }

        for id in ids {
            guard let windowID = CGWindowID(exactly: id),
                let raw = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID)
            else { continue }
            extractFrames(from: raw, matching: id)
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


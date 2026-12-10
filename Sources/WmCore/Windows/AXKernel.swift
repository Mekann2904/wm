import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

public enum TilingMode: String, Codable {
    case tiled
    case userFloating
    case writeFailureFloating
    /// Floating because its workspace's grid is off. It is a column again when the grid comes
    /// back, and when it reaches a workspace whose grid is on.
    case gridOffFloating
}

public enum WindowClass {
    case tiled
    case floatingTracked
    case unmanaged
}

public final class WindowRecord {
    public let windowID: WindowId
    public let pid: pid_t
    public let element: AXUIElement
    public let appElement: AXUIElement
    public internal(set) var ownerName: String
    public internal(set) var title: String
    public let classification: WindowClass
    public internal(set) var tilingMode: TilingMode = .tiled
    public internal(set) var frame: Box
    public internal(set) var frameObservedAt: CFAbsoluteTime
    public internal(set) var offScreen = false
    public internal(set) var isNativeFullscreen = false
    public internal(set) var spaceID: Int?
    public internal(set) var writeFailures: Int = 0
    public let createdAt: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var cachedBundleIdentifier: String?
    private var cachedServerCornerRadius: Double??

    public var isTiled: Bool {
        classification == .tiled && tilingMode == .tiled
    }

    public var isFloating: Bool {
        classification == .floatingTracked || (classification == .tiled && tilingMode != .tiled)
    }

    public func resolvedBundleIdentifier() -> String? {
        if let cached = cachedBundleIdentifier {
            return cached.isEmpty ? nil : cached
        }
        let value = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
        cachedBundleIdentifier = value
        return value.isEmpty ? nil : value
    }

    public func serverCornerRadius() -> Double? {
        if let cached = cachedServerCornerRadius {
            return cached
        }
        let value = AXKernel.windowCornerRadius(windowID)
        cachedServerCornerRadius = .some(value)
        return value
    }

    init(
        windowID: WindowId,
        pid: pid_t,
        element: AXUIElement,
        appElement: AXUIElement,
        ownerName: String,
        title: String,
        classification: WindowClass,
        frame: Box,
        isNativeFullscreen: Bool = false
    ) {
        self.windowID = windowID
        self.pid = pid
        self.element = element
        self.appElement = appElement
        self.ownerName = ownerName
        self.title = title
        self.classification = classification
        self.frame = frame
        self.frameObservedAt = CFAbsoluteTimeGetCurrent()
        self.isNativeFullscreen = isNativeFullscreen
    }
}

let kAXFullScreenAttribute = "AXFullScreen" as CFString

public enum AXKernel {
    public static let queue = DispatchQueue(label: "wm.ax-coordination")

    final class ApplicationLane {
        let pid: pid_t
        private let dispatchQueue: DispatchQueue
        private let lifecycleLock = NSLock()
        private var acceptingWork = true

        init(pid: pid_t) {
            self.pid = pid
            dispatchQueue = DispatchQueue(
                label: "wm.ax.pid-\(pid)",
                qos: .userInteractive
            )
        }

        func async(_ work: @escaping () -> Void) {
            lifecycleLock.lock()
            if acceptingWork { dispatchQueue.async(execute: work) }
            lifecycleLock.unlock()
        }

        func asyncAfter(deadline: DispatchTime, execute workItem: DispatchWorkItem) {
            lifecycleLock.lock()
            if acceptingWork {
                dispatchQueue.asyncAfter(deadline: deadline, execute: workItem)
            } else {
                workItem.cancel()
            }
            lifecycleLock.unlock()
        }

        func sync(_ work: () -> Void) {
            dispatchQueue.sync(execute: work)
        }

        func closeAndWait() {
            lifecycleLock.lock()
            acceptingWork = false
            lifecycleLock.unlock()
            dispatchQueue.sync {}
        }
    }

    private static let applicationLanesLock = NSLock()
    private static var applicationLanes: [pid_t: ApplicationLane] = [:]
    #if DEBUG
    static func hasLiveLane(for pid: pid_t) -> Bool {
        applicationLanesLock.lock()
        defer { applicationLanesLock.unlock() }
        return applicationLanes[pid] != nil
    }
    #endif

    static func lane(for pid: pid_t) -> ApplicationLane {
        applicationLanesLock.lock()
        defer { applicationLanesLock.unlock() }
        if let existing = applicationLanes[pid] { return existing }
        let created = ApplicationLane(pid: pid)
        applicationLanes[pid] = created
        return created
    }

    static func retireLane(for pid: pid_t) {
        applicationLanesLock.lock()
        let lane = applicationLanes[pid]
        applicationLanesLock.unlock()
        guard let lane else { return }

        lane.closeAndWait()
        applicationLanesLock.lock()
        if applicationLanes[pid] === lane {
            applicationLanes[pid] = nil
        }
        applicationLanesLock.unlock()
    }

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

    static func windowIDIfWindow(role: String, _ element: AXUIElement) -> WindowId? {
        guard role == kAXWindowRole as String else { return nil }
        return getWindowIDFromElement(element)
    }

    static func windowID(_ element: AXUIElement) -> WindowId? {
        getWindowIDFromElement(element)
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
        return (value as! AXUIElement)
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

    public static func elementArrayValue(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == CFArrayGetTypeID()
        else { return [] }
        return value as? [AXUIElement] ?? []
    }

    static func hasAttribute(_ element: AXUIElement, _ attribute: String) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
    }

    static func hasMainWindowControls(_ element: AXUIElement) -> Bool {
        hasAttribute(element, kAXMinimizeButtonAttribute as String)
            && hasAttribute(element, kAXZoomButtonAttribute as String)
    }

    public struct CGWindowSnapshot {
        public let id: WindowId
        public let pid: pid_t
        public let layer: Int
        public let ownerName: String?
        public let bounds: Box?
        public let onScreen: Bool
    }

    public static func parseWindowList(_ raw: CFArray) -> [CGWindowSnapshot] {
        var snapshots: [CGWindowSnapshot] = []
        for case let dict as NSDictionary in (raw as NSArray) {
            guard let idNumber = dict.object(forKey: kCGWindowNumber) as? NSNumber
            else { continue }
            let bounds: Box?
            if let rect = dict.object(forKey: kCGWindowBounds) as? NSDictionary,
                let x = rect.object(forKey: "X") as? NSNumber,
                let y = rect.object(forKey: "Y") as? NSNumber,
                let width = rect.object(forKey: "Width") as? NSNumber,
                let height = rect.object(forKey: "Height") as? NSNumber
            {
                bounds = Box(
                    x: x.doubleValue, y: y.doubleValue,
                    width: width.doubleValue, height: height.doubleValue
                )
            } else {
                bounds = nil
            }
            snapshots.append(
                CGWindowSnapshot(
                    id: WindowId(idNumber.uintValue),
                    pid: (dict.object(forKey: kCGWindowOwnerPID) as? NSNumber)?.int32Value ?? -1,
                    layer: (dict.object(forKey: kCGWindowLayer) as? NSNumber)?.intValue ?? 0,
                    ownerName: dict.object(forKey: kCGWindowOwnerName) as? String,
                    bounds: bounds,
                    onScreen: (dict.object(forKey: kCGWindowIsOnscreen) as? NSNumber)?.boolValue ?? false
                )
            )
        }
        return snapshots
    }

    /// The window server's answer to a window list query; a slow one is traced,
    /// since the window server serialises them behind the writes it is applying
    /// and a caller on the main queue stalls every glide with it.
    static func windowList(
        _ options: CGWindowListOption, _ relativeTo: CGWindowID, caller: String = #function
    ) -> [CGWindowSnapshot]? {
        let startedAt = CFAbsoluteTimeGetCurrent()
        guard let raw = CGWindowListCopyWindowInfo(options, relativeTo) else { return nil }
        let parsed = parseWindowList(raw)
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
    static func windowServerFrames(_ ids: Set<WindowId>) -> [WindowId: Box] {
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

    struct ScreenSurface {
        let id: WindowId
        let pid: Int
        let layer: Int
        let frame: Box
    }

    static func onScreenSurfacesFrontToBack() -> [ScreenSurface] {
        guard let snapshots = windowList([.optionOnScreenOnly], kCGNullWindowID) else { return [] }
        var surfaces: [ScreenSurface] = []
        for snapshot in snapshots {
            guard let frame = snapshot.bounds, snapshot.pid >= 0 else { continue }
            surfaces.append(
                ScreenSurface(
                    id: snapshot.id,
                    pid: Int(snapshot.pid),
                    layer: snapshot.layer,
                    frame: frame
                )
            )
        }
        return surfaces
    }

    public static func frame(of element: AXUIElement) -> Box? {
        guard
            let position = value(of: element, kAXPositionAttribute as String, AXValueType.cgPoint),
            let size = value(of: element, kAXSizeAttribute as String, AXValueType.cgSize)
        else { return nil }
        var point = CGPoint.zero
        var cgSize = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &point),
            AXValueGetValue(size, .cgSize, &cgSize)
        else { return nil }
        return Box(x: Double(point.x), y: Double(point.y), width: Double(cgSize.width), height: Double(cgSize.height))
    }

    private static func value(of element: AXUIElement, _ attribute: String, _ type: AXValueType) -> AXValue? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
            let raw, CFGetTypeID(raw) == AXValueGetTypeID()
        else { return nil }
        return (raw as! AXValue)
    }
}

public enum FocusController {
    private static let focusLock = NSLock()
    private static var latestFocus: (
        record: WindowRecord, raise: Bool, generation: UInt64,
        apply: (WindowRecord, Bool) -> Void
    )?
    private static var focusGeneration: UInt64 = 0
    private static var focusTarget: (id: WindowId, pid: pid_t)?
    private static var focusHopScheduled = false

    static var livenessCheck: (pid_t) -> Bool = {
        NSRunningApplication(processIdentifier: $0) != nil
    }

    static var afterFocus: (WindowRecord) -> Void = { _ in }

    static var apply: (WindowRecord, Bool) -> Void = { record, raise in
        focus(record, raise: raise)
    }

    /// Activation goes through RunningBoard; the focused-window write goes to the
    /// app's own AX server. In flight together the write lands first (1 to 2 ms
    /// where the app answers at once), so the app comes forward with the target
    /// already key instead of keying it 10 to 20 ms later.
    private static let activateQueue = DispatchQueue(label: "wm.activate", qos: .userInteractive)

    static func focus(_ record: WindowRecord, raise: Bool) {
        let activateStart = CFAbsoluteTimeGetCurrent()
        var activated = false
        if let running = NSRunningApplication(processIdentifier: record.pid),
            !running.isActive
        {
            activated = true
            let windowID = record.windowID
            let pid = record.pid
            activateQueue.async {
                running.activate(options: [])
                Trace.log("focus activate id=\(windowID) pid=\(pid) \(Trace.ms(activateStart, CFAbsoluteTimeGetCurrent()))")
            }
        }
        let raiseStart = CFAbsoluteTimeGetCurrent()
        var raised = false
        if raise {
            AXUIElementPerformAction(record.element, kAXRaiseAction as CFString)
            raised = true
        }
        let writeStart = CFAbsoluteTimeGetCurrent()
        AXUIElementSetAttributeValue(
            record.appElement,
            kAXFocusedWindowAttribute as CFString,
            record.element
        )
        let readStart = CFAbsoluteTimeGetCurrent()
        // Chromium apps expose AXFocusedWindow as read-only and answer a write
        // with success, so the app's own report is the only evidence it moved.
        var forcedMain = false
        let reported = AXKernel.elementValue(record.appElement, kAXFocusedWindowAttribute as String)
            .flatMap { AXKernel.windowIDIfWindow($0) }
        let mainStart = CFAbsoluteTimeGetCurrent()
        if FocusController.needsMainFallback(reported: reported, target: record.windowID) {
            AXUIElementSetAttributeValue(
                record.element,
                kAXMainAttribute as CFString,
                kCFBooleanTrue
            )
            forcedMain = true
        }
        let writeEnd = CFAbsoluteTimeGetCurrent()
        afterFocus(record)
        let activateText = activated ? "async" : "skip"
        let raiseText = raised ? Trace.ms(raiseStart, writeStart) : "skip"
        let writeText = Trace.ms(writeStart, writeEnd)
        let reportedText = reported.map(String.init) ?? "nil"
        Trace.log(
            "focus apply id=\(record.windowID) pid=\(record.pid) owner=\(record.ownerName)"
                + " activate=\(activateText) raise=\(raiseText) write=\(writeText)"
                + " reported=\(reportedText) main=\(forcedMain)"
                + " set=\(Trace.ms(writeStart, readStart)) read=\(Trace.ms(readStart, mainStart))"
                + " fallback=\(Trace.ms(mainStart, writeEnd))"
        )
    }

    static func needsMainFallback(reported: WindowId?, target: WindowId) -> Bool {
        reported != target
    }

    static func focusAsync(
        _ record: WindowRecord,
        raise: Bool,
        apply: @escaping (WindowRecord, Bool) -> Void = { record, raise in
            FocusController.apply(record, raise)
        }
    ) {
        focusLock.lock()
        focusGeneration &+= 1
        latestFocus = (record, raise, focusGeneration, apply)
        focusTarget = (record.windowID, record.pid)
        let shouldHop = !focusHopScheduled
        focusHopScheduled = true
        focusLock.unlock()
        guard shouldHop else { return }
        AXKernel.queue.async {
            focusLock.lock()
            let pending = latestFocus
            latestFocus = nil
            focusHopScheduled = false
            focusLock.unlock()
            if let pending {
                guard FocusController.livenessCheck(pending.record.pid) else {
                    focusLock.lock()
                    if focusGeneration == pending.generation { focusTarget = nil }
                    focusLock.unlock()
                    return
                }
                AXKernel.lane(for: pending.record.pid).async {
                    focusLock.lock()
                    let current = focusGeneration == pending.generation
                    if current { focusTarget = nil }
                    focusLock.unlock()
                    if current { pending.apply(pending.record, pending.raise) }
                }
            }
        }
    }

    static func cancelPendingFocus(windowIDs: Set<WindowId>? = nil) {
        focusLock.lock()
        if let windowIDs, !windowIDs.contains(focusTarget?.id ?? 0) {
            focusLock.unlock()
            return
        }
        focusGeneration &+= 1
        focusTarget = nil
        latestFocus = nil
        focusLock.unlock()
    }

    static func forget(pid: pid_t) {
        focusLock.lock()
        if focusTarget?.pid == pid {
            focusGeneration &+= 1
            focusTarget = nil
            latestFocus = nil
        }
        focusLock.unlock()
    }

    public static func focusedWindow(of appElement: AXUIElement) -> WindowId? {
        guard let element = AXKernel.elementValue(appElement, kAXFocusedWindowAttribute as String) else {
            return nil
        }
        return AXKernel.windowIDIfWindow(element)
    }
}

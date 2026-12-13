import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import WmCore

let kAXFullScreenAttribute = "AXFullScreen" as CFString

extension AXKernel {
    public static let queue = DispatchQueue(label: "wm.ax-coordination")

    package final class ApplicationLane {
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

        package func async(_ work: @escaping () -> Void) {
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

        package func sync(_ work: () -> Void) {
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
    package static func hasLiveLane(for pid: pid_t) -> Bool {
        applicationLanesLock.lock()
        defer { applicationLanesLock.unlock() }
        return applicationLanes[pid] != nil
    }
    #endif

    package static func lane(for pid: pid_t) -> ApplicationLane {
        applicationLanesLock.lock()
        defer { applicationLanesLock.unlock() }
        if let existing = applicationLanes[pid] { return existing }
        let created = ApplicationLane(pid: pid)
        applicationLanes[pid] = created
        return created
    }

    package static func retireLane(for pid: pid_t) {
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

    package struct ScreenSurface {
        let id: WindowId
        let pid: Int
        let layer: Int
        let frame: Box

        package init(id: WindowId, pid: Int, layer: Int, frame: Box) {
            self.id = id
            self.pid = pid
            self.layer = layer
            self.frame = frame
        }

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

    package static var livenessCheck: (pid_t) -> Bool = {
        NSRunningApplication(processIdentifier: $0) != nil
    }

    static var afterFocus: (WindowRecord) -> Void = { _ in }

    package static var apply: (WindowRecord, Bool) -> Void = { record, raise in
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

    package static func needsMainFallback(reported: WindowId?, target: WindowId) -> Bool {
        reported != target
    }

    package static func focusAsync(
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

    package static func cancelPendingFocus(windowIDs: Set<WindowId>? = nil) {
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

}

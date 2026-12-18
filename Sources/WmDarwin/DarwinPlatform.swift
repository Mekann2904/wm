import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import WmCore
import WmKernel

/// The machine's answers to `PlatformPort`: what `AXKernel`, `SpaceSight` and AppKit read, in one place.
package final class DarwinPlatform: PlatformPort {
    package init() {}

    // The scan. `WindowScan.listing` reads the listing's half; the walk below asks each application
    // whose windows are new, on the caller's thread, and remembers what it could not resolve yet.
    private var surfaces: [WindowId: RememberedSurface] = [:]

    package func scanWindows(
        known: Set<WindowId>, frames: [WindowId: Box], floating: Set<WindowId>
    ) -> CatalogScan {
        let observedAt = CFAbsoluteTimeGetCurrent()
        guard let list = AXKernel.windowList() else {
            return CatalogScan(knownAtScanStart: known, observedAt: observedAt)
        }
        let listing = WindowScan.listing(
            list, known: known, frames: frames, remembered: surfaces, observedAt: observedAt)
        for id in listing.evicted { surfaces[id] = nil }
        var scan = listing.scan
        var addedCount = 0
        var walked = 0
        for (pid, entries) in listing.added.sorted(by: { $0.key < $1.key }) {
            let ids = Set(entries.map(\.id))
            addedCount += ids.count
            if WindowClassification.isUnmanagedProcess(pid: pid) {
                for id in ids {
                    remember(id, pid: pid, now: observedAt, cause: .unmanagedProcess)
                }
                continue
            }
            walked += 1
            var boundsFallback: [WindowId: Box] = [:]
            for entry in entries {
                if let bounds = entry.bounds { boundsFallback[entry.id] = bounds }
            }
            let appElement = WindowElements.applicationElement(pid: pid)
            var windowsRef: CFTypeRef?
            let axWindows: [AXUIElement]
            if AXUIElementCopyAttributeValue(
                appElement, kAXWindowsAttribute as CFString, &windowsRef
            ) == .success, let windowsRef {
                axWindows = windowsRef as? [AXUIElement] ?? []
            } else {
                axWindows = []
            }
            let owner = entries.first?.ownerName
                ?? AXKernel.stringValue(appElement, kAXTitleAttribute as String)
                ?? "pid \(pid)"
            var resolved = Set<WindowId>()
            for element in axWindows {
                guard let id = AXKernel.windowID(element), ids.contains(id) else { continue }
                resolved.insert(id)
                AXKernel.applyMessagingTimeout(element, seconds: InteractionLatencyPolicy.axMessagingTimeoutSeconds)
                let role = AXKernel.stringValue(element, kAXRoleAttribute as String) ?? ""
                let subrole = AXKernel.stringValue(element, kAXSubroleAttribute as String) ?? ""
                let bounds = boundsFallback[id]
                guard !WindowClassification.isNonWindowRole(role) else {
                    remember(id, pid: pid, now: observedAt, cause: .nonWindowRole(role))
                    continue
                }
                guard WindowClassification.creationReadiness(subrole: subrole, frame: bounds) else {
                    remember(id, pid: pid, now: observedAt, cause: .awaitingAX)
                    continue
                }
                var classification = WindowClassification.classify(
                    subrole: subrole, layer: listing.layers[id] ?? 0, bounds: bounds, element: element)
                Trace.log(
                    "scan classify id=\(id) pid=\(pid) owner=\(owner) subrole=\(subrole) layer=\(listing.layers[id] ?? 0) -> \(classification)"
                )
                guard classification != .unmanaged else {
                    remember(id, pid: pid, now: observedAt, cause: .unclassifiableSubrole(subrole))
                    continue
                }
                if classification == .tiled, floating.contains(id) {
                    classification = .floatingTracked
                }
                WindowElements.shared.remember(element, windowID: id, pid: pid)
                let record = WindowRecord(
                    windowID: id,
                    pid: pid,
                    ownerName: owner,
                    title: AXKernel.stringValue(element, kAXTitleAttribute as String) ?? "",
                    classification: classification,
                    frame: bounds ?? Box(),
                    isNativeFullscreen: AXKernel.boolValue(element, kAXFullScreenAttribute as String) == true
                )
                scan.discovered.append(record)
                scan.seen.insert(id)
                surfaces[id] = nil
            }
            for id in ids.subtracting(resolved) {
                remember(id, pid: pid, now: observedAt, cause: .awaitingAX)
            }
        }

        Trace.log(
            "scan diff listed=\(scan.listed?.count ?? 0) added=\(addedCount) walked=\(walked)"
                + " discovered=\(scan.discovered.count) total=\(Trace.ms(observedAt, CFAbsoluteTimeGetCurrent()))"
        )
        return scan
    }

    private func remember(
        _ id: WindowId, pid: pid_t, now: CFAbsoluteTime, cause: RememberedSurface.Cause
    ) {
        guard let existing = surfaces[id], existing.pid == pid else {
            surfaces[id] = RememberedSurface(pid: pid, cause: cause, since: now)
            return
        }
        surfaces[id] = existing.renewed(at: now, for: cause)
    }

    package var sessionIsBlind: Bool {
        SessionSight.isUnavailable(sessionDictionary: CGSessionCopyCurrentDictionary() as? [String: Any])
    }

    package var nativeSpaceSession: String? {
        NativeSpaceSession.current
    }

    package func accessibilityTrusted(prompt: Bool) -> Bool {
        AXKernel.isTrusted(prompt: prompt)
    }

    package func monitors() -> [MonitorInfo] {
        MonitorInfo.all()
    }

    package func spaceSnapshot(for monitors: [MonitorInfo]) -> SpaceSight.Snapshot? {
        SpaceSight.snapshot(monitors)
    }

    package var activeSpaceID: Int? {
        SpaceSight.activeSpaceID()
    }

    package var frontmostPID: pid_t? {
        NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    package var pointerLocation: Point? {
        let location = NSEvent.mouseLocation
        guard let primary = NSScreen.screens.first else { return nil }
        let maxY = primary.frame.origin.y + primary.frame.height
        return Point(x: Double(location.x), y: Double(maxY - location.y))
    }

    package var mouseButtonDown: Bool {
        CGEventSource.buttonState(.combinedSessionState, button: .left)
            || CGEventSource.buttonState(.combinedSessionState, button: .right)
    }

    package func isSystemPicker(pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.dock"
    }

    package func onScreenWindowList() -> [CGWindowSnapshot]? {
        AXKernel.windowList([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    }

    package func onScreenSurfacesFrontToBack() -> [ScreenSurface] {
        guard let snapshots = AXKernel.windowList([.optionOnScreenOnly], kCGNullWindowID) else { return [] }
        return snapshots.compactMap { snapshot in
            guard let frame = snapshot.bounds, snapshot.pid >= 0 else { return nil }
            return ScreenSurface(id: snapshot.id, pid: Int(snapshot.pid), layer: snapshot.layer, frame: frame)
        }
    }

    package func windowServerInfo(_ id: WindowId, caller: String = #function) -> CGWindowSnapshot? {
        guard let info = AXKernel.windowServerInfo(id, caller: caller) else { return nil }
        return CGWindowSnapshot(
            id: id, pid: info.ownerPID, layer: info.layer, ownerName: info.ownerName,
            bounds: info.bounds, onScreen: true)
    }

    package func windowServerFrames(_ ids: Set<WindowId>) -> [WindowId: Box] {
        AXKernel.windowServerFrames(ids)
    }

    package func windowCornerRadius(_ id: WindowId) -> Double? {
        AXKernel.windowCornerRadius(id)
    }

    package func title(of record: WindowRecord, then: @escaping (String?) -> Void) {
        let id = record.windowID
        let pid = record.pid
        ApplicationLane.of(pid: pid).async {
            let title = WindowElements.shared.element(windowID: id, pid: pid)
                .flatMap { AXKernel.stringValue($0, kAXTitleAttribute as String) }
            DispatchQueue.main.async { then(title) }
        }
    }

    package func isMinimized(_ record: WindowRecord, then: @escaping (Bool) -> Void) {
        let id = record.windowID
        let pid = record.pid
        ApplicationLane.of(pid: pid).async {
            let minimized = WindowElements.shared.element(windowID: id, pid: pid)
                .map { AXKernel.isMinimized($0) } ?? false
            DispatchQueue.main.async { then(minimized) }
        }
    }

    package func isNativeFullscreen(of record: WindowRecord, then: @escaping (Bool?) -> Void) {
        let id = record.windowID
        let pid = record.pid
        ApplicationLane.of(pid: pid).async {
            let answer = WindowElements.shared.element(windowID: id, pid: pid)
                .flatMap { AXKernel.boolValue($0, kAXFullScreenAttribute as String) }
            DispatchQueue.main.async { then(answer) }
        }
    }

    package func focusedWindow(of record: WindowRecord, then: @escaping (WindowId?) -> Void) {
        let pid = record.pid
        ApplicationLane.of(pid: pid).async {
            let focused = AXKernel.focusedWindow(of: WindowElements.applicationElement(pid: pid))
            DispatchQueue.main.async { then(focused) }
        }
    }

    package func isApplicationRunning(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid) != nil
    }

    package func focusedWindowID(ofApplication pid: pid_t) -> WindowId? {
        AXKernel.focusedWindow(of: WindowElements.applicationElement(pid: pid))
    }

    #if DEBUG
    /// The windows an application shows, in a suite in place of the AX read, and the Window
    /// Server's listing in place of its query.
    package nonisolated(unsafe) static var launchWindowsReader: ((AXUIElement) -> [AXUIElement])?
    package nonisolated(unsafe) static var launchListingReader: (() -> [CGWindowSnapshot]?)?
    #endif

    private static func launchWindowInfo(pid: pid_t, listed: Bool) -> [WindowId: WindowClassification.WindowInfo] {
        guard listed else { return [:] }
        #if DEBUG
        let snapshots = DarwinPlatform.launchListingReader?() ?? AXKernel.windowList([.optionAll], kCGNullWindowID, caller: "launchProbe")
        #else
        let snapshots = AXKernel.windowList([.optionAll], kCGNullWindowID, caller: "launchProbe")
        #endif
        var info: [WindowId: WindowClassification.WindowInfo] = [:]
        for window in snapshots ?? [] where window.pid == pid {
            guard let bounds = window.bounds else { continue }
            info[window.id] = (bounds, window.ownerName ?? "", window.layer, window.pid)
        }
        return info
    }

    private static func windows(of appElement: AXUIElement) -> (copied: Bool, elements: [AXUIElement]) {
        #if DEBUG
        if let reader = DarwinPlatform.launchWindowsReader { return (true, reader(appElement)) }
        #endif
        var windowsRef: CFTypeRef?
        let copied = AXUIElementCopyAttributeValue(
            appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success
        return (copied, copied ? (windowsRef as? [AXUIElement] ?? []) : [])
    }

    package func launchedWindows(ofApplication pid: pid_t, then: @escaping (LaunchScanResult) -> Void) {
        let appElement = WindowElements.applicationElement(pid: pid)
        // The scan queue is the periodic scan's alone (Dec 18): a launch probe reads on the
        // application's lane, so a slow application delays its own windows and no scan.
        ApplicationLane.of(pid: pid).async {
            let (copied, elements) = Self.windows(of: appElement)
            var drafts: [NewWindowDraft] = []
            var hasWarmup = !copied || elements.isEmpty
            // One listing of every window answers each window's bounds, owner and layer (Dec 18: a
            // query per window cost 0.8 to 1 ms each on this machine).
            let info = Self.launchWindowInfo(pid: pid, listed: !elements.isEmpty)
            for element in elements {
                switch WindowClassification.classifyCreated(element, windowInfo: { info[$0] }) {
                case .draft(let draft): drafts.append(draft)
                case .warmup: hasWarmup = true
                case .unmanaged: break
                }
            }
            let result = LaunchScanResult(drafts: drafts, needsAnotherProbe: hasWarmup)
            DispatchQueue.main.async { then(result) }
        }
    }

    package func reportedFrame(of record: WindowRecord) -> Box? {
        WindowElements.shared.element(windowID: record.windowID, pid: record.pid)
            .flatMap { AXKernel.frame(of: $0) }
    }

    package func isSystemPrompt(pid: pid_t) -> Bool {
        WindowClassification.isSystemPrompt(pid: pid)
    }

    package var permissionBrokerPath: String? {
        PermissionHost.current?.path
    }

    package func permissionMissingLine(for permission: PermissionBroker.Permission) -> String {
        PermissionHost.line(for: permission)
    }
}

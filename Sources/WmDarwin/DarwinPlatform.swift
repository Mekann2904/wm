import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import os.lock
import WmCore
import WmKernel

/// The machine's answers to `PlatformPort`: what `AXKernel`, `SpaceSight` and AppKit read, in one place.
package final class DarwinPlatform: PlatformPort {
    package init() {
        _ = Self.frontmostObserver
        _ = Self.sessionInvalidationObservers
    }

    // The scan. `WindowScan.listing` reads the listing's half; the walk below asks each application
    // whose windows are new, on the caller's thread, and remembers what it could not resolve yet.
    private var surfaces: [WindowId: RememberedSurface] = [:]

    private static let scanAttributes: CFArray = [
        kAXRoleAttribute as CFString,
        kAXSubroleAttribute as CFString,
        kAXTitleAttribute as CFString,
        kAXFullScreenAttribute as CFString,
    ] as CFArray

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
        var toWalk: [(pid: pid_t, entries: [CGWindowSnapshot], ids: Set<WindowId>)] = []
        let sortedAdded = listing.added.sorted(by: { $0.key < $1.key })
        toWalk.reserveCapacity(sortedAdded.count)
        for (pid, entries) in sortedAdded {
            let ids = Set(entries.map(\.id))
            addedCount += ids.count
            if WindowClassification.isUnmanagedProcess(pid: pid) {
                for id in ids {
                    remember(id, pid: pid, now: observedAt, cause: .unmanagedProcess)
                }
                continue
            }
            toWalk.append((pid: pid, entries: entries, ids: ids))
        }
        walked = toWalk.count

        struct WalkOutcome {
            var discovered: [WindowRecord] = []
            var seen: [WindowId] = []
            var remembered: [(WindowId, RememberedSurface.Cause)] = []
        }

        let layers = listing.layers
        let scanAttributes = Self.scanAttributes
        func walkProcess(_ item: (pid: pid_t, entries: [CGWindowSnapshot], ids: Set<WindowId>)) -> WalkOutcome {
            let pid = item.pid
            let entries = item.entries
            let ids = item.ids
            var outcome = WalkOutcome()
            var boundsFallback: [WindowId: Box] = [:]
            for entry in entries {
                if let bounds = entry.bounds { boundsFallback[entry.id] = bounds }
            }
            let steam = WindowClassification.wineProcess(pid: pid) == .steam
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
                var rawValues: CFArray?
                let values: [AnyObject]? =
                    AXUIElementCopyMultipleAttributeValues(element, scanAttributes, [], &rawValues) == .success
                    ? (rawValues as? [AnyObject])
                    : nil
                let role = (values.flatMap { $0.count > 0 ? $0[0] as? String : nil }) ?? ""
                let rawSubrole = (values.flatMap { $0.count > 1 ? $0[1] as? String : nil }) ?? ""
                let title = (values.flatMap { $0.count > 2 ? $0[2] as? String : nil }) ?? ""
                let subrole = WindowClassification.layoutSubrole(rawSubrole, title: title, steam: steam)
                let isNativeFullscreen = (values.flatMap { $0.count > 3 ? $0[3] as? Bool : nil }) == true
                let bounds = boundsFallback[id]
                guard !WindowClassification.isNonWindowRole(role) else {
                    outcome.remembered.append((id, steam ? .awaitingAX : .nonWindowRole(role)))
                    continue
                }
                guard WindowClassification.creationReadiness(subrole: subrole, frame: bounds) else {
                    outcome.remembered.append((id, .awaitingAX))
                    continue
                }
                if steam && !WindowClassification.canManageSteamWindow(element, subrole: subrole) {
                    outcome.remembered.append((id, .awaitingAX))
                    continue
                }
                var classification = WindowClassification.classify(
                    subrole: subrole, layer: layers[id] ?? 0, bounds: bounds, element: element)
                Trace.log(
                    "scan classify id=\(id) pid=\(pid) owner=\(owner) subrole=\(subrole) layer=\(layers[id] ?? 0) -> \(classification)"
                )
                guard classification != .unmanaged else {
                    outcome.remembered.append((id, .unclassifiableSubrole(subrole)))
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
                    title: title,
                    classification: classification,
                    frame: bounds ?? Box(),
                    isNativeFullscreen: isNativeFullscreen,
                    sizing: classification == .tiled ? WindowClassification.sizing(element, steam: steam, title: title) : .standard
                )
                outcome.discovered.append(record)
                outcome.seen.append(id)
            }
            for id in ids.subtracting(resolved) {
                outcome.remembered.append((id, .awaitingAX))
            }
            return outcome
        }

        if toWalk.count == 1 {
            let item = toWalk[0]
            let outcome = walkProcess(item)
            for record in outcome.discovered { scan.discovered.append(record) }
            for id in outcome.seen {
                scan.seen.insert(id)
                surfaces[id] = nil
            }
            for (id, cause) in outcome.remembered {
                remember(id, pid: item.pid, now: observedAt, cause: cause)
            }
        } else if toWalk.count > 1 {
            // Walk distinct processes in parallel so cold scans and periodic re-probes do not
            // serialize 20x per-process AX timeouts on the scan queue.
            let results = UnsafeMutablePointer<WalkOutcome?>.allocate(capacity: toWalk.count)
            results.initialize(repeating: nil, count: toWalk.count)
            defer {
                results.deinitialize(count: toWalk.count)
                results.deallocate()
            }
            DispatchQueue.concurrentPerform(iterations: toWalk.count) { index in
                results[index] = walkProcess(toWalk[index])
            }
            for index in 0..<toWalk.count {
                guard let outcome = results[index] else { continue }
                let pid = toWalk[index].pid
                for record in outcome.discovered { scan.discovered.append(record) }
                for id in outcome.seen {
                    scan.seen.insert(id)
                    surfaces[id] = nil
                }
                for (id, cause) in outcome.remembered {
                    remember(id, pid: pid, now: observedAt, cause: cause)
                }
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

    private final class SessionMemoLock {
        private final class Storage: ManagedBuffer<Void, os_unfair_lock> {
            deinit { _ = withUnsafeMutablePointerToElements { $0.deinitialize(count: 1) } }
        }
        private let storage: Storage
        init() {
            let buffer = Storage.create(minimumCapacity: 1) { _ in () }
            buffer.withUnsafeMutablePointerToElements { $0.initialize(to: os_unfair_lock()) }
            storage = unsafeDowncast(buffer, to: Storage.self)
        }
        @inline(__always) func lock() { storage.withUnsafeMutablePointerToElements { os_unfair_lock_lock($0) } }
        @inline(__always) func unlock() { storage.withUnsafeMutablePointerToElements { os_unfair_lock_unlock($0) } }
    }

    private static let sessionMemoTTLNs: UInt64 = 5_000_000_000
    private static let sessionMemoLock = SessionMemoLock()
    private static var sessionMemo: (atNs: UInt64, blind: Bool)?
    private static var sessionMemoGeneration = 0
    private static let sessionInvalidationObservers: [NSObjectProtocol] = {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let workspaceNames: [Notification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ]
        var tokens: [NSObjectProtocol] = []
        tokens.reserveCapacity(workspaceNames.count + 2)
        for name in workspaceNames {
            tokens.append(workspaceCenter.addObserver(forName: name, object: nil, queue: nil) { _ in
                DarwinPlatform.invalidateSessionMemo()
            })
        }
        let distributedCenter = DistributedNotificationCenter.default()
        for raw in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            tokens.append(distributedCenter.addObserver(forName: Notification.Name(raw), object: nil, queue: nil) { _ in
                DarwinPlatform.invalidateSessionMemo()
            })
        }
        return tokens
    }()

    package static func invalidateSessionMemo() {
        sessionMemoLock.lock()
        sessionMemo = nil
        sessionMemoGeneration &+= 1
        sessionMemoLock.unlock()
    }

    package var sessionIsBlind: Bool {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        Self.sessionMemoLock.lock()
        if let cached = Self.sessionMemo, nowNs &- cached.atNs < Self.sessionMemoTTLNs {
            let blind = cached.blind
            Self.sessionMemoLock.unlock()
            return blind
        }
        let generation = Self.sessionMemoGeneration
        Self.sessionMemoLock.unlock()
        let blind = SessionSight.isUnavailable(cfDictionary: CGSessionCopyCurrentDictionary())
        let finishedNs = DispatchTime.now().uptimeNanoseconds
        Self.sessionMemoLock.lock()
        if Self.sessionMemoGeneration == generation {
            Self.sessionMemo = (finishedNs, blind)
        }
        Self.sessionMemoLock.unlock()
        return blind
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

    private static let frontmostLock = SessionMemoLock()
    private static let frontmostObserver: NSKeyValueObservation =
        NSWorkspace.shared.observe(\.frontmostApplication, options: [.initial]) { _, _ in }
    private static weak var cachedFrontmostApp: NSRunningApplication?
    private static var cachedFrontmostPID: pid_t = 0

    package var frontmostPID: pid_t? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        Self.frontmostLock.lock()
        if Self.cachedFrontmostApp === app {
            let pid = Self.cachedFrontmostPID
            Self.frontmostLock.unlock()
            return pid
        }
        Self.frontmostLock.unlock()
        let pid = app.processIdentifier
        if pid > 0 {
            Self.frontmostLock.lock()
            Self.cachedFrontmostApp = app
            Self.cachedFrontmostPID = pid
            Self.frontmostLock.unlock()
        }
        return pid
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
        AXKernel.cachedOnScreenWindowList(caller: #function)
    }

    package func onScreenSurfacesFrontToBack() -> [ScreenSurface] {
        guard let windows = AXKernel.cachedOnScreenWindowList(caller: #function) else { return [] }
        var result: [ScreenSurface] = []
        result.reserveCapacity(windows.count)
        for window in windows {
            guard let bounds = window.bounds, window.pid >= 0 else { continue }
            result.append(
                ScreenSurface(
                    id: window.id,
                    pid: Int(window.pid),
                    layer: window.layer,
                    frame: bounds
                )
            )
        }
        return result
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

    private static let keepAliveBundleIdentifiers: Set<String> = [
        "com.apple.finder",
    ]

    package func applicationWindowIDs(ofApplication pid: pid_t) -> Set<WindowId>? {
        let appElement = WindowElements.applicationElement(pid: pid)
        let (copied, elements) = Self.windows(of: appElement)
        guard copied else { return nil }
        let steam = WindowClassification.wineProcess(pid: pid) == .steam
        var result: Set<WindowId> = []
        for element in elements {
            let values = WindowClassification.read(element, [
                kAXRoleAttribute as String,
                kAXSubroleAttribute as String,
                kAXTitleAttribute as String,
            ])
            let role = values[0] ?? ""
            if WindowClassification.isNonWindowRole(role) { continue }
            let rawSubrole = values[1] ?? ""
            let subrole = WindowClassification.layoutSubrole(rawSubrole, title: values[2], steam: steam)
            guard WindowClassification.isCandidateSubrole(subrole) else { continue }
            if subrole == kAXDialogSubrole,
                let frame = AXKernel.frame(of: element),
                WindowClassification.isThemeWidgetControlMirror(
                    subrole: subrole, bounds: frame, childBundleIdentifiers: [])
            {
                continue
            }
            if let id = AXKernel.windowIDIfWindow(role: role, element) {
                result.insert(id)
            }
        }
        return result
    }

    package func canTerminateOnLastWindowClose(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        guard app.activationPolicy == .regular else { return false }
        if let bundleID = app.bundleIdentifier, Self.keepAliveBundleIdentifiers.contains(bundleID) {
            return false
        }
        return true
    }

    #if DEBUG
    /// The windows an application shows, in a suite in place of the AX read.
    package nonisolated(unsafe) static var launchWindowsReader: ((AXUIElement) -> [AXUIElement])?
    #endif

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
            // The Window Server is asked per window: a query costs 110 to 180 us warm, and a
            // listing of every window that would answer them all costs 3.8 to 4.6 ms (Dec 18).
            for element in elements {
                switch WindowClassification.classifyCreated(element) {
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

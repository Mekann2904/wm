import AppKit
import CoreGraphics
import Foundation
import OverflowKit

final class CapsOverlayController: LayoutExtension, InputExtension {
    private unowned let host: any PluginHost
    private var settings: CapsOverlaySettings
    private(set) var shown = false
    private var windowID: WindowId?
    private var windowFrame: Box?
    private var windowElement: AXUIElement?
    private var tickTimer: Timer?
    private var launchAttempts = 0
    private var launchTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var ownedWindowID: WindowId?
    private var retreatMonitorID: MonitorId?

    static func persistedOwnerPlausible(_ id: WindowId, bundleIdentifier: String) -> Bool {
        guard
            let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first
        else { return false }
        guard
            let raw = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(truncatingIfNeeded: id))
        else { return true }
        let listing = AXKernel.parseWindowList(raw).first { $0.id == id }
        guard let listing else { return true }
        return listing.pid == app.processIdentifier
    }
    private var summoning = false
    private var summonExclusions: Set<WindowId> = []
    private var lastDedicatedLaunchAt: CFAbsoluteTime?
    private var liftAssertUntil: CFAbsoluteTime?
    private var holdingFocus = false
    private var releasedThisSummon = false
    private var ownedMissCount = 0
    private var centeringPending = false
    private var outerGap: Double

    init(host: any PluginHost, settings: CapsOverlaySettings, outerGap: Double) {
        self.host = host
        self.outerGap = outerGap
        self.settings = settings
        if let persisted = loadPersistedOwnership() {
            if Self.persistedOwnerPlausible(persisted, bundleIdentifier: settings.bundleIdentifier) {
                ownedWindowID = persisted
                floatAlone(persisted)
                OverlayLog.write("restored ownership id=\(persisted)")
            } else {
                releasePersistedOwnership()
                OverlayLog.write("dropped stale ownership id=\(persisted)")
            }
        }
    }

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            center.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] note in
                self?.appTerminated(note)
            }
        )
    }

    func stop() {
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        endShow()
    }

    func refresh(settings: CapsOverlaySettings, outerGap: Double) {
        self.outerGap = outerGap
        let bundleChanged = settings.bundleIdentifier != self.settings.bundleIdentifier
        self.settings = settings
        if bundleChanged, ownedWindowID != nil {
            summoning = false
            summonExclusions = []
            releaseOwnedWindow()
            if shown { clearWindow() }
        }
    }

    func toggle() {
        shown ? hide() : show()
    }

    func show() {
        releasedThisSummon = false
        guard let app = targetApp() else {
            launch()
            return
        }
        let summonMonitor = targetMonitor()
        if solitaryOwnsSummonMonitor() {
            host.releaseSolitaryLayoutPins()
        }
        shown = true
        centeringPending = true
        app.unhide()
        if ownedWindowID == nil {
            adoptPersistedDedicatedWindow(pid: app.processIdentifier)
        }
        if let owned = ownedWindowID {
            captureWindow(pid: app.processIdentifier)
            if windowID == owned {
                liftAssertUntil = CFAbsoluteTimeGetCurrent() + 2.5
                settle()
                activate()
                armTick()
                OverlayLog.write("show id=\(windowID.map(String.init) ?? "nil")")
                return
            }
            OverlayLog.write("show pending id=\(owned)")
            ownedMissCount = 0
            liftAssertUntil = CFAbsoluteTimeGetCurrent() + 2.5
            settle()
            activate()
            armTick()
            return
        }
        summonDedicatedWindow(pid: app.processIdentifier)
    }

    func hide() {
        parkDedicatedWindow()
        endShow()
        OverlayLog.write("hide")
    }

    private func endShow() {
        shown = false
        centeringPending = false
        summoning = false
        summonExclusions = []
        cancelLaunch()
        host.setOverlayRetreat(on: false, monitorID: retreatMonitorID ?? targetMonitor().id)
        retreatMonitorID = nil
        liftAssertUntil = nil
        holdingFocus = false
        releasedThisSummon = false
        clearWindow()
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func publishFrame(_ frame: Box) {
        if let id = windowID, host.records[id] != nil {
            host.applyFrame(id, frame, on: nil, forceSize: false)
        } else if let element = windowElement {
            _ = applyFrame(frame, to: element)
        }
    }

    private func parkDedicatedWindow() {
        let monitor = targetMonitor()
        if let id = windowID, let record = host.records[id] {
            host.applyFrame(
                id,
                host.parkFrame(for: record, monitor: monitor, corner: .bottomRight),
                on: nil,
                forceSize: false
            )
        } else if let element = windowElement, let frame = windowFrame {
            _ = applyFrame(
                host.parkFrame(windowSize: (frame.width, frame.height), monitor: monitor, corner: .bottomRight),
                to: element
            )
        }
    }

    private func cancelLaunch() {
        launchTimer?.invalidate()
        launchTimer = nil
    }

    func holdsFocus() -> Bool {
        shown && holdingFocus
    }

    func releaseFocusHold() {
        holdingFocus = false
        releasedThisSummon = true
    }

    func activate() {
        guard let app = targetApp(), let element = windowElement else { return }
        liftWindow(app: app, element: element)
    }

    private func liftWindow(app: NSRunningApplication, element: AXUIElement) {
        holdingFocus = true
        app.activate(options: [])
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(
            appElement,
            kAXFocusedWindowAttribute as CFString,
            element
        )
    }

    private func assertLiftWhileFresh() {
        guard let app = targetApp(), let element = windowElement,
            CapsOverlayRules.liftWhileFresh(
                shown: shown,
                liftAssertUntil: liftAssertUntil,
                now: CFAbsoluteTimeGetCurrent(),
                releasedThisSummon: releasedThisSummon,
                overlayWindowIsFront: overlayWindowIsFront()
            )
        else { return }
        liftWindow(app: app, element: element)
    }

    var statusDescription: String {
        if !shown { return "hidden" }
        return appIsActive() ? "shown active" : "shown inactive"
    }

    private func targetApp() -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == settings.bundleIdentifier
        }
    }

    private func appIsActive() -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            == settings.bundleIdentifier
    }

    private func overlayWindowIsFront() -> Bool {
        guard appIsActive(), let app = targetApp(), let id = windowID else { return false }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        return FocusController.focusedWindow(of: appElement) == id
    }

    /// A solitary pin on the summon monitor's active workspace owns the monitor.
    private func solitaryOwnsSummonMonitor() -> Bool {
        let monitor = targetMonitor()
        guard let index = host.activeWorkspaceIndex(for: monitor.id) else { return false }
        return host.layoutPin(monitor: monitor.id, workspaceIndex: index)?.solitary == true
    }

    private func targetMonitor() -> MonitorInfo {
        if let id = host.focusedWindowID,
            let frame = host.records[id]?.frame
        {
            let center = Point(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
            if let monitor = host.monitors.first(where: { $0.frame.contains(center) }) {
                return monitor
            }
        }
        return host.monitors.first
            ?? MonitorInfo(id: 0, workArea: Box(), frame: Box(), backingScale: 1)
    }

    @discardableResult
    private func settle() -> Bool {
        guard let app = targetApp() else { return false }
        let held = windowElement != nil && windowID != nil
        let readable = windowElement.flatMap { AXKernel.frame(of: $0) } != nil
        if CapsOverlayRules.captureNeeded(heldWindow: held, frameReadable: readable) {
            captureWindow(pid: app.processIdentifier)
        }
        guard windowFrame != nil else { return false }
        claimWindow()
        if centeringPending {
            let target = CapsOverlayRules.overlayArea(of: targetMonitor(), outerGap: outerGap)
            publishFrame(target)
            windowFrame = target
            centeringPending = false
        }
        host.setOverlayRetreat(on: true, monitorID: targetMonitor().id)
        retreatMonitorID = targetMonitor().id
        return true
    }

    func overlayDismissed() {
        hide()
    }

    func expectsNewcomer(_ record: WindowRecord) -> Bool {
        guard summoning else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: settings.bundleIdentifier)
            .contains { $0.processIdentifier == record.pid }
    }

    func interactionFrame() -> Box? {
        guard shown, ownedWindowID != nil else { return nil }
        return windowFrame
    }

    private func claimWindow() {
        guard let id = windowID else { return }
        if let previous = ownedWindowID, previous != id {
            host.releaseFloatingWindow(previous)
        }
        ownedWindowID = id
        ownedMissCount = 0
        summoning = false
        summonExclusions = []
        host.claimFloatingWindow(id)
        persistOwnership()
        if let record = host.records[id], record.isTiled {
            host.detachOwnedWindow(record)
        }
    }

    private func releaseOwnedWindow() {
        let released = ownedWindowID
        ownedWindowID = nil
        releasePersistedOwnership()
        if let released { host.releaseFloatingWindow(released) }
    }

    private func floatAlone(_ id: WindowId) {
        for other in host.records.keys where other != id {
            host.releaseFloatingWindow(other)
        }
        host.claimFloatingWindow(id)
    }

    private func adoptPersistedDedicatedWindow(pid: pid_t) {
        guard let record = host.records.values.first(where: {
            $0.pid == pid && $0.tilingMode == .userFloating
        }) else { return }
        ownedWindowID = record.windowID
        OverlayLog.write("adopted persisted dedicated window id=\(record.windowID)")
    }

    private func reclaimIfTiled() {
        guard let id = windowID, let record = host.records[id], record.isTiled
        else { return }
        host.detachOwnedWindow(record)
    }

    private func captureWindow(pid: pid_t) {
        let appElement = AXUIElementCreateApplication(pid)
        let windows = AXKernel.elementArrayValue(
            appElement,
            kAXWindowsAttribute as String
        )
        var ownedElement: AXUIElement?
        var ownedFrame: Box?
        var candidates: [CapsOverlayRules.SummonCandidate] = []
        for element in windows {
            guard AXKernel.stringValue(element, kAXRoleAttribute as String) == kAXWindowRole as String,
                AXKernel.stringValue(element, kAXSubroleAttribute as String) == kAXStandardWindowSubrole as String,
                let frame = AXKernel.frame(of: element),
                let id = AXKernel.windowID(of: element),
                !host.isPanelWindow(id)
            else { continue }
            if let owned = ownedWindowID, id == owned {
                ownedElement = element
                ownedFrame = frame
                continue
            }
            guard summoning, !summonExclusions.contains(id) else { continue }
            candidates.append(
                CapsOverlayRules.SummonCandidate(element: element, id: id, frame: frame)
            )
        }
        if let ownedElement, let ownedFrame {
            windowElement = ownedElement
            windowFrame = ownedFrame
            windowID = ownedWindowID
            return
        }
        let mainWindow = AXKernel.elementValue(
            appElement,
            kAXMainWindowAttribute as String
        )
        let mainID = mainWindow.flatMap(AXKernel.windowIDIfWindow)
        let target = CapsOverlayRules.keyWindowTarget(
            candidates: candidates,
            mainID: mainID
        )
        windowElement = target?.element
        windowFrame = target?.frame
        windowID = target?.id
    }

    private func clearWindow() {
        windowElement = nil
        windowFrame = nil
        windowID = nil
    }

    private func applyFrame(_ frame: Box, to element: AXUIElement) -> Bool {
        var size = CGSize(width: frame.width, height: frame.height)
        guard let sizeValue = AXValueCreate(.cgSize, &size) else { return false }
        var point = CGPoint(x: frame.x, y: frame.y)
        guard let positionValue = AXValueCreate(.cgPoint, &point) else { return false }
        guard AXUIElementSetAttributeValue(
            element, kAXSizeAttribute as CFString, sizeValue
        ) == .success else { return false }
        return AXUIElementSetAttributeValue(
            element, kAXPositionAttribute as CFString, positionValue
        ) == .success
    }

    private func launch() {
        shown = true
        centeringPending = true
        summoning = true
        summonExclusions = []
        launchAttempts = 0
        let bundleID = settings.bundleIdentifier
        guard
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        else {
            OverlayLog.write("no application for \(bundleID)")
            hide()
            return
        }
        NSWorkspace.shared.openApplication(
            at: url,
            configuration: NSWorkspace.OpenConfiguration()
        ) { _, error in
            if let error {
                OverlayLog.write("launch failed: \(error)")
            }
        }
        OverlayLog.write("launching \(bundleID)")
        armTick()
        launchTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.pollLaunched()
        }
        RunLoop.main.add(launchTimer!, forMode: .common)
    }

    private func summonDedicatedWindow(pid: pid_t) {
        summoning = true
        summonExclusions = standardWindowIDs(pid: pid)
        let throttled = lastDedicatedLaunchAt.map { CFAbsoluteTimeGetCurrent() - $0 < 3.0 }
            ?? false
        if throttled {
            OverlayLog.write("dedicated launch throttled (baseline \(summonExclusions.count))")
        } else {
            lastDedicatedLaunchAt = CFAbsoluteTimeGetCurrent()
            let bundleID = settings.bundleIdentifier
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            let extra = settings.launchArgument
                .split(separator: " ").map(String.init)
            process.arguments = ["-n", "-b", bundleID]
                + (extra.isEmpty ? [] : ["--args"] + extra)
            OverlayLog.write(
                "launching dedicated window \(bundleID) \(extra.joined(separator: " "))"
            )
            do {
                try process.run()
            } catch {
                OverlayLog.write("dedicated launch failed: \(error.localizedDescription)")
                hide()
                return
            }
        }
        launchAttempts = 0
        armTick()
        launchTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.pollLaunched()
        }
        RunLoop.main.add(launchTimer!, forMode: .common)
    }

    private static var ownershipFileURL: URL {
        URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview/caps-overlay.json")
    }

    private struct PersistedOwnership: Codable {
        var ownedWindowID: WindowId
    }

    private func persistOwnership() {
        guard let id = ownedWindowID,
            let data = try? JSONEncoder().encode(PersistedOwnership(ownedWindowID: id))
        else { return }
        try? data.write(to: Self.ownershipFileURL)
    }

    private func loadPersistedOwnership() -> WindowId? {
        guard let data = try? Data(contentsOf: Self.ownershipFileURL),
            let parsed = try? JSONDecoder().decode(PersistedOwnership.self, from: data)
        else { return nil }
        return parsed.ownedWindowID
    }

    private func releasePersistedOwnership() {
        try? FileManager.default.removeItem(at: Self.ownershipFileURL)
    }

    private func standardWindowIDs(pid: pid_t) -> Set<WindowId> {
        let appElement = AXUIElementCreateApplication(pid)
        var ids = Set<WindowId>()
        for element in AXKernel.elementArrayValue(appElement, kAXWindowsAttribute as String) {
            guard AXKernel.stringValue(element, kAXRoleAttribute as String) == kAXWindowRole as String,
                AXKernel.stringValue(element, kAXSubroleAttribute as String) == kAXStandardWindowSubrole as String,
                let id = AXKernel.windowID(of: element)
            else { continue }
            ids.insert(id)
        }
        return ids
    }

    private func pollLaunched() {
        launchAttempts += 1
        guard launchAttempts <= 20 else {
            OverlayLog.write("launch window never appeared")
            hide()
            return
        }
        guard shown else {
            cancelLaunch()
            OverlayLog.write("launch cancelled")
            return
        }
        guard settle() else { return }
        cancelLaunch()
        liftAssertUntil = CFAbsoluteTimeGetCurrent() + 2.5
        activate()
        OverlayLog.write("launched, window id=\(windowID.map(String.init) ?? "nil")")
    }

    private func armTick() {
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(tickTimer!, forMode: .common)
    }

    private func tick() {
        guard shown else { return }
        guard targetApp() != nil else {
            hide()
            return
        }
        if launchTimer == nil {
            if let element = windowElement, windowID != nil,
                let frame = AXKernel.frame(of: element)
            {
                windowFrame = frame
                ownedMissCount = CapsOverlayRules.ownedWindowLadder(
                    frameReadable: true,
                    heldID: windowID,
                    ownedID: ownedWindowID,
                    misses: ownedMissCount
                ).misses
                if centeringPending {
                    settle()
                }
                if solitaryOwnsSummonMonitor() {
                    hide()
                    return
                }
            } else {
                settle()
                let ladder = CapsOverlayRules.ownedWindowLadder(
                    frameReadable: false,
                    heldID: windowID,
                    ownedID: ownedWindowID,
                    misses: ownedMissCount
                )
                ownedMissCount = ladder.misses
                if ladder.release {
                    OverlayLog.write("owned window gone id=\(ownedWindowID!)")
                    releaseOwnedWindow()
                    hide()
                    return
                }
            }
        }
        reclaimIfTiled()
        assertLiftWhileFresh()
    }

    private func appTerminated(_ note: Notification) {
        guard
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey]
                as? NSRunningApplication,
            app.bundleIdentifier == settings.bundleIdentifier
        else { return }
        guard targetApp() == nil else { return }
        if shown {
            endShow()
        }
        releaseOwnedWindow()
        summoning = false
        summonExclusions = []
        lastDedicatedLaunchAt = nil
        OverlayLog.write("app terminated")
    }
}

private enum OverlayLog {
    static func write(_ message: String) {
        FileHandle.standardError.write(
            Data("[mac-overflow-overview] caps overlay: \(message)\n".utf8)
        )
    }
}

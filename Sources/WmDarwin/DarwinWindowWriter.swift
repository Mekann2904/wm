import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import WmCore
import WmKernel

/// The machine's answer to what the kernel asks of an application's windows: accessibility for a frame
/// write, a raise, a focus and a close, the window server for a read-back, the lane registry for the
/// application's lane.
package final class DarwinWindowWriter: WindowWriter {
    package init() {}

    /// Activation goes through RunningBoard; the focused-window write goes to the app's own AX server.
    /// In flight together the write lands first (1 to 2 ms where the app answers at once), so the app
    /// comes forward with the target already key instead of keying it 10 to 20 ms later.
    private static let activateQueue = DispatchQueue(label: "wm.activate", qos: .userInteractive)

    package func raise(_ record: WindowRecord) -> Bool {
        guard let element = WindowElements.shared.element(windowID: record.windowID, pid: record.pid) else { return false }
        Trace.Metrics.record(.axRaise)
        return AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success
    }

    package func raise(windowID: WindowId, pid: pid_t) -> Bool {
        guard let element = AXKernel.windowElement(pid: pid, windowID: windowID, seconds: InteractionLatencyPolicy.axMessagingTimeoutSeconds) else { return false }
        Trace.Metrics.record(.axRaise)
        return AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success
    }

    package func pressClose(windowID: WindowId, of pid: pid_t) -> Bool {
        let app = WindowElements.applicationElement(pid: pid)
        // The focused window is read once, and its button is the one pressed: a second read
        // could name the window the focus moved to in between.
        guard let window = AXKernel.elementValue(app, kAXFocusedWindowAttribute as String),
            AXKernel.windowIDIfWindow(window) == windowID,
            let button = AXKernel.elementValue(window, kAXCloseButtonAttribute as String)
        else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    package func terminate(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return app.terminate()
    }

    package func setAttribute(_ attribute: WriteAttribute, of record: WindowRecord, to frame: Box) -> Bool {
        let name: CFString
        let value: AXValue?
        switch attribute {
        case .size:
            if case .minimum = record.sizing, WindowClassification.wineProcess(pid: record.pid) == .steam {
                return SteamResize.shared.setSize(frame)
            }
            var size = CGSize(width: frame.width, height: frame.height)
            name = kAXSizeAttribute as CFString
            value = AXValueCreate(.cgSize, &size)
        case .position:
            var point = CGPoint(x: frame.x, y: frame.y)
            name = kAXPositionAttribute as CFString
            value = AXValueCreate(.cgPoint, &point)
        }
        guard let value else { return false }
        guard let element = WindowElements.shared.cached(windowID: record.windowID, pid: record.pid) else { return false }
        Trace.Metrics.record(attribute == .size ? .axSetSize : .axSetPosition)
        return AXUIElementSetAttributeValue(element, name, value) == .success
    }

    private static let fallbackLock = UnfairLock()
    private static var knownMainFallbackPIDs: Set<pid_t> = []
    private static var focusReadTimeouts: [pid_t: Int] = [:]
    private static var focusReadMismatches: [pid_t: Int] = [:]
    package static let softReadBackBudgetSeconds: CFTimeInterval = 0.018

    package static func forgetProcess(pid: pid_t) {
        fallbackLock.lock()
        knownMainFallbackPIDs.remove(pid)
        focusReadTimeouts[pid] = nil
        focusReadMismatches[pid] = nil
        fallbackLock.unlock()
    }

    package static func clearMainFallbackCache() {
        fallbackLock.lock()
        knownMainFallbackPIDs.removeAll()
        focusReadTimeouts.removeAll()
        focusReadMismatches.removeAll()
        fallbackLock.unlock()
    }

    /// Decides whether `pid` has proven it needs `AXMain` directly (Chromium-style read-only
    /// `AXFocusedWindow`, or repeated read timeouts) so subsequent focuses skip both the
    /// `AXFocusedWindow` write and the 20 ms read-back round trip. Requires two consecutive
    /// mismatches or two consecutive timeouts so a single transient race in a native app does
    /// not permanently demote it.
    package static func shouldPromoteMainFallback(
        reported: WindowId?,
        target: WindowId,
        priorTimeouts: Int,
        priorMismatches: Int = 0
    ) -> (promote: Bool, nextTimeouts: Int, nextMismatches: Int) {
        if reported == target { return (false, 0, 0) }
        if reported != nil {
            let nextMismatches = priorMismatches + 1
            return (nextMismatches >= 2, 0, nextMismatches)
        }
        let nextTimeouts = priorTimeouts + 1
        return (nextTimeouts >= 2, nextTimeouts, 0)
    }

    /// On a slow write, spend the next IPC on AXMain instead of a verification read.
    package static func shouldSkipVerificationReadBack(setElapsed: CFTimeInterval) -> Bool {
        setElapsed >= softReadBackBudgetSeconds
    }

    package enum FocusStrategy {
        case verifyReadBack
        case directMainFallback
    }

    package static func focusStrategy(for pid: pid_t) -> FocusStrategy {
        fallbackLock.lock()
        defer { fallbackLock.unlock() }
        return knownMainFallbackPIDs.contains(pid) ? .directMainFallback : .verifyReadBack
    }

    package static func recordFocusRead(pid: pid_t, reported: WindowId?, target: WindowId) {
        fallbackLock.lock()
        let priorTimeouts = focusReadTimeouts[pid] ?? 0
        let priorMismatches = focusReadMismatches[pid] ?? 0
        let decision = shouldPromoteMainFallback(
            reported: reported, target: target,
            priorTimeouts: priorTimeouts, priorMismatches: priorMismatches
        )
        if decision.promote {
            if knownMainFallbackPIDs.count >= 256 { knownMainFallbackPIDs.removeAll(keepingCapacity: true) }
            knownMainFallbackPIDs.insert(pid)
        }
        if decision.promote || (decision.nextTimeouts == 0 && decision.nextMismatches == 0) {
            focusReadTimeouts[pid] = nil
            focusReadMismatches[pid] = nil
        } else {
            if focusReadTimeouts.count >= 256 { focusReadTimeouts.removeAll(keepingCapacity: true) }
            if focusReadMismatches.count >= 256 { focusReadMismatches.removeAll(keepingCapacity: true) }
            focusReadTimeouts[pid] = decision.nextTimeouts == 0 ? nil : decision.nextTimeouts
            focusReadMismatches[pid] = decision.nextMismatches == 0 ? nil : decision.nextMismatches
        }
        fallbackLock.unlock()
    }

    package func setCallTimeout(_ record: WindowRecord, seconds: Double) {
        WindowElements.shared.applyTimeoutIfChanged(
            windowID: record.windowID, pid: record.pid, seconds: Float(seconds)
        )
    }

    package func probeFrames(_ ids: Set<WindowId>) -> [WindowId: Box] {
        AXKernel.windowServerFrames(ids)
    }

    package func lane(for pid: pid_t) -> ApplicationLane {
        ApplicationLane.of(pid: pid)
    }

    package func focus(_ record: WindowRecord, raise: Bool) {
        guard let window = WindowElements.shared.element(windowID: record.windowID, pid: record.pid) else { return }
        let appElement = WindowElements.applicationElement(pid: record.pid)
        let activateStart = CFAbsoluteTimeGetCurrent()
        var activated = false
        if let running = NSRunningApplication(processIdentifier: record.pid),
            !running.isActive
        {
            activated = true
            let windowID = record.windowID
            let pid = record.pid
            Self.activateQueue.async {
                running.activate(options: [])
                Trace.log("focus activate id=\(windowID) pid=\(pid) \(Trace.ms(activateStart, CFAbsoluteTimeGetCurrent()))")
            }
        }
        let writeStart = CFAbsoluteTimeGetCurrent()
        // A read-only AXFocusedWindow can return success. Matching an already-key window
        // says nothing about the next switch, so only cache the need for AXMain.
        let readStart: CFAbsoluteTime
        let reported: WindowId?
        if Self.focusStrategy(for: record.pid) == .directMainFallback {
            readStart = writeStart
            reported = nil
        } else {
            Trace.Metrics.record(.axSetFocus)
            let status = AXUIElementSetAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, window)
            readStart = CFAbsoluteTimeGetCurrent()
            if status != .success {
                reported = nil
            } else if Self.shouldSkipVerificationReadBack(setElapsed: readStart - writeStart) {
                Trace.Metrics.record(.axSkipFocusRead)
                reported = nil
            } else {
                Trace.Metrics.record(.axGetFocus)
                reported = AXKernel.elementValue(appElement, kAXFocusedWindowAttribute as String)
                    .flatMap { AXKernel.windowID($0) }
                Self.recordFocusRead(pid: record.pid, reported: reported, target: record.windowID)
            }
        }
        let mainStart = CFAbsoluteTimeGetCurrent()
        let forcedMain = Self.needsMainFallback(reported: reported, target: record.windowID)
        if forcedMain {
            Trace.Metrics.record(.axSetMain)
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        let writeEnd = CFAbsoluteTimeGetCurrent()
        let raiseStart = writeEnd
        var raised = false
        if raise {
            Trace.Metrics.record(.axRaise)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            raised = true
        } else {
            Trace.Metrics.record(.axSkipRaise)
        }
        let raiseEnd = CFAbsoluteTimeGetCurrent()
        Trace.log({
            let activateText = activated ? "async" : "skip"
            let raiseText = raised ? Trace.ms(raiseStart, raiseEnd) : "skip"
            let writeText = Trace.ms(writeStart, writeEnd)
            let reportedText = reported.map(String.init) ?? "nil"
            return "focus apply id=\(record.windowID) pid=\(record.pid) owner=\(record.ownerName)"
                + " activate=\(activateText) raise=\(raiseText) write=\(writeText)"
                + " reported=\(reportedText) main=\(forcedMain)"
                + " set=\(Trace.ms(writeStart, readStart)) read=\(Trace.ms(readStart, mainStart))"
                + " fallback=\(Trace.ms(mainStart, writeEnd))"
        }())
    }

    /// Chromium apps expose AXFocusedWindow as read-only and answer a write with success, so the app's
    /// own report is the only evidence the focused window moved; when it names another, the window is
    /// made main instead.
    package static func needsMainFallback(reported: WindowId?, target: WindowId) -> Bool {
        reported != target
    }
}

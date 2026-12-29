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
    private static var knownDirectFocusPIDs: Set<pid_t> = []
    private static var directFocusConfirmations: [pid_t: Int] = [:]
    private static var focusReadTimeouts: [pid_t: Int] = [:]
    private static var focusReadMismatches: [pid_t: Int] = [:]
    package static let softReadBackBudgetSeconds: CFTimeInterval = 0.018

    package static func forgetProcess(pid: pid_t) {
        fallbackLock.lock()
        knownMainFallbackPIDs.remove(pid)
        knownDirectFocusPIDs.remove(pid)
        directFocusConfirmations[pid] = nil
        focusReadTimeouts[pid] = nil
        focusReadMismatches[pid] = nil
        fallbackLock.unlock()
    }

    package static func clearMainFallbackCache() {
        fallbackLock.lock()
        knownMainFallbackPIDs.removeAll()
        knownDirectFocusPIDs.removeAll()
        directFocusConfirmations.removeAll()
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

    /// When the `AXFocusedWindow` write itself already succeeded but exceeded the soft latency
    /// budget, skip only the optional synchronous verification read-back so slow apps do not
    /// chain two back-to-back 20 ms IPC stalls. Never aborts a required focus write.
    package static func shouldSkipVerificationReadBack(setElapsed: CFTimeInterval) -> Bool {
        setElapsed >= softReadBackBudgetSeconds
    }

    /// Decides whether `pid` has proven that writing `AXFocusedWindow` directly moves focus
    /// without needing a synchronous read-back on every switch.
    package static func shouldPromoteDirectFocus(
        reported: WindowId?,
        target: WindowId,
        priorConfirmations: Int
    ) -> (promote: Bool, nextConfirmations: Int) {
        guard reported == target else { return (false, 0) }
        let next = priorConfirmations + 1
        return (next >= 2, next)
    }

    private enum FocusStrategy {
        case verifyReadBack
        case directMainFallback
        case directFocusSkipRead
    }

    private static func focusStrategy(for pid: pid_t) -> FocusStrategy {
        fallbackLock.lock()
        defer { fallbackLock.unlock() }
        if knownMainFallbackPIDs.contains(pid) { return .directMainFallback }
        if knownDirectFocusPIDs.contains(pid) { return .directFocusSkipRead }
        return .verifyReadBack
    }

    private static func demoteDirectFocus(pid: pid_t) {
        fallbackLock.lock()
        knownDirectFocusPIDs.remove(pid)
        directFocusConfirmations[pid] = nil
        fallbackLock.unlock()
    }

    private static func recordFocusRead(pid: pid_t, reported: WindowId?, target: WindowId) {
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
            knownDirectFocusPIDs.remove(pid)
            directFocusConfirmations[pid] = nil
            focusReadTimeouts[pid] = nil
            focusReadMismatches[pid] = nil
        } else if decision.nextTimeouts == 0 && decision.nextMismatches == 0 {
            focusReadTimeouts[pid] = nil
            focusReadMismatches[pid] = nil
            let priorConfirm = directFocusConfirmations[pid] ?? 0
            let direct = shouldPromoteDirectFocus(
                reported: reported, target: target, priorConfirmations: priorConfirm
            )
            if direct.promote {
                if knownDirectFocusPIDs.count >= 256 { knownDirectFocusPIDs.removeAll(keepingCapacity: true) }
                knownDirectFocusPIDs.insert(pid)
                directFocusConfirmations[pid] = nil
            } else {
                if directFocusConfirmations.count >= 256 { directFocusConfirmations.removeAll(keepingCapacity: true) }
                directFocusConfirmations[pid] = direct.nextConfirmations
            }
        } else {
            if focusReadTimeouts.count >= 256 { focusReadTimeouts.removeAll(keepingCapacity: true) }
            if focusReadMismatches.count >= 256 { focusReadMismatches.removeAll(keepingCapacity: true) }
            focusReadTimeouts[pid] = decision.nextTimeouts == 0 ? nil : decision.nextTimeouts
            focusReadMismatches[pid] = decision.nextMismatches == 0 ? nil : decision.nextMismatches
            directFocusConfirmations[pid] = nil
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
        // Chromium apps expose AXFocusedWindow as read-only and answer a write with success.
        // Once a process has proven it needs AXMain (consecutive mismatched reports or repeated
        // read timeouts), skip both AXFocusedWindow and the read-back and write AXMain directly.
        // Conversely, once a process has confirmed AXFocusedWindow moves focus reliably, skip the
        // read-back as long as the write itself succeeded.
        // Run the focus write BEFORE any AXRaise so keyboard input routes immediately instead of
        // waiting behind a 20+ ms WindowServer raise stall while running.activate() is in flight.
        var forcedMain = false
        let reported: WindowId?
        let readStart: CFAbsoluteTime
        let mainStart: CFAbsoluteTime
        let strategy = Self.focusStrategy(for: record.pid)
        switch strategy {
        case .directMainFallback:
            readStart = writeStart
            mainStart = writeStart
            reported = nil
            Trace.Metrics.record(.axSetMain)
            AXUIElementSetAttributeValue(
                window,
                kAXMainAttribute as CFString,
                kCFBooleanTrue
            )
            forcedMain = true
        case .directFocusSkipRead, .verifyReadBack:
            Trace.Metrics.record(.axSetFocus)
            let setStatus = AXUIElementSetAttributeValue(
                appElement,
                kAXFocusedWindowAttribute as CFString,
                window
            )
            readStart = CFAbsoluteTimeGetCurrent()
            if strategy == .directFocusSkipRead && setStatus == .success {
                Trace.Metrics.record(.axSkipFocusRead)
                reported = record.windowID
                mainStart = readStart
            } else {
                if strategy == .directFocusSkipRead {
                    Self.demoteDirectFocus(pid: record.pid)
                }
                if setStatus != .success {
                    reported = nil
                    mainStart = readStart
                    Trace.Metrics.record(.axSetMain)
                    AXUIElementSetAttributeValue(
                        window,
                        kAXMainAttribute as CFString,
                        kCFBooleanTrue
                    )
                    forcedMain = true
                } else if Self.shouldSkipVerificationReadBack(setElapsed: readStart - writeStart) {
                    Trace.Metrics.record(.axSkipFocusRead)
                    reported = nil
                    mainStart = readStart
                } else {
                    // `kAXFocusedWindowAttribute` already returns a window element; `_AXUIElementGetWindow`
                    // avoids a second AX IPC round trip for the role attribute.
                    Trace.Metrics.record(.axGetFocus)
                    reported = AXKernel.elementValue(appElement, kAXFocusedWindowAttribute as String)
                        .flatMap { AXKernel.windowID($0) }
                    Self.recordFocusRead(pid: record.pid, reported: reported, target: record.windowID)
                    mainStart = CFAbsoluteTimeGetCurrent()
                    if Self.needsMainFallback(reported: reported, target: record.windowID) {
                        Trace.Metrics.record(.axSetMain)
                        AXUIElementSetAttributeValue(
                            window,
                            kAXMainAttribute as CFString,
                            kCFBooleanTrue
                        )
                        forcedMain = true
                    }
                }
            }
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

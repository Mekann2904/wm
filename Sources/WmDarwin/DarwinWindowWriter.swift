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
        return AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success
    }

    package func raise(windowID: WindowId, pid: pid_t) -> Bool {
        guard let element = AXKernel.windowElement(pid: pid, windowID: windowID, seconds: InteractionLatencyPolicy.axMessagingTimeoutSeconds) else { return false }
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
        return AXUIElementSetAttributeValue(element, name, value) == .success
    }

    package func setCallTimeout(_ record: WindowRecord, seconds: Double) {
        guard let element = WindowElements.shared.cached(windowID: record.windowID, pid: record.pid) else { return }
        AXKernel.applyMessagingTimeout(element, seconds: Float(seconds))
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
        let raiseStart = CFAbsoluteTimeGetCurrent()
        var raised = false
        if raise {
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
            raised = true
        }
        let writeStart = CFAbsoluteTimeGetCurrent()
        AXUIElementSetAttributeValue(
            appElement,
            kAXFocusedWindowAttribute as CFString,
            window
        )
        let readStart = CFAbsoluteTimeGetCurrent()
        // Chromium apps expose AXFocusedWindow as read-only and answer a write
        // with success, so the app's own report is the only evidence it moved.
        var forcedMain = false
        let reported = AXKernel.elementValue(appElement, kAXFocusedWindowAttribute as String)
            .flatMap { AXKernel.windowIDIfWindow($0) }
        let mainStart = CFAbsoluteTimeGetCurrent()
        if Self.needsMainFallback(reported: reported, target: record.windowID) {
            AXUIElementSetAttributeValue(
                window,
                kAXMainAttribute as CFString,
                kCFBooleanTrue
            )
            forcedMain = true
        }
        let writeEnd = CFAbsoluteTimeGetCurrent()
        Trace.log({
            let activateText = activated ? "async" : "skip"
            let raiseText = raised ? Trace.ms(raiseStart, writeStart) : "skip"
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

import ApplicationServices
import Foundation
import WmCore
import WmKernel

/// The window elements the machine holds for the kernel's records, keyed by the window's id and
/// its application's pid. A record names no element; a read resolves it here.
package final class WindowElements {
    private struct Key: Hashable {
        let windowID: WindowId
        let pid: pid_t
    }

    private let lock = NSLock()
    private var elements: [Key: AXUIElement] = [:]
    private let load: (WindowId, pid_t) -> AXUIElement?

    package init(
        load: @escaping (WindowId, pid_t) -> AXUIElement? = { windowID, pid in
            AXKernel.windowElement(
                pid: pid, windowID: windowID,
                seconds: InteractionLatencyPolicy.axMessagingTimeoutSeconds)
        }
    ) {
        self.load = load
    }

    package static let shared = WindowElements()

    /// Holds `element` as the window `windowID` of the application `pid`. Every element stored
    /// carries the 20 ms messaging timeout.
    package func remember(_ element: AXUIElement, windowID: WindowId, pid: pid_t) {
        AXKernel.applyMessagingTimeout(
            element, seconds: InteractionLatencyPolicy.axMessagingTimeoutSeconds)
        lock.lock()
        elements[Key(windowID: windowID, pid: pid)] = element
        lock.unlock()
    }

    /// The held element alone: the frame path reads this and never walks for one.
    package func cached(windowID: WindowId, pid: pid_t) -> AXUIElement? {
        lock.lock()
        defer { lock.unlock() }
        return elements[Key(windowID: windowID, pid: pid)]
    }

    /// The held element, or one fresh walk for this key, held for the reads that can wait.
    package func element(windowID: WindowId, pid: pid_t) -> AXUIElement? {
        if let hit = cached(windowID: windowID, pid: pid) { return hit }
        guard let element = load(windowID, pid) else { return nil }
        remember(element, windowID: windowID, pid: pid)
        return element
    }

    /// Drops the window's element from every application.
    package func forget(window id: WindowId) {
        // Removed in place: the filter copied the whole table for one closed window, and for
        // every pid the number was held under. (Dec 18)
        lock.lock()
        for key in elements.keys.filter({ $0.windowID == id }) { elements[key] = nil }
        lock.unlock()
    }

    /// Drops every window element of the application `pid`.
    package func forget(pid: pid_t) {
        lock.lock()
        for key in elements.keys.filter({ $0.pid == pid }) { elements[key] = nil }
        lock.unlock()
    }

    /// A fresh application element, carrying the 20 ms messaging timeout. The constructor is
    /// local: it asks the application nothing.
    package static func applicationElement(pid: pid_t) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        AXKernel.applyMessagingTimeout(
            element, seconds: InteractionLatencyPolicy.axMessagingTimeoutSeconds)
        return element
    }
}

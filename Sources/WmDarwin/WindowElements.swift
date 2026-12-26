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

    private let lock = UnfairLock()
    private var elements: [Key: AXUIElement] = [:]
    private var pidsByWindow: [WindowId: [pid_t]] = [:]
    private var windowsByPid: [pid_t: Set<WindowId>] = [:]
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
        let key = Key(windowID: windowID, pid: pid)
        if elements.updateValue(element, forKey: key) == nil {
            if var pids = pidsByWindow[windowID] {
                if !pids.contains(pid) {
                    pids.append(pid)
                    pidsByWindow[windowID] = pids
                }
            } else {
                pidsByWindow[windowID] = [pid]
            }
            windowsByPid[pid, default: []].insert(windowID)
        }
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
        lock.lock()
        if let pids = pidsByWindow.removeValue(forKey: id) {
            for pid in pids {
                elements[Key(windowID: id, pid: pid)] = nil
                if var ids = windowsByPid[pid] {
                    ids.remove(id)
                    windowsByPid[pid] = ids.isEmpty ? nil : ids
                }
            }
        }
        lock.unlock()
    }

    /// Drops every window element of the application `pid`.
    package func forget(pid: pid_t) {
        lock.lock()
        if let ids = windowsByPid.removeValue(forKey: pid) {
            for id in ids {
                elements[Key(windowID: id, pid: pid)] = nil
                if var pids = pidsByWindow[id] {
                    pids.removeAll { $0 == pid }
                    pidsByWindow[id] = pids.isEmpty ? nil : pids
                }
            }
        }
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

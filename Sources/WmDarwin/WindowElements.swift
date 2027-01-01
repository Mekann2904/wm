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

    private struct Entry {
        let element: AXUIElement
        var timeout: Float
    }

    private let lock = UnfairLock()
    private var elements: [Key: Entry] = [:]
    private var nextWalk: UInt64 = 0
    private var walks: [UInt64: Key] = [:]
    private var lastHit: (key: Key, element: AXUIElement)?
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
        let defaultTimeout = InteractionLatencyPolicy.axMessagingTimeoutSeconds
        AXKernel.applyMessagingTimeout(element, seconds: defaultTimeout)
        lock.lock()
        storeLocked(element, key: Key(windowID: windowID, pid: pid))
        lock.unlock()
    }

    private func storeLocked(_ element: AXUIElement, key: Key) {
        let windowID = key.windowID
        let pid = key.pid
        let defaultTimeout = InteractionLatencyPolicy.axMessagingTimeoutSeconds
        if elements.updateValue(Entry(element: element, timeout: defaultTimeout), forKey: key) == nil {
            if pidsByWindow[windowID]?.contains(pid) != true {
                pidsByWindow[windowID, default: []].append(pid)
            }
            windowsByPid[pid, default: []].insert(windowID)
        }
        lastHit = (key, element)
    }

    /// The held element alone: the frame path reads this and never walks for one.
    package func cached(windowID: WindowId, pid: pid_t) -> AXUIElement? {
        let key = Key(windowID: windowID, pid: pid)
        lock.lock()
        if let hit = lastHit, hit.key == key {
            let element = hit.element
            lock.unlock()
            return element
        }
        let element = elements[key]?.element
        if let element { lastHit = (key, element) }
        lock.unlock()
        return element
    }

    /// Runs a local, non-blocking operation on the held element under the lock without retaining it.
    func withCached(windowID: WindowId, pid: pid_t, _ body: (AXUIElement) -> Void) {
        let key = Key(windowID: windowID, pid: pid)
        lock.lock()
        if let hit = lastHit, hit.key == key {
            body(hit.element)
            lock.unlock()
            return
        }
        if let element = elements[key]?.element {
            lastHit = (key, element)
            body(element)
        }
        lock.unlock()
    }

    /// Updates the cached element's AX messaging timeout only when `seconds` differs from its
    /// last applied timeout, avoiding redundant `AXUIElementSetMessagingTimeout` calls on
    /// single-window drains where the batch timeout equals the default.
    func applyTimeoutIfChanged(windowID: WindowId, pid: pid_t, seconds: Float) {
        let key = Key(windowID: windowID, pid: pid)
        lock.lock()
        guard let idx = elements.index(forKey: key) else {
            lock.unlock()
            return
        }
        guard elements.values[idx].timeout != seconds else {
            lock.unlock()
            return
        }
        elements.values[idx].timeout = seconds
        let element = elements.values[idx].element
        lastHit = (key, element)
        AXKernel.applyMessagingTimeout(element, seconds: seconds)
        lock.unlock()
    }

    /// The held element, or one fresh walk for this key, held for the reads that can wait.
    package func element(windowID: WindowId, pid: pid_t) -> AXUIElement? {
        let key = Key(windowID: windowID, pid: pid)
        lock.lock()
        if let hit = elements[key] {
            lock.unlock()
            return hit.element
        }
        nextWalk &+= 1
        let ticket = nextWalk
        walks[ticket] = key
        lock.unlock()

        let loaded = load(windowID, pid)
        if let loaded {
            AXKernel.applyMessagingTimeout(loaded, seconds: InteractionLatencyPolicy.axMessagingTimeoutSeconds)
        }
        lock.lock()
        defer { lock.unlock() }
        guard walks.removeValue(forKey: ticket) != nil else { return nil }
        if let current = elements[key] { return current.element }
        if let loaded { storeLocked(loaded, key: key) }
        return loaded
    }

    /// Drops the window's element from every application.
    package func forget(window id: WindowId) {
        lock.lock()
        for (ticket, key) in walks where key.windowID == id { walks[ticket] = nil }
        if lastHit?.key.windowID == id { lastHit = nil }
        if let pids = pidsByWindow.removeValue(forKey: id) {
            for pid in pids {
                elements[Key(windowID: id, pid: pid)] = nil
                if let idx = windowsByPid.index(forKey: pid) {
                    windowsByPid.values[idx].remove(id)
                    if windowsByPid.values[idx].isEmpty {
                        windowsByPid.remove(at: idx)
                    }
                }
            }
        }
        lock.unlock()
    }

    /// Drops every window element of the application `pid`.
    package func forget(pid: pid_t) {
        lock.lock()
        for (ticket, key) in walks where key.pid == pid { walks[ticket] = nil }
        if lastHit?.key.pid == pid { lastHit = nil }
        if let ids = windowsByPid.removeValue(forKey: pid) {
            for id in ids {
                elements[Key(windowID: id, pid: pid)] = nil
                if let idx = pidsByWindow.index(forKey: id) {
                    pidsByWindow.values[idx].removeAll { $0 == pid }
                    if pidsByWindow.values[idx].isEmpty {
                        pidsByWindow.remove(at: idx)
                    }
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

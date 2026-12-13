import ApplicationServices
import Foundation
import WmCore

package enum StackingPass {
    /// The window server answers a window list query only once it has committed
    /// the writes it is applying, 20-50 ms while a layout lands; the query runs
    /// here so the main queue keeps serving commands and the border meanwhile.
    static let queryQueue = DispatchQueue(label: "wm.stacking-query", qos: .userInteractive)

    package struct Surface: Equatable {
        package let id: WindowId
        package let pid: pid_t
        package let tiled: Bool?
        package let systemPrompt: Bool

        package init(id: WindowId, pid: pid_t, tiled: Bool?, systemPrompt: Bool) {
            self.id = id
            self.pid = pid
            self.tiled = tiled
            self.systemPrompt = systemPrompt
        }

    }

    package static func raises(_ frontToBack: [Surface], raised: WindowId) -> [Surface] {
        frontToBack.filter { surface in
            guard surface.id != raised else { return false }
            if let tiled = surface.tiled { return !tiled }
            return surface.systemPrompt
        }.reversed()
    }

    /// Whether a raise of `raised` can have put `other` behind it. Two windows
    /// compare only where both show, so a window that reaches none of the displays
    /// `raised` reaches keeps its order. A missing frame or an empty display list
    /// counts as reachable, so nothing is left below by a missing number. Pure.
    package static func sharesDisplay(_ other: Box?, with raised: Box, monitors: [Box]) -> Bool {
        guard let other, other.width > 0, other.height > 0, raised.width > 0, raised.height > 0,
            !monitors.isEmpty
        else { return true }
        return monitors.contains { $0.overlaps(other) && $0.overlaps(raised) }
    }

    /// The pass that raises the given windows in the order given, back to front, for a caller
    /// whose order is the one it stacked: a window the window server does not show is skipped.
    /// Pure.
    package static func inOrder(_ order: [WindowId], onScreen: [WindowId: pid_t]) -> [Surface] {
        order.compactMap { id in
            guard let pid = onScreen[id] else { return nil }
            return Surface(id: id, pid: pid, tiled: nil, systemPrompt: false)
        }
    }

    /// Requests to raise the floaters come in bursts: one focus change asks once
    /// from its apply and once more for each focus report the app sends, and
    /// every pass is a window list query. One pass serves a burst; a request
    /// that lands within `window` of the pass that serves it waits for the
    /// window to close, so the last raise still lands last. Requests are queued
    /// by window, so a burst on one window costs one raise and the pass that
    /// takes the queue raises every window waiting in it.
    package struct Coalescer {
        static let window: CFAbsoluteTime = 0.06

        package init(
            windowEnd: CFAbsoluteTime = 0,
            again: Bool = false,
            waiting: Bool = false,
            pending: [WindowId: Box] = [:]
        ) {
            self.windowEnd = windowEnd
            self.again = again
            self.waiting = waiting
            self.pending = pending
        }

        package enum Decision: Equatable {
            case none
            case run
            case wait(until: CFAbsoluteTime)
        }

        private var windowEnd: CFAbsoluteTime = 0
        private var again = false
        private var waiting = false
        private var pending: [WindowId: Box] = [:]

        package mutating func admit(_ raised: WindowId, fallback: Box, now: CFAbsoluteTime) -> Decision {
            pending[raised] = fallback
            guard now >= windowEnd else {
                again = true
                guard !waiting else { return .none }
                waiting = true
                return .wait(until: windowEnd)
            }
            again = false
            windowEnd = now + Self.window
            return .run
        }

        /// Called when a pass has finished.
        package mutating func settled(now: CFAbsoluteTime) -> Decision {
            guard again else { return .none }
            guard now >= windowEnd else {
                guard !waiting else { return .none }
                waiting = true
                return .wait(until: windowEnd)
            }
            again = false
            waiting = false
            windowEnd = now + Self.window
            return .run
        }

        /// Called when the wait `settled` armed has fired.
        package mutating func waited(now: CFAbsoluteTime) -> Decision {
            waiting = false
            return settled(now: now)
        }

        package mutating func take() -> [WindowId: Box] {
            defer { pending.removeAll() }
            return pending
        }
    }
}

extension Engine {
    /// The window list query makes the window server commit the daemon's
    /// pending transactions first and waits for them, 25-50 ms while a glide
    /// streams its frames, on the main thread; a glide in flight defers the pass
    /// to its settle.
    func raiseFloatersAboveTiled(after record: WindowRecord) {
        if hasActiveTransition(forWindow: record.windowID) {
            deferred.floaterRaises.insert(record.windowID)
            return
        }
        raiseFloaters(record.windowID, fallback: record.frame)
    }

    func raiseDeferredFloaters(on monitor: MonitorId) {
        let ids = deferred.floaterRaises.filter { id in
            catalog.records[id].flatMap { spaceMonitor(for: $0)?.id } == monitor
        }
        deferred.floaterRaises.subtract(ids)
        for id in ids {
            if let record = catalog.records[id] { raiseFloaters(id, fallback: record.frame) }
        }
    }

    private func raiseFloaters(_ raised: WindowId, fallback: Box) {
        serveFloaterRaise(floaterRaiseCoalescer.admit(raised, fallback: fallback, now: clock()))
    }

    private func runFloaterRaise() {
        let raised = floaterRaiseCoalescer.take()
        guard !raised.isEmpty else { return }
        StackingPass.queryQueue.async { [weak self] in
            let snapshots = AXKernel.windowList(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID, caller: "raiseFloaters"
            ) ?? []
            DispatchQueue.main.async { self?.floaterRaiseLanded(snapshots, raised: raised) }
        }
    }

    private func floaterRaiseLanded(_ snapshots: [CGWindowSnapshot], raised: [WindowId: Box]) {
        if !snapshots.isEmpty {
            for (id, fallback) in raised { raiseFloaters(snapshots, raised: id, fallback: fallback) }
        }
        serveFloaterRaise(floaterRaiseCoalescer.settled(now: clock()))
    }

    private func serveFloaterRaise(_ decision: StackingPass.Coalescer.Decision) {
        switch decision {
        case .run:
            runFloaterRaise()
        case .wait(let until):
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, until - clock())) { [weak self] in
                guard let self else { return }
                self.serveFloaterRaise(self.floaterRaiseCoalescer.waited(now: self.clock()))
            }
        case .none:
            break
        }
    }

    private func raiseFloaters(_ snapshots: [CGWindowSnapshot], raised: WindowId, fallback: Box) {
        let raisedFrame = snapshots.first { $0.id == raised }?.bounds ?? fallback
        let monitors = store.monitors.map(\.frame)
        var elements: [WindowId: AXUIElement] = [:]
        var frontToBack: [StackingPass.Surface] = []
        for snapshot in snapshots {
            guard snapshot.onScreen, snapshot.layer == 0, snapshot.pid > 0, snapshot.pid != getpid(),
                StackingPass.sharesDisplay(snapshot.bounds, with: raisedFrame, monitors: monitors)
            else { continue }
            let known = catalog.records[snapshot.id]
            elements[snapshot.id] = known?.element
            frontToBack.append(
                StackingPass.Surface(
                    id: snapshot.id,
                    pid: snapshot.pid,
                    tiled: known?.isTiled,
                    systemPrompt: known == nil && WindowCatalog.isSystemPrompt(pid: snapshot.pid)
                )
            )
        }
        raise(StackingPass.raises(frontToBack, raised: raised), elements: elements)
    }

    /// Raises the given normal on-screen windows back to front, so their order
    /// among themselves survives. A window that stays put while the page slides
    /// over it, or away from it, needs them in front; nothing can be lowered.
    func raise(_ windows: [WindowId]) {
        let wanted = Set(windows)
        guard !wanted.isEmpty,
            let snapshots = AXKernel.windowList([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        else { return }
        var elements: [WindowId: AXUIElement] = [:]
        var frontToBack: [StackingPass.Surface] = []
        for snapshot in snapshots {
            guard wanted.contains(snapshot.id), snapshot.onScreen, snapshot.layer == 0, snapshot.pid > 0,
                snapshot.pid != getpid()
            else { continue }
            elements[snapshot.id] = catalog.records[snapshot.id]?.element
            frontToBack.append(.init(id: snapshot.id, pid: snapshot.pid, tiled: nil, systemPrompt: false))
        }
        raise(frontToBack.reversed(), elements: elements, caller: "edge")
    }

    /// Raises the given windows in the order given, back to front, so the last one ends on top
    /// even where the window server had an earlier one above it. The grid cascade stacks the same
    /// windows in the same order, so each one keeps the title bar it was given.
    func raiseInOrder(_ windows: [WindowId]) {
        guard !windows.isEmpty,
            let snapshots = AXKernel.windowList([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        else { return }
        var elements: [WindowId: AXUIElement] = [:]
        var onScreen: [WindowId: pid_t] = [:]
        for snapshot in snapshots {
            guard snapshot.onScreen, snapshot.layer == 0, snapshot.pid > 0, snapshot.pid != getpid()
            else { continue }
            elements[snapshot.id] = catalog.records[snapshot.id]?.element
            onScreen[snapshot.id] = snapshot.pid
        }
        raise(StackingPass.inOrder(windows, onScreen: onScreen), elements: elements, caller: "cascade")
    }

    private func raise(
        _ backToFront: [StackingPass.Surface], elements: [WindowId: AXUIElement], caller: String = "stacking"
    ) {
        for surface in backToFront {
            let element = elements[surface.id]
            AXKernel.lane(for: surface.pid).async {
                let target = element ?? AXKernel.windowElement(pid: surface.pid, windowID: surface.id)
                var outcome = "no element"
                if let target {
                    outcome = "raise=\(AXUIElementPerformAction(target, kAXRaiseAction as CFString).rawValue)"
                }
                Trace.log("\(caller) raise id=\(surface.id) pid=\(surface.pid) \(outcome)")
            }
        }
    }
}

import ApplicationServices
import Foundation

enum StackingPass {
    /// The window server answers a window list query only once it has committed
    /// the writes it is applying, 20-50 ms while a layout lands; the query runs
    /// here so the main queue keeps serving commands and the border meanwhile.
    static let queryQueue = DispatchQueue(label: "wm.stacking-query", qos: .userInteractive)

    struct Surface: Equatable {
        let id: WindowId
        let pid: pid_t
        let tiled: Bool?
        let systemPrompt: Bool
    }

    static func raises(_ frontToBack: [Surface], raised: WindowId) -> [Surface] {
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
    static func sharesDisplay(_ other: Box?, with raised: Box, monitors: [Box]) -> Bool {
        guard let other, other.width > 0, other.height > 0, raised.width > 0, raised.height > 0,
            !monitors.isEmpty
        else { return true }
        return monitors.contains { $0.overlaps(other) && $0.overlaps(raised) }
    }

    /// The pass that raises the given windows in the order given, back to front, for a caller
    /// whose order is the one it stacked: a window the window server does not show is skipped.
    /// Pure.
    static func inOrder(_ order: [WindowId], onScreen: [WindowId: pid_t]) -> [Surface] {
        order.compactMap { id in
            guard let pid = onScreen[id] else { return nil }
            return Surface(id: id, pid: pid, tiled: nil, systemPrompt: false)
        }
    }

    /// Requests to raise the floaters come in bursts: one focus change asks once
    /// from its apply and once more for each focus report the app sends, and
    /// every pass is a window list query. One pass serves a burst; a request
    /// that lands within `window` of the pass that serves it is answered by one
    /// more pass when the window closes, so the last raise still lands last.
    struct Coalescer {
        static let window: CFAbsoluteTime = 0.06

        enum Decision: Equatable {
            case none
            case run
            case wait(until: CFAbsoluteTime)
        }

        private var windowEnd: CFAbsoluteTime = 0
        private var again = false

        mutating func admit(now: CFAbsoluteTime) -> Bool {
            if now < windowEnd {
                again = true
                return false
            }
            windowEnd = now + Self.window
            return true
        }

        /// Called when a pass has finished, or when a wait for the window to
        /// close is over.
        mutating func settled(now: CFAbsoluteTime) -> Decision {
            guard again else { return .none }
            guard now >= windowEnd else { return .wait(until: windowEnd) }
            again = false
            windowEnd = now + Self.window
            return .run
        }
    }
}

extension Engine {
    /// The window list query makes the window server commit the daemon's
    /// pending transactions first and waits for them, 25-50 ms while a glide
    /// streams its frames, on the main thread; a glide in flight defers the pass
    /// to its settle.
    func raiseFloatersAboveTiled(after record: WindowRecord) {
        if slideInFlight(forWindow: record.windowID) {
            deferred.floaterRaises.insert(record.windowID)
            return
        }
        raiseFloaters(record)
    }

    func raiseDeferredFloaters(on monitor: MonitorId) {
        let ids = deferred.floaterRaises.filter { id in
            catalog.records[id].flatMap { spaceMonitor(for: $0)?.id } == monitor
        }
        deferred.floaterRaises.subtract(ids)
        for id in ids {
            if let record = catalog.records[id] { raiseFloaters(record) }
        }
    }

    private func raiseFloaters(_ record: WindowRecord) {
        floaterRaiseLatest = record
        guard floaterRaiseCoalescer.admit(now: CFAbsoluteTimeGetCurrent()) else { return }
        runFloaterRaise(record)
    }

    private func runFloaterRaise(_ record: WindowRecord) {
        let raised = record.windowID
        let fallback = record.frame
        StackingPass.queryQueue.async { [weak self] in
            let snapshots = AXKernel.windowList(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID, caller: "raiseFloaters"
            ) ?? []
            DispatchQueue.main.async { self?.floaterRaiseLanded(snapshots, raised: raised, fallback: fallback) }
        }
    }

    private func floaterRaiseLanded(_ snapshots: [AXKernel.CGWindowSnapshot], raised: WindowId, fallback: Box) {
        if !snapshots.isEmpty { raiseFloaters(snapshots, raised: raised, fallback: fallback) }
        floaterRaiseSettled()
    }

    private func floaterRaiseSettled() {
        switch floaterRaiseCoalescer.settled(now: CFAbsoluteTimeGetCurrent()) {
        case .none:
            break
        case .run:
            if let record = floaterRaiseLatest { runFloaterRaise(record) }
        case .wait(let until):
            let delay = max(0, until - CFAbsoluteTimeGetCurrent())
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.floaterRaiseSettled() }
        }
    }

    private func raiseFloaters(_ snapshots: [AXKernel.CGWindowSnapshot], raised: WindowId, fallback: Box) {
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

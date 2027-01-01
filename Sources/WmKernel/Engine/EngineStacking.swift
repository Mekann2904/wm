import Foundation
import WmCore

package enum StackingPass {
    /// The window server answers a window list query only once it has committed
    /// the writes it is applying, 20-50 ms while a layout lands; the query runs
    /// here so the main queue keeps serving commands and the border meanwhile.
    package static let queryQueue = DispatchQueue(label: "wm.stacking-query", qos: .userInteractive)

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
    /// Fast check for whether raising a tiled window can possibly cover a floater or system
    /// prompt. When the catalog has scanned, no floaters or floating claims exist, and the last
    /// stacking pass saw no layer-0 system prompt, tiled focuses skip `onScreenWindowList()`.
    package func mayNeedFloaterRaise(on monitor: MonitorId?) -> Bool {
        if mayHaveUnownedSystemPrompt || catalog.windowServerIDs == nil { return true }
        if !pinnedPlacements.isEmpty || !catalog.floatingOwners.isEmpty { return true }
        if let monitor {
            if let active = store.activeWorkspace(for: monitor), !active.floating.isEmpty {
                return true
            }
            return false
        }
        return store.monitors.contains { m in
            store.activeWorkspace(for: m.id).map { !$0.floating.isEmpty } ?? false
        }
    }

    /// The window list query makes the window server commit the daemon's
    /// pending transactions first and waits for them, 25-50 ms while a glide
    /// streams its frames, on the main thread; a glide in flight defers the pass
    /// to its settle.
    func raiseFloatersAboveTiled(after record: WindowRecord) {
        let monitor = assignment(of: record.windowID)?.monitor ?? spaceMonitor(for: record)?.id
        guard mayNeedFloaterRaise(on: monitor) else { return }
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
            let snapshots = self?.platform.onScreenWindowList() ?? []
            DispatchQueue.main.async { self?.floaterRaiseLanded(snapshots, raised: raised) }
        }
    }

    private func floaterRaiseLanded(_ snapshots: [CGWindowSnapshot], raised: [WindowId: Box]) {
        if !snapshots.isEmpty, !raised.isEmpty { raiseFloaters(snapshots, raised: raised) }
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

    /// One pass for every window it serves: the floaters and the system prompts of the displays
    /// the raised windows reach go back once, back to front in the window server's own order,
    /// and an owner the ledger does not hold is asked whether it is a prompt once per pass. A
    /// raised window is left where it is by its own raise and lifted by another's. (Dec 18)
    private func raiseFloaters(_ snapshots: [CGWindowSnapshot], raised: [WindowId: Box]) {
        let monitors = store.monitorFrames
        let ownPID = getpid()
        let reached = raised.map { id, fallback in
            (id: id, frame: snapshots.first { $0.id == id }?.bounds ?? fallback)
        }
        var prompts: [pid_t: Bool] = [:]
        var records: [WindowId: WindowRecord] = [:]
        var frontToBack: [StackingPass.Surface] = []
        var sawSystemPrompt = false
        for snapshot in snapshots {
            guard snapshot.onScreen, snapshot.layer == 0, snapshot.pid > 0, snapshot.pid != ownPID
            else { continue }
            let known = catalog.records[snapshot.id]
            let systemPrompt: Bool
            if let tiled = known?.isTiled {
                guard !tiled else { continue }
                systemPrompt = false
            } else {
                if let asked = prompts[snapshot.pid] {
                    systemPrompt = asked
                } else {
                    systemPrompt = platform.isSystemPrompt(pid: snapshot.pid)
                    prompts[snapshot.pid] = systemPrompt
                }
                guard systemPrompt else { continue }
                sawSystemPrompt = true
            }
            // Prompt presence is global; only the raise is scoped to the displays reached.
            guard reached.contains(where: {
                $0.id != snapshot.id
                    && StackingPass.sharesDisplay(snapshot.bounds, with: $0.frame, monitors: monitors)
            }) else { continue }
            records[snapshot.id] = known
            frontToBack.append(
                StackingPass.Surface(id: snapshot.id, pid: snapshot.pid, tiled: false, systemPrompt: systemPrompt))
        }
        mayHaveUnownedSystemPrompt = sawSystemPrompt
        raise(frontToBack.reversed(), records: records)
    }

    /// Raises the given normal on-screen windows back to front, so their order
    /// among themselves survives. A window that stays put while the page slides
    /// over it, or away from it, needs them in front; nothing can be lowered.
    package func raise(_ windows: [WindowId]) {
        let wanted = Set(windows)
        guard !wanted.isEmpty, let snapshots = platform.onScreenWindowList() else { return }
        var records: [WindowId: WindowRecord] = [:]
        var frontToBack: [StackingPass.Surface] = []
        for snapshot in snapshots {
            guard wanted.contains(snapshot.id), snapshot.onScreen, snapshot.layer == 0, snapshot.pid > 0,
                snapshot.pid != getpid()
            else { continue }
            records[snapshot.id] = catalog.records[snapshot.id]
            frontToBack.append(.init(id: snapshot.id, pid: snapshot.pid, tiled: nil, systemPrompt: false))
        }
        raise(frontToBack.reversed(), records: records, caller: "edge")
    }

    /// Raises the given windows in the order given, back to front, so the last one ends on top
    /// even where the window server had an earlier one above it. The grid cascade stacks the same
    /// windows in the same order, so each one keeps the title bar it was given.
    package func raiseInOrder(_ windows: [WindowId]) {
        guard !windows.isEmpty else { return }
        let ownPID = getpid()
        var records: [WindowId: WindowRecord] = [:]
        var onScreen: [WindowId: pid_t] = [:]
        var allKnown = true
        for id in windows {
            guard let record = catalog.records[id] else {
                allKnown = false
                break
            }
            records[id] = record
            if !record.offScreen, record.pid > 0, record.pid != ownPID {
                onScreen[id] = record.pid
            }
        }
        if !allKnown {
            guard let snapshots = platform.onScreenWindowList() else { return }
            records.removeAll(keepingCapacity: true)
            onScreen.removeAll(keepingCapacity: true)
            for snapshot in snapshots {
                guard snapshot.onScreen, snapshot.layer == 0, snapshot.pid > 0, snapshot.pid != ownPID
                else { continue }
                records[snapshot.id] = catalog.records[snapshot.id]
                onScreen[snapshot.id] = snapshot.pid
            }
        }
        raise(StackingPass.inOrder(windows, onScreen: onScreen), records: records, caller: "cascade")
    }

    /// A window the catalog holds is raised by its record, one call; any other by its id, which costs the
    /// writer a walk of the application's windows.
    private func raise(
        _ backToFront: [StackingPass.Surface], records: [WindowId: WindowRecord], caller: String = "stacking"
    ) {
        let writer = ports.writer
        for surface in backToFront {
            let record = records[surface.id]
            writer.lane(for: surface.pid).async {
                let raised = record.map { writer.raise($0) }
                    ?? writer.raise(windowID: surface.id, pid: surface.pid)
                Trace.log("\(caller) raise id=\(surface.id) pid=\(surface.pid) raised=\(raised)")
            }
        }
    }
}

import Foundation

extension Engine {
    struct FocusRequest: Equatable {
        let serial: UInt64
    }

    final class PanState {
        var timer: Timer?
        var pending = false
        var monitorID: MonitorId?
        var lastFlushAt: CFAbsoluteTime = 0
        var burstOriginAt: CFAbsoluteTime = 0
        var focusRequest: FocusRequest?
        func cancel() {
            timer?.invalidate()
            timer = nil
            pending = false
            monitorID = nil
            lastFlushAt = 0
            burstOriginAt = 0
        }
    }

    final class DisplayWork {
        let pan = PanState()
        var lastInputActivityAt: CFAbsoluteTime?
        var lastInputSerial: UInt64 = 0
    }

    func noteInput(on monitor: MonitorId) {
        focusArbiter.cancelSelection()
        work(on: monitor).lastInputActivityAt = clock()
        noteFocusInput(on: monitor)
    }

    func issueFocusRequest() -> FocusRequest { FocusRequest(serial: inputSerial) }

    func focusRequestDisplay() -> MonitorId {
        focusedWindowID.flatMap { focusScope(of: $0) } ?? focusedMonitorID()
    }

    func focusRequestIsCurrent(_ request: FocusRequest, on monitor: MonitorId?) -> Bool {
        guard let monitor else { return true }
        guard request.serial >= (displayWork[monitor]?.lastInputSerial ?? 0) else { return false }
        guard let focused = focusedWindowID, let owner = focusScope(of: focused), owner != monitor
        else { return true }
        return request.serial >= (displayWork[owner]?.lastInputSerial ?? 0)
    }

    func work(on monitor: MonitorId) -> DisplayWork {
        if let existing = displayWork[monitor] { return existing }
        let work = DisplayWork()
        displayWork[monitor] = work
        return work
    }

    struct ContextEpoch {
        let monitor: MonitorId
        let generation: UInt64
    }

    func contextEpoch(on monitor: MonitorId) -> ContextEpoch {
        ContextEpoch(monitor: monitor, generation: contextGenerations[monitor, default: 0])
    }

    func isCurrent(_ epoch: ContextEpoch) -> Bool {
        store.monitor(with: epoch.monitor) != nil
            && contextGenerations[epoch.monitor, default: 0] == epoch.generation
    }

    func contextWindowIDs(on monitor: MonitorId, space: Int) -> Set<WindowId> {
        let tiled = tiledPlacements()
        let floating = floatingPlacements()
        var ids = Set(tiled.filter { $0.value.monitor == monitor }.keys)
            .union(floating.filter { $0.value.monitor == monitor }.keys)
        ids.formUnion(changes.windowIDs(on: monitor))
        if monitor == panelMonitor()?.id { ids.formUnion(panel?.windows.values.map { $0 } ?? []) }
        for record in catalog.records.values where record.spaceID == space {
            let owner = (tiled[record.windowID] ?? floating[record.windowID])?.monitor
                ?? observedWindowMonitor(record)?.id
            if owner == monitor { ids.insert(record.windowID) }
        }
        return ids
    }

    /// A window is about to leave `monitor` by the user's hand: the kernel ends the monitor's
    /// transitions and lands their layout itself, and the provider is asked to cancel all but
    /// that window's motion.
    func cancelWindowTransferWork(id: WindowId, from monitor: MonitorId?) {
        applier.cancelPending(windowIDs: [id])
        guard let monitor else { return }
        stopTransitions(on: monitor, except: [id])
    }

    func closeContextWork(on monitor: MonitorId, windowIDs: Set<WindowId>) {
        if let focused = focusedWindowID, windowIDs.contains(focused) { noteDecoration(.hide) }
        contextGenerations[monitor, default: 0] &+= 1
        applier.cancelPending(windowIDs: windowIDs)
        for id in windowIDs {
            applier.invalidate(id)
            catalog.records[id]?.writeFailures = 0
        }
        changes.cancelContext(on: monitor, windowIDs: windowIDs)
        focusArbiter.discardIntent(on: monitor)
        FocusController.cancelPendingFocus(windowIDs: windowIDs)
        askOverlay { $0.contextWillChange(on: monitor) }
        dropTransitions(on: monitor, except: windowIDs)
        work(on: monitor).pan.cancel()
        deferred.parks.removeAll { $0.0 == monitor }
        deferred.adoptions.removeAll { windowIDs.contains($0) }
        if let id = pendingPanelAdoption, windowIDs.contains(id) { pendingPanelAdoption = nil }
        work(on: monitor).lastInputActivityAt = nil
    }
}

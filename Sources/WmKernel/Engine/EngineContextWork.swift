import Foundation
import WmCore

extension Engine {
    package struct FocusRequest: Equatable {
        let serial: UInt64
    }

    package final class PanState {
        package var timer: Timer?
        package var pending = false
        package var monitorID: MonitorId?
        package var lastFlushAt: CFAbsoluteTime = 0
        package var burstOriginAt: CFAbsoluteTime = 0
        var focusRequest: FocusRequest?
        package func cancel() {
            timer?.invalidate()
            timer = nil
            pending = false
            monitorID = nil
            lastFlushAt = 0
            burstOriginAt = 0
        }
    }

    package final class DisplayWork {
        package let pan = PanState()
        var lastInputActivityAt: CFAbsoluteTime?
        package var lastInputSerial: UInt64 = 0
    }

    package func noteInput(on monitor: MonitorId) {
        focusArbiter.cancelSelection()
        work(on: monitor).lastInputActivityAt = clock()
        noteFocusInput(on: monitor)
    }

    package func issueFocusRequest() -> FocusRequest { FocusRequest(serial: inputSerial) }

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

    package func work(on monitor: MonitorId) -> DisplayWork {
        if let existing = displayWork[monitor] { return existing }
        let work = DisplayWork()
        displayWork[monitor] = work
        return work
    }

    package struct ContextEpoch: Equatable {
        package let monitor: MonitorId
        let generation: UInt64
    }

    package func contextEpoch(on monitor: MonitorId) -> ContextEpoch {
        ContextEpoch(monitor: monitor, generation: contextGenerations[monitor, default: 0])
    }

    package func isCurrent(_ epoch: ContextEpoch) -> Bool {
        store.monitor(with: epoch.monitor) != nil
            && contextGenerations[epoch.monitor, default: 0] == epoch.generation
    }

    func contextWindowIDs(on monitor: MonitorId, space: Int) -> Set<WindowId> {
        let tiled = tiledPlacements()
        let floating = floatingPlacements()
        var ids = Set(tiled.filter { $0.value.monitor == monitor }.keys)
            .union(floating.filter { $0.value.monitor == monitor }.keys)
        ids.formUnion(changes.windowIDs(on: monitor))
        if monitor == region.regionMonitor { ids.formUnion(region.regionWindows) }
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

    package func closeContextWork(on monitor: MonitorId, windowIDs: Set<WindowId>) {
        if let focused = focusedWindowID, windowIDs.contains(focused) { noteDecoration(.hide) }
        contextGenerations[monitor, default: 0] &+= 1
        applier.cancelPending(windowIDs: windowIDs)
        for id in windowIDs {
            applier.invalidate(id)
            catalog.records[id]?.writeFailures = 0
        }
        changes.cancelContext(on: monitor, windowIDs: windowIDs)
        focusArbiter.discardIntent(on: monitor)
        focusController.cancelPendingFocus(windowIDs: windowIDs)
        askOverlay { $0.contextWillChange(on: monitor) }
        dropTransitions(on: monitor, except: windowIDs)
        work(on: monitor).pan.cancel()
        deferred.parks.removeAll { $0.0 == monitor }
        deferred.adoptions.removeAll { windowIDs.contains($0) }
        deferred.regionClaims.removeAll { windowIDs.contains($0) }
        work(on: monitor).lastInputActivityAt = nil
    }
}

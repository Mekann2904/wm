import Foundation
import WmCore

extension Engine {
    func createdPlacementTarget(for record: WindowRecord) -> AdmissionTarget? {
        if let epoch = deferred.createdPlacements[record.windowID] {
            guard isCurrent(epoch), let monitor = store.monitor(with: epoch.monitor) else {
                deferred.createdPlacements[record.windowID] = nil
                return admissionTarget(for: record)
            }
            return userPlacementTarget(for: record, to: monitor)
        }
        guard let observed = admissionTarget(for: record) else { return nil }
        let besideItsApp = !record.isTiled && catalog.records.values.contains {
            $0.pid == record.pid && assignment(of: $0.windowID)?.monitor == observed.monitor.id
        }
        let focusedMonitorTarget: AdmissionTarget? = focusedWindowID.flatMap { id in
            let monitorID = assignment(of: id)?.monitor
                ?? (!region.isRegionVacant && region.regionWindow(id) ? region.regionMonitor : nil)
            return monitorID.flatMap { store.monitor(with: $0) }
                .flatMap { userPlacementTarget(for: record, to: $0) }
        }
        let target = besideItsApp ? observed
            : focusedMonitorTarget
                ?? pointerLocation().flatMap { store.monitor(at: $0, inFrame: true) }
                    .flatMap { userPlacementTarget(for: record, to: $0) }
                ?? observed
        deferred.createdPlacements[record.windowID] = target.epoch
        return target
    }

    @discardableResult
    func adoptCreatedPlacement(_ record: WindowRecord, target: AdmissionTarget) -> Bool {
        guard assignment(of: record.windowID) == nil, !isOwned(record.windowID),
            !regionHolds(record.windowID),
            layoutExtension?.expectsNewcomer(record) != true, record.classification != .unmanaged else { return false }
        focusArbiter.cancelSelection()
        let origin = observedWindowMonitor(record)
        prepareUserPlacement(record, target: target, from: nil)
        if record.isTiled {
            // A window opened on the display it is placed on glides in with its
            // neighbours. One arriving from another display lands at once: the
            // window server drags a gliding frame onto the neighbour display.
            insertWindow(record.windowID, at: pointerLocation(), preferring: target.monitor,
                         arrival: origin?.id == target.monitor.id ? .fromItsOpening : .atOnce,
                         fallback: besideTheFocusedColumn(of: target.workspace),
                         preferFocusedTarget: true)
        } else {
            let anchor = origin?.frame ?? target.monitor.frame
            let frame = floatLanding(
                Box(x: record.frame.x + target.monitor.frame.x - anchor.x,
                    y: record.frame.y + target.monitor.frame.y - anchor.y,
                    width: record.frame.width, height: record.frame.height),
                of: target.workspace, on: target.monitor)
            target.workspace.floating[record.windowID] = frame
            applyFrame(record.windowID, frame, on: target.monitor.id)
        }
        return true
    }

    /// The column after the focused one of `workspace`, where a window a pointer on no window goes.
    func besideTheFocusedColumn(of workspace: Workspace) -> Insertion? {
        workspace.state.focused.flatMap { findWindow($0, in: workspace.state) }.map { Insertion(column: $0.column + 1) }
    }
}

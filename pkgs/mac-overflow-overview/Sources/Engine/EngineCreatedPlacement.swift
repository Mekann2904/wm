import Foundation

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
        let target = pointerLocation().flatMap { store.monitor(at: $0, inFrame: true) }
            .flatMap { userPlacementTarget(for: record, to: $0) } ?? observed
        deferred.createdPlacements[record.windowID] = target.epoch
        return target
    }

    @discardableResult
    func adoptCreatedPlacement(_ record: WindowRecord, target: AdmissionTarget) -> Bool {
        guard assignment(of: record.windowID) == nil, !isPanelWindow(record.windowID),
            !pendingPanelDecision.contains(record.windowID), !catalog.floatingWindowIDs.contains(record.windowID),
            layoutExtension?.expectsNewcomer(record) != true, record.classification != .unmanaged else { return false }
        focusArbiter.cancelSelection()
        let origin = observedWindowMonitor(record)?.frame ?? target.monitor.frame
        prepareUserPlacement(record, target: target, from: nil)
        if record.isTiled {
            insertWindow(record.windowID, at: pointerLocation(), preferring: target.monitor, snapToTarget: true)
        } else {
            let frame = Box(x: record.frame.x + target.monitor.frame.x - origin.x,
                            y: record.frame.y + target.monitor.frame.y - origin.y,
                            width: record.frame.width, height: record.frame.height)
                .clamped(into: tilingArea(for: target.monitor))
            target.workspace.floating[record.windowID] = frame
            applyFrame(record.windowID, frame, on: target.monitor.id)
        }
        return true
    }
}

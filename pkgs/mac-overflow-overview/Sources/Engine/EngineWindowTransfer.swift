import Foundation

extension Engine {
    func userPlacementTarget(for record: WindowRecord, to monitor: MonitorInfo,
                             workspace address: WorkspaceAddress? = nil,
                             from sourceID: MonitorId? = nil) -> AdmissionTarget? {
        let workspaceIndex = address.flatMap {
            store.index(ofWorkspace: $0.workspaceID, for: $0.monitor)
        }
        if address != nil, workspaceIndex == nil { return nil }
        guard !isPanelWindow(record.windowID), !catalog.floatingWindowIDs.contains(record.windowID),
            !hibernatedWindowIDs.contains(record.windowID), record.classification != .unmanaged else { return nil }
        let source = sourceID.flatMap { store.monitor(with: $0) } ?? spaceMonitor(for: record)
        if let source {
            guard !suspendedDisplays.contains(source.id) else { return nil }
            if source.id != monitor.id, !spaceOfDisplay.isEmpty,
                spaceOfDisplay[source.id] == nil || spaceOfDisplay[monitor.id] == nil { return nil }
        }
        if let target = admissionTarget(for: record, to: monitor, workspaceIndex: workspaceIndex) { return target }
        guard let source, source.id != monitor.id,
            !suspendedDisplays.contains(monitor.id),
            let sourceSpace = spaceOfDisplay[source.id], let targetSpace = spaceOfDisplay[monitor.id],
            (record.spaceID ?? sourceSpace) == sourceSpace,
            record.spaceID != nil || !record.presumedMinimized,
            let context = workspaceContext(monitorID: monitor.id,
                index: workspaceIndex ?? store.activeWorkspaceIndex(for: monitor.id)) else { return nil }
        return AdmissionTarget(monitor: monitor, workspaceIndex: workspaceIndex ?? store.activeWorkspaceIndex(for: monitor.id),
                               workspace: context.workspace, space: targetSpace, epoch: contextEpoch(on: monitor.id))
    }

    func prepareUserPlacement(_ record: WindowRecord, target: AdmissionTarget, from source: MonitorId?) {
        let id = record.windowID
        cancelWindowTransferWork(id: id, from: source)
        changes.windowRemoved(id)
        applier.invalidate(id)
        FocusController.cancelPendingFocus(windowIDs: [id])
        removeWindow(id: id)
        if let source {
            for workspace in store.workspaces(for: source) where workspace.state.focused == id {
                workspace.state.focused = workspace.state.columns.first?.first ?? workspace.floating.keys.min()
            }
        }
        record.spaceID = target.space
    }
}

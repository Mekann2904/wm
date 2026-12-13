import Foundation
import WmCore

extension Engine {
    package struct AdmissionTarget {
        package let monitor: MonitorInfo
        let workspaceIndex: Int
        let workspace: Workspace
        package let space: Int?
        let epoch: ContextEpoch
    }

    package func admissionTarget(for record: WindowRecord, to requested: MonitorInfo? = nil,
                         workspaceIndex: Int? = nil, locations: WindowLocations? = nil) -> AdmissionTarget? {
        guard !hibernatedWindowIDs.contains(record.windowID),
            record.classification != .unmanaged, belongsToActiveSpace(record),
            !((activeSpaceID != nil || !spaceOfDisplay.isEmpty) && record.spaceID == nil && record.offScreen)
        else { return nil }
        let source = spaceMonitor(for: record, locations: locations)
        guard let monitor = requested ?? source
            ?? store.monitors.first(where: { record.frame.x >= $0.workArea.x && record.frame.x < $0.workArea.x + $0.workArea.width })
            ?? store.monitors.first
        else { return nil }
        let index = workspaceIndex ?? store.activeWorkspaceIndex(for: monitor.id)
        guard !suspendedDisplays.contains(monitor.id),
            let context = workspaceContext(monitorID: monitor.id, index: index) else { return nil }
        let workspace = context.workspace
        let fallback = store.monitors.count == 1 ? activeSpaceID : nil
        let sourceSpace = record.spaceID ?? source.flatMap { spaceOfDisplay[$0.id] } ?? fallback
        let targetSpace = spaceOfDisplay[monitor.id] ?? fallback
        if let sourceSpace, let targetSpace, sourceSpace != targetSpace { return nil }
        if activeSpaceID != nil, requested != nil, source?.id != monitor.id,
            sourceSpace == nil || targetSpace == nil { return nil }
        return AdmissionTarget(monitor: monitor, workspaceIndex: index,
                               workspace: workspace, space: sourceSpace, epoch: contextEpoch(on: monitor.id))
    }

    func stampAdmission(_ record: WindowRecord, target: AdmissionTarget) {
        if record.spaceID == nil { record.spaceID = target.space }
    }
}

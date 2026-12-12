import Foundation
import WmCore

extension WorkspaceStore {
    public func audit() -> AuditReport {
        var report: AuditReport = []
        var monitorIDs = Set<MonitorId>()
        for monitor in monitors {
            if !monitorIDs.insert(monitor.id).inserted {
                report.append(AuditFinding(.monitorIdsNotUnique, monitor: monitor.id))
            }
        }
        var locations: [WindowId: WorkspaceAddress] = [:]
        for monitor in monitors {
            let list = workspaces(for: monitor.id)
            if list.isEmpty {
                report.append(AuditFinding(.noWorkspace, monitor: monitor.id))
            }
            var workspaceIDs = Set<Int>()
            for workspace in list {
                if workspace.id < 1 {
                    report.append(
                        AuditFinding(
                            .workspaceIdInvalid,
                            monitor: monitor.id,
                            workspaceID: workspace.id
                        )
                    )
                }
                if !workspaceIDs.insert(workspace.id).inserted {
                    report.append(
                        AuditFinding(
                            .workspaceIdsNotUnique,
                            monitor: monitor.id,
                            workspaceID: workspace.id
                        )
                    )
                }
                let address = WorkspaceAddress(monitor: monitor.id, workspaceID: workspace.id)
                for column in workspace.state.columns {
                    for window in column {
                        if let first = locations[window] {
                            if first != address {
                                report.append(
                                    AuditFinding(
                                        .windowInTwoWorkspaces,
                                        window: window,
                                        first: first,
                                        second: address
                                    )
                                )
                            }
                        } else {
                            locations[window] = address
                        }
                    }
                }
                for window in workspace.floating.keys.sorted() {
                    if let first = locations[window] {
                        if first != address {
                            report.append(
                                AuditFinding(
                                    .windowInTwoWorkspaces,
                                    window: window,
                                    first: first,
                                    second: address
                                )
                            )
                        }
                    } else {
                        locations[window] = address
                    }
                }
            }
            let index = activeWorkspaceIndex(for: monitor.id)
            if !list.isEmpty, !list.indices.contains(index) {
                report.append(
                    AuditFinding(.activeIndexOutOfRange, monitor: monitor.id, column: index)
                )
            }
            let nextID = snapshotContext(for: monitor.id).nextID
            if let highest = list.map(\.id).max(), nextID < highest {
                report.append(
                    AuditFinding(
                        .nextWorkspaceIdBehind,
                        monitor: monitor.id,
                        workspaceID: nextID
                    )
                )
            }
        }
        return report
    }
}

import Foundation

extension Engine {
    func audit() -> AuditReport {
        var report: AuditReport = []
        var tiled = Set<WindowId>()
        var floating = Set<WindowId>()
        for monitor in store.monitors {
            for workspace in store.workspaces(for: monitor.id) {
                for finding in workspace.audit(modelPolicy(on: monitor.id)) {
                    report.append(
                        finding.tagged(monitor: monitor.id, workspaceID: workspace.id))
                }
                for column in workspace.state.columns {
                    tiled.formUnion(column)
                }
                floating.formUnion(workspace.floating.keys)
            }
        }
        var archived = Set<WindowId>()
        for context in spaceContexts.values {
            for window in context.windowIDs {
                if !archived.insert(window).inserted {
                    report.append(AuditFinding(.archivedDuplicate, window: window))
                }
            }
        }
        if let focused = focusedWindowID {
            let panelWindows = Set(panel?.windows.values.map { $0 } ?? [])
            if !tiled.contains(focused), !floating.contains(focused),
                !panelWindows.contains(focused), pinnedPlacements[focused] == nil
            {
                report.append(AuditFinding(.focusedWindowNotMember, window: focused))
            }
        }
        for window in pinnedPlacements.keys where tiled.contains(window) {
            report.append(AuditFinding(.pinnedOverlapsTiled, window: window))
        }
        let panelList = panel?.windows.values.map { $0 } ?? []
        for window in panelList
        where tiled.contains(window) || floating.contains(window) {
            report.append(AuditFinding(.panelOverlapsTiled, window: window))
        }
        for window in archived.intersection(tiled.union(floating)) {
            report.append(AuditFinding(.hibernatedAlsoLive, window: window))
        }
        for window in pendingPanelDecision
        where tiled.contains(window) || floating.contains(window) {
            report.append(AuditFinding(.panelDecisionInStore, window: window))
        }
        return report
    }
}

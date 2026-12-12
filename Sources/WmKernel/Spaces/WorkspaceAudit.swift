import Foundation
import WmCore

extension Workspace {
    public func audit(_ policy: LayoutPolicy = LayoutPolicy()) -> AuditReport {
        var report = state.audit(policy).map { finding in
            AuditFinding(
                finding.invariant,
                monitor: finding.monitor,
                workspaceID: id,
                window: finding.window,
                column: finding.column,
                first: finding.first,
                second: finding.second
            )
        }
        let tiled = Set(state.columns.flatMap { $0 })
        let floating = Set(self.floating.keys)
        let members = tiled.union(floating)
        for window in self.floating.keys where tiled.contains(window) {
            report.append(AuditFinding(.floatingOverlapsTiled, workspaceID: id, window: window))
        }
        if let focused = state.focused, !members.contains(focused) {
            report.append(AuditFinding(.focusedNotMember, workspaceID: id, window: focused))
        }
        for (window, box) in self.floating
        where !box.width.isFinite || !box.height.isFinite || box.width < 0 || box.height < 0 {
            report.append(AuditFinding(.floatingFrameInvalid, workspaceID: id, window: window))
        }
        if case .off(let kept) = grid {
            if !state.columns.isEmpty || state.displayedPage != nil || !state.pageGroups.isEmpty {
                report.append(AuditFinding(.gridOffTilesWorkspace, workspaceID: id))
            }
            for (column, windows) in kept.columns.enumerated() {
                for window in windows where self.floating[window] == nil {
                    report.append(
                        AuditFinding(.keptColumnNotFloating, workspaceID: id, window: window, column: column))
                }
            }
        }
        return report
    }
}

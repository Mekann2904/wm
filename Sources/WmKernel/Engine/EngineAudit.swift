import Foundation
import WmCore

extension Engine {
    package enum CommitPoint: String {
        case command
        case event
        case publication
        case persistence
    }

    @discardableResult
    func commit(
        _ effect: MutationOutcome = .applied,
        at point: CommitPoint = .command
    ) -> MutationOutcome {
        #if DEBUG
        commitDepth += 1
        defer { commitDepth -= 1 }
        if commitDepth == 1 {
            auditCount += 1
            let report = audit()
            if let observer = Engine.auditObserver {
                observer(point, report)
            } else {
                assert(
                    report.isEmpty,
                    "invariant \(report.first?.description ?? "unknown") at \(point.rawValue)"
                )
            }
        }
        #endif
        return effect
    }

    package func audit() -> AuditReport {
        var report = store.audit()
        var tiled = Set<WindowId>()
        var floating = Set<WindowId>()
        let sessionBlind = !pins.providers.isEmpty && platform.sessionIsBlind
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
                if workspace.grid.isOn {
                    let members = workspace.state.columns.flatMap { $0 }
                        + Array(workspace.floating.keys)
                    for window in members where catalog.records[window]?.tilingMode == .gridOffFloating {
                        report.append(
                            AuditFinding(
                                .gridOffFloatOnTheGrid, monitor: monitor.id, workspaceID: workspace.id,
                                window: window))
                    }
                }
                if !sessionBlind {
                    for provider in pins.providers {
                        if let pin = provider.pin(in: workspace, monitor: monitor),
                            !isLayoutMember(pin.window, of: workspace)
                        {
                            report.append(AuditFinding(.pinNotMember, monitor: monitor.id, workspaceID: workspace.id, window: pin.window))
                        }
                    }
                }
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
            if !tiled.contains(focused), !floating.contains(focused),
                !region.regionWindows.contains(focused), pinnedPlacements[focused] == nil,
                catalog.records[focused] == nil
            {
                report.append(AuditFinding(.focusedWindowNotMember, window: focused))
            }
        }
        for window in pinnedPlacements.keys
        where tiled.contains(window) || floating.contains(window) {
            report.append(AuditFinding(.pinnedOverlapsTiled, window: window))
        }
        for window in region.regionWindows
        where tiled.contains(window) || floating.contains(window) {
            report.append(AuditFinding(.panelOverlapsTiled, window: window))
        }
        for window in catalog.floatingOwners.keys
        where tiled.contains(window) || floating.contains(window) {
            report.append(AuditFinding(.claimedOverlapsTiled, window: window))
        }
        for (key, context) in spaceContexts {
            let live = Set(
                store.workspaces(for: key.monitor).flatMap {
                    $0.state.columns.flatMap { $0 } + Array($0.floating.keys)
                })
            for window in context.windowIDs.intersection(live) {
                report.append(
                    AuditFinding(
                        .hibernatedAlsoLive, monitor: key.monitor, window: window))
            }
        }
        for window in deferred.regionHolds
        where tiled.contains(window) || floating.contains(window) {
            report.append(AuditFinding(.panelDecisionInStore, window: window))
        }
        return report
    }
}

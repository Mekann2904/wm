import Foundation

public struct WorkspaceAddress: Equatable, Hashable, CustomStringConvertible {
    public let monitor: MonitorId
    public let workspaceID: Int

    public init(monitor: MonitorId, workspaceID: Int) {
        self.monitor = monitor
        self.workspaceID = workspaceID
    }

    public var description: String { "(monitor \(monitor), workspace \(workspaceID))" }
}

public enum Invariant: String, CaseIterable, Equatable {
    case windowIdZero
    case duplicateWindowInState
    case emptyColumn
    case groupsInvalid
    case displayedPageInvalid
    case nextGroupIdNotAhead
    case viewportNegative
    case groupIdZero
    case floatingOverlapsTiled
    case focusedNotMember
    case pinNotMember
    case floatingFrameInvalid
    case gridOffTilesWorkspace
    case keptColumnNotFloating
    case gridOffFloatOnTheGrid
    case noWorkspace
    case workspaceIdInvalid
    case workspaceIdsNotUnique
    case activeIndexOutOfRange
    case nextWorkspaceIdBehind
    case windowInTwoWorkspaces
    case monitorIdsNotUnique
    case focusedWindowNotMember
    case pinnedOverlapsTiled
    case panelOverlapsTiled
    case claimedOverlapsTiled
    case hibernatedAlsoLive
    case archivedDuplicate
    case panelDecisionInStore
}

public struct AuditFinding: Equatable, CustomStringConvertible {
    public let invariant: Invariant
    public let monitor: MonitorId?
    public let workspaceID: Int?
    public let window: WindowId?
    public let column: Int?
    public let first: WorkspaceAddress?
    public let second: WorkspaceAddress?

    public init(
        _ invariant: Invariant,
        monitor: MonitorId? = nil,
        workspaceID: Int? = nil,
        window: WindowId? = nil,
        column: Int? = nil,
        first: WorkspaceAddress? = nil,
        second: WorkspaceAddress? = nil
    ) {
        self.invariant = invariant
        self.monitor = monitor
        self.workspaceID = workspaceID
        self.window = window
        self.column = column
        self.first = first
        self.second = second
    }

    public var description: String {
        var parts = [invariant.rawValue]
        if let monitor { parts.append("monitor=\(monitor)") }
        if let workspaceID { parts.append("workspace=\(workspaceID)") }
        if let window { parts.append("window=\(window)") }
        if let column { parts.append("column=\(column)") }
        if let first { parts.append("first=\(first)") }
        if let second { parts.append("second=\(second)") }
        return parts.joined(separator: " ")
    }
}

public typealias AuditReport = [AuditFinding]

extension AuditFinding {
    package func tagged(monitor: MonitorId, workspaceID: Int) -> AuditFinding {
        AuditFinding(
            invariant,
            monitor: monitor,
            workspaceID: workspaceID,
            window: window,
            column: column,
            first: first,
            second: second
        )
    }
}

extension WorkspaceState {
    public func audit(_ policy: LayoutPolicy = LayoutPolicy()) -> AuditReport {
        var report = Model.layoutShape(self)
        if !viewport.isFinite || viewport < 0 {
            report.append(AuditFinding(.viewportNegative))
        }
        let highestGroupID = pageGroups.map(\.id).max() ?? 0
        if nextGroupId <= highestGroupID {
            report.append(AuditFinding(.nextGroupIdNotAhead))
        }
        let zeroGroup = report.contains { $0.invariant == .groupIdZero }
        if !Model.groupsValid(self, policy: policy)
            && !report.contains(where: { $0.invariant == .groupsInvalid })
            && !zeroGroup
        {
            report.append(AuditFinding(.groupsInvalid))
        }
        if !Model.displayedPageValid(self, policy: policy) {
            report.append(
                AuditFinding(
                    .displayedPageInvalid,
                    window: displayedPage?.anchorWindow,
                    column: displayedPage?.columnCount
                )
            )
        }
        return report
    }
}

extension Model {
    public static func layoutShape(_ state: WorkspaceState) -> AuditReport {
        var report: AuditReport = []
        var seen = Set<WindowId>()
        for (columnIndex, column) in state.columns.enumerated() {
            for id in column {
                if id == 0 {
                    report.append(AuditFinding(.windowIdZero, window: id, column: columnIndex))
                }
                if !seen.insert(id).inserted {
                    report.append(
                        AuditFinding(.duplicateWindowInState, window: id, column: columnIndex)
                    )
                }
            }
            if column.isEmpty {
                report.append(AuditFinding(.emptyColumn, column: columnIndex))
            }
        }
        for group in state.pageGroups {
            if group.id == 0 {
                report.append(AuditFinding(.groupIdZero, column: group.firstColumn))
            }
            if group.id > lastGroupID || !groupRangeFits(group, state.columns.count) {
                report.append(AuditFinding(.groupsInvalid, column: group.firstColumn))
            }
        }
        return report
    }

    public static func groupRangeFits(_ group: PageGroup, _ columnCount: Int) -> Bool {
        guard group.firstColumn >= 0, group.firstColumn <= columnCount else { return false }
        let end = group.firstColumn.addingReportingOverflow(group.columnShares.count)
        return !end.overflow && end.partialValue <= columnCount
    }
}

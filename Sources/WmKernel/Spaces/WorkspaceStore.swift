import Foundation
import WmCore

public final class WorkspaceStore {
    public private(set) var monitors: [MonitorInfo] {
        didSet { updateWorkspaceRouting() }
    }
    /// The monitors' frames, kept with them: the event tap reads them on every pointer move.
    public private(set) var monitorFrames: [Box] = []
    private var workspacesByMonitor: [MonitorId: [Workspace]] = [:]
    private var activeByMonitor: [MonitorId: Int] = [:] {
        didSet { updateWorkspaceRouting() }
    }
    private var nextWorkspaceID: [MonitorId: Int] = [:]
    private var cachedWorkspaceRouting: Int = 0
    private let initialWorkspaceCount = 1

    public init(monitors: [MonitorInfo]) {
        self.monitors = monitors
        monitorFrames = monitors.map(\.frame)
        for monitor in monitors {
            workspacesByMonitor[monitor.id] = (1...initialWorkspaceCount).map { Workspace(id: $0) }
            activeByMonitor[monitor.id] = 0
            nextWorkspaceID[monitor.id] = initialWorkspaceCount
        }
        updateWorkspaceRouting()
    }

    private func updateWorkspaceRouting() {
        var fold = 0
        for monitor in monitors {
            fold = fold &* 1_024 &+ (activeByMonitor[monitor.id] ?? 0) &+ 1
        }
        cachedWorkspaceRouting = fold
    }

    public func monitor(with id: MonitorId) -> MonitorInfo? {
        monitors.first { $0.id == id }
    }

    public func monitor(at point: Point, inFrame frames: Bool = false) -> MonitorInfo? {
        monitors.first { monitor in
            let box = frames ? monitor.frame : monitor.workArea
            return point.x >= box.x && point.x < box.x + box.width
                && point.y >= box.y && point.y < box.y + box.height
        } ?? monitors.first { monitor in
            monitor.frame.contains(point)
        }
    }

    public func workspaces(for monitor: MonitorId) -> [Workspace] {
        workspacesByMonitor[monitor] ?? []
    }

    public func activeWorkspaceIndex(for monitor: MonitorId) -> Int {
        activeByMonitor[monitor] ?? 0
    }

    package func activeWorkspaceWithIndex(for monitor: MonitorId) -> (workspace: Workspace, index: Int)? {
        guard let list = workspacesByMonitor[monitor] else { return nil }
        let index = activeByMonitor[monitor] ?? 0
        guard list.indices.contains(index) else { return nil }
        return (list[index], index)
    }

    public func activeWorkspace(for monitor: MonitorId) -> Workspace? {
        activeWorkspaceWithIndex(for: monitor)?.workspace
    }

    public func workspace(id: Int, for monitor: MonitorId) -> Workspace? {
        workspaces(for: monitor).first { $0.id == id }
    }

    package struct MonitorContext {
        package let workspaces: [Workspace]
        let activeIndex: Int
        let nextID: Int

        package init(workspaces: [Workspace], activeIndex: Int, nextID: Int) {
            self.workspaces = workspaces
            self.activeIndex = activeIndex
            self.nextID = nextID
        }

    }

    package func snapshotContext(for monitor: MonitorId) -> MonitorContext {
        MonitorContext(
            workspaces: workspaces(for: monitor),
            activeIndex: activeWorkspaceIndex(for: monitor),
            nextID: nextWorkspaceID[monitor] ?? initialWorkspaceCount
        )
    }

    package func installContext(_ context: MonitorContext?, for monitor: MonitorId) {
        guard self.monitor(with: monitor) != nil else { return }
        workspacesByMonitor[monitor] = context?.workspaces ?? [Workspace(id: 1)]
        activeByMonitor[monitor] = context?.activeIndex ?? 0
        nextWorkspaceID[monitor] = context?.nextID ?? initialWorkspaceCount
    }

    package func location(of id: WindowId) -> (monitor: MonitorId, index: Int)? {
        for monitor in monitors {
            for (index, workspace) in workspaces(for: monitor.id).enumerated() {
                if workspace.state.columns.contains(where: { $0.contains(id) })
                    || workspace.floating[id] != nil
                {
                    return (monitor.id, index)
                }
            }
        }
        return nil
    }

    /// Every display's active workspace folded into one number, a thousand and twenty-four per
    /// display, for the keys that must change when a display switches workspace. The fold wraps:
    /// with checked arithmetic a seventh display trapped. One walk over the displays, nothing
    /// allocated: the event tap asks on every pointer move. (Dec 18)
    package func workspaceRouting() -> Int {
        cachedWorkspaceRouting
    }

    package func tiledLocation(of id: WindowId) -> (monitor: MonitorId, index: Int)? {
        for monitor in monitors.reversed() {
            let list = workspacesByMonitor[monitor.id] ?? []
            for index in list.indices.reversed() {
                for column in list[index].state.columns {
                    if column.contains(id) {
                        return (monitor.id, index)
                    }
                }
            }
        }
        return nil
    }

    package func floatingLocation(of id: WindowId) -> (monitor: MonitorId, index: Int)? {
        for monitor in monitors.reversed() {
            let list = workspacesByMonitor[monitor.id] ?? []
            for index in list.indices.reversed() {
                if list[index].floating[id] != nil {
                    return (monitor.id, index)
                }
            }
        }
        return nil
    }

    func contains(_ workspace: Workspace, on monitor: MonitorId) -> Bool {
        workspaces(for: monitor).contains { $0 === workspace }
    }

    public func setActiveWorkspace(index: Int, for monitor: MonitorId) {
        let list = workspacesByMonitor[monitor] ?? []
        guard list.indices.contains(index) else { return }
        activeByMonitor[monitor] = index
    }

    public func index(ofWorkspace id: Int, for monitor: MonitorId) -> Int? {
        workspacesByMonitor[monitor]?.firstIndex { $0.id == id }
    }

    @discardableResult
    public func ensureWorkspace(id: Int, for monitor: MonitorId) -> Workspace? {
        guard id > 0, var list = workspacesByMonitor[monitor] else { return nil }
        if let existing = list.first(where: { $0.id == id }) { return existing }
        let activeID = activeWorkspace(for: monitor)?.id
        let workspace = Workspace(id: id)
        list.append(workspace)
        list.sort { $0.id < $1.id }
        workspacesByMonitor[monitor] = list
        nextWorkspaceID[monitor] = max(nextWorkspaceID[monitor] ?? 0, id)
        activeByMonitor[monitor] = activeID.flatMap { active in list.firstIndex { $0.id == active } } ?? 0
        return workspace
    }

    @discardableResult
    public func selectWorkspace(id: Int, for monitor: MonitorId) -> (previous: Int, next: Int)? {
        guard ensureWorkspace(id: id, for: monitor) != nil,
            let next = index(ofWorkspace: id, for: monitor)
        else { return nil }
        let previous = activeWorkspaceIndex(for: monitor)
        activeByMonitor[monitor] = next
        return (previous, next)
    }

    public func adjacentWorkspace(for monitor: MonitorId, direction: Int) -> Int? {
        let list = workspacesByMonitor[monitor] ?? []
        let index = activeByMonitor[monitor] ?? 0
        guard list.indices.contains(index) else { return nil }
        let next = index + (direction > 0 ? 1 : -1)
        guard list.indices.contains(next) else { return nil }
        return next
    }

    public func adjacentWorkspaceID(beyond id: Int, direction: Int, for monitor: MonitorId) -> Int? {
        guard let list = workspacesByMonitor[monitor] else { return nil }
        if direction > 0 {
            return list.first { $0.id > id }?.id
        }
        return list.last { $0.id < id }?.id
    }

    /// Installs a workspace list whole. A workspace whose `keptGrid` is set is off the grid and
    /// carries the layout it returns with; nil installs it on the grid.
    @discardableResult
    public func install(
        workspaces entries: [(id: Int, state: WorkspaceState, floating: [WindowId: Box], keptGrid: WorkspaceState?)],
        activeID: Int,
        for monitor: MonitorId
    ) -> Bool {
        guard self.monitor(with: monitor) != nil, !entries.isEmpty else { return false }
        let ids = entries.map(\.id)
        guard ids.allSatisfy({ $0 >= 1 }), Set(ids).count == ids.count, ids.contains(activeID) else {
            return false
        }
        let installed = entries
            .sorted { $0.id < $1.id }
            .map { entry -> Workspace in
                let workspace = Workspace(id: entry.id)
                workspace.state = entry.state
                workspace.floating = entry.floating
                workspace.grid = entry.keptGrid.map { .off(kept: $0) } ?? .on
                return workspace
            }
        workspacesByMonitor[monitor] = installed
        activeByMonitor[monitor] = installed.firstIndex { $0.id == activeID }
        nextWorkspaceID[monitor] = ids.max() ?? 1
        return true
    }

    public func resetToDefaults() {
        for monitor in monitors {
            workspacesByMonitor[monitor.id] = (1...initialWorkspaceCount).map { Workspace(id: $0) }
            activeByMonitor[monitor.id] = 0
            nextWorkspaceID[monitor.id] = initialWorkspaceCount
        }
    }

    public func workspaceIDs(for monitor: MonitorId) -> [Int] {
        (workspacesByMonitor[monitor] ?? []).map { $0.id }
    }

    public func pruneEmptyInactive(for monitor: MonitorId) -> [Int: Int] {
        guard let old = workspacesByMonitor[monitor], old.count > 1 else {
            return Dictionary(uniqueKeysWithValues: (workspacesByMonitor[monitor] ?? []).indices.map { ($0, $0) })
        }
        let active = activeByMonitor[monitor] ?? 0
        let activeID = old.indices.contains(active) ? old[active].id : old[0].id
        var kept: [Workspace] = []
        var mapping: [Int: Int] = [:]
        for (index, workspace) in old.enumerated() {
            guard workspace.id == activeID || !workspace.state.columns.isEmpty || !workspace.floating.isEmpty
            else { continue }
            mapping[index] = kept.count
            kept.append(workspace)
        }
        guard kept.count != old.count else { return mapping }
        workspacesByMonitor[monitor] = kept
        activeByMonitor[monitor] = mapping[active] ?? 0
        return mapping
    }

    /// Adds workspaces of a context whose windows now belong to this display. A workspace id
    /// already in use is moved to the next free id; the active workspace object stays active.
    func appendWorkspaces(_ incoming: [Workspace], for monitor: MonitorId) {
        guard var list = workspacesByMonitor[monitor], !incoming.isEmpty else { return }
        let active = activeWorkspace(for: monitor)
        var seen = Set(list.map(\.id))
        var reserved = seen.union(incoming.map(\.id))
        var replacement = 1
        for workspace in incoming {
            let original = workspace.id
            if !seen.insert(original).inserted {
                while reserved.contains(replacement) { replacement += 1 }
                workspace.id = replacement
                reserved.insert(replacement)
            }
            list.append(workspace)
        }
        list.sort { $0.id < $1.id }
        workspacesByMonitor[monitor] = list
        activeByMonitor[monitor] = active.flatMap { workspace in
            list.firstIndex { $0 === workspace }
        } ?? 0
        nextWorkspaceID[monitor] = max(nextWorkspaceID[monitor] ?? 0, list.map(\.id).max() ?? 0)
    }

    @discardableResult
    func graftContext(
        _ context: MonitorContext,
        originIdentity: String,
        into survivor: MonitorId
    ) -> [Workspace] {
        guard var list = workspacesByMonitor[survivor] else { return [] }
        let originActiveID = context.workspaces.indices.contains(context.activeIndex)
            ? context.workspaces[context.activeIndex].id : nil
        let movable = context.workspaces.filter { !$0.state.columns.isEmpty || !$0.floating.isEmpty }
        guard !movable.isEmpty else { return [] }
        var seen = Set(list.map(\.id))
        var reserved = seen.union(movable.map(\.id))
        var replacementID = 1
        var grafted: [Workspace] = []
        for workspace in movable {
            let original = workspace.id
            workspace.wasActiveOnOrigin = original == originActiveID
            workspace.graftedFrom = originIdentity
            workspace.graftedOriginID = original
            if !seen.insert(original).inserted {
                while reserved.contains(replacementID) { replacementID += 1 }
                workspace.id = replacementID
                reserved.insert(replacementID)
            }
            grafted.append(workspace)
        }
        let active = activeWorkspace(for: survivor)
        list.append(contentsOf: grafted)
        list.sort { $0.id < $1.id }
        workspacesByMonitor[survivor] = list
        activeByMonitor[survivor] = active.flatMap { ws in list.firstIndex { $0 === ws } } ?? 0
        nextWorkspaceID[survivor] = max(nextWorkspaceID[survivor] ?? 0, list.map(\.id).max() ?? 0)
        return grafted
    }

    struct GraftExtraction {
        package let workspaces: [Workspace]
        let survivorActive: Workspace?
        let holderFrame: Box?
        /// The monitors whose context lost a graft: a holder that showed it is laid out out again.
        let holders: [MonitorId]
    }

    func extractGraftedWorkspaces(originIdentity: String) -> GraftExtraction? {
        var extracted: [Workspace] = []
        var survivorActive: Workspace?
        var holderFrame: Box?
        var holders: [MonitorId] = []
        var usedIDs = Set<Int>()
        for monitor in monitors {
            let list = workspaces(for: monitor.id)
            let isGrafted = list.filter { $0.graftedFrom == originIdentity }
            guard !isGrafted.isEmpty else { continue }
            if holderFrame == nil { holderFrame = monitor.frame }
            holders.append(monitor.id)
            let active = activeWorkspace(for: monitor.id)
            if let active, active.graftedFrom == originIdentity { survivorActive = active }
            let remaining = list.filter { $0.graftedFrom != originIdentity }
            for workspace in isGrafted {
                guard !workspace.state.columns.isEmpty || !workspace.floating.isEmpty else {
                    workspace.graftedFrom = nil
                    workspace.graftedOriginID = nil
                    continue
                }
                if let origin = workspace.graftedOriginID {
                    if usedIDs.insert(origin).inserted {
                        workspace.id = origin
                    } else {
                        let next = max(usedIDs.max() ?? 0, origin) + 1
                        usedIDs.insert(next)
                        workspace.id = next
                    }
                } else {
                    if !usedIDs.insert(workspace.id).inserted {
                        let next = (usedIDs.max() ?? 0) + 1
                        usedIDs.insert(next)
                        workspace.id = next
                    }
                }
                workspace.graftedFrom = nil
                workspace.graftedOriginID = nil
                extracted.append(workspace)
            }
            if remaining.isEmpty {
                workspacesByMonitor[monitor.id] = [Workspace(id: 1)]
                activeByMonitor[monitor.id] = 0
                nextWorkspaceID[monitor.id] = 1
            } else {
                workspacesByMonitor[monitor.id] = remaining
                activeByMonitor[monitor.id] = active.flatMap { ws in remaining.firstIndex { $0 === ws } } ?? 0
                nextWorkspaceID[monitor.id] = max(nextWorkspaceID[monitor.id] ?? 0, remaining.map(\.id).max() ?? 0)
            }
        }
        guard !extracted.isEmpty || !holders.isEmpty else { return nil }
        extracted.sort { $0.id < $1.id }
        return GraftExtraction(
            workspaces: extracted, survivorActive: survivorActive, holderFrame: holderFrame, holders: holders
        )
    }

    package func replaceMonitorsPreservingContexts(_ newMonitors: [MonitorInfo]) {
        guard !newMonitors.isEmpty else { return }
        let survivors = Set(newMonitors.map(\.id))
        workspacesByMonitor = workspacesByMonitor.filter { survivors.contains($0.key) }
        activeByMonitor = activeByMonitor.filter { survivors.contains($0.key) }
        nextWorkspaceID = nextWorkspaceID.filter { survivors.contains($0.key) }
        monitors = newMonitors
        monitorFrames = newMonitors.map(\.frame)
        for monitor in newMonitors where workspacesByMonitor[monitor.id] == nil { installContext(nil, for: monitor.id) }
    }

}

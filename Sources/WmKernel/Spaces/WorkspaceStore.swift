import Foundation
import WmCore

public final class WorkspaceStore {
    private struct MonitorEntry {
        let id: MonitorId
        var workspaces: [Workspace]
        var activeIndex: Int
        var nextID: Int
    }

    public private(set) var monitors: [MonitorInfo] {
        didSet { updateWorkspaceRouting() }
    }
    /// The monitors' frames, kept with them: the event tap reads them on every pointer move.
    public private(set) var monitorFrames: [Box] = []
    private var entries: [MonitorEntry] = []
    private var cachedWorkspaceRouting: Int = 0
    private let initialWorkspaceCount = 1

    public init(monitors: [MonitorInfo]) {
        self.monitors = monitors
        monitorFrames = monitors.map(\.frame)
        entries.reserveCapacity(monitors.count)
        for monitor in monitors {
            entries.append(
                MonitorEntry(
                    id: monitor.id,
                    workspaces: (1...initialWorkspaceCount).map { Workspace(id: $0) },
                    activeIndex: 0,
                    nextID: initialWorkspaceCount
                )
            )
        }
        updateWorkspaceRouting()
    }

    @inline(__always)
    private func entryIndex(for monitor: MonitorId) -> Int? {
        for index in 0..<entries.count {
            if entries[index].id == monitor { return index }
        }
        return nil
    }

    private func updateWorkspaceRouting() {
        var fold = 0
        for index in 0..<entries.count {
            fold = fold &* 1_024 &+ entries[index].activeIndex &+ 1
        }
        cachedWorkspaceRouting = fold
    }

    public func monitor(with id: MonitorId) -> MonitorInfo? {
        for monitor in monitors {
            if monitor.id == id { return monitor }
        }
        return nil
    }

    public func monitor(at point: Point, inFrame frames: Bool = false) -> MonitorInfo? {
        for monitor in monitors {
            let box = frames ? monitor.frame : monitor.workArea
            if point.x >= box.x && point.x < box.x + box.width
                && point.y >= box.y && point.y < box.y + box.height
            {
                return monitor
            }
        }
        for monitor in monitors {
            if monitor.frame.contains(point) { return monitor }
        }
        return nil
    }

    public func workspaces(for monitor: MonitorId) -> [Workspace] {
        guard let i = entryIndex(for: monitor) else { return [] }
        return entries[i].workspaces
    }

    public func activeWorkspaceIndex(for monitor: MonitorId) -> Int {
        guard let i = entryIndex(for: monitor) else { return 0 }
        return entries[i].activeIndex
    }

    package func activeWorkspaceWithIndex(for monitor: MonitorId) -> (workspace: Workspace, index: Int)? {
        guard let i = entryIndex(for: monitor) else { return nil }
        let list = entries[i].workspaces
        let index = entries[i].activeIndex
        guard index >= 0 && index < list.count else { return nil }
        return (list[index], index)
    }

    public func activeWorkspace(for monitor: MonitorId) -> Workspace? {
        activeWorkspaceWithIndex(for: monitor)?.workspace
    }

    public func workspace(id: Int, for monitor: MonitorId) -> Workspace? {
        guard let i = entryIndex(for: monitor) else { return nil }
        for workspace in entries[i].workspaces {
            if workspace.id == id { return workspace }
        }
        return nil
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
        guard let i = entryIndex(for: monitor) else {
            return MonitorContext(workspaces: [], activeIndex: 0, nextID: initialWorkspaceCount)
        }
        return MonitorContext(
            workspaces: entries[i].workspaces,
            activeIndex: entries[i].activeIndex,
            nextID: entries[i].nextID
        )
    }

    package func installContext(_ context: MonitorContext?, for monitor: MonitorId) {
        guard let i = entryIndex(for: monitor) else { return }
        entries[i].workspaces = context?.workspaces ?? [Workspace(id: 1)]
        entries[i].activeIndex = context?.activeIndex ?? 0
        entries[i].nextID = context?.nextID ?? initialWorkspaceCount
        updateWorkspaceRouting()
    }

    package func location(of id: WindowId) -> (monitor: MonitorId, index: Int)? {
        for m in 0..<entries.count {
            let monitorID = entries[m].id
            let list = entries[m].workspaces
            for index in 0..<list.count {
                let workspace = list[index]
                let columns = workspace.state.columns
                for c in 0..<columns.count {
                    if columns[c].contains(id) {
                        return (monitorID, index)
                    }
                }
                if !workspace.floating.isEmpty && workspace.floating[id] != nil {
                    return (monitorID, index)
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
        var m = entries.count - 1
        while m >= 0 {
            let monitorID = entries[m].id
            let list = entries[m].workspaces
            var index = list.count - 1
            while index >= 0 {
                let columns = list[index].state.columns
                for c in 0..<columns.count {
                    if columns[c].contains(id) {
                        return (monitorID, index)
                    }
                }
                index -= 1
            }
            m -= 1
        }
        return nil
    }

    package func floatingLocation(of id: WindowId) -> (monitor: MonitorId, index: Int)? {
        var m = entries.count - 1
        while m >= 0 {
            let monitorID = entries[m].id
            let list = entries[m].workspaces
            var index = list.count - 1
            while index >= 0 {
                let floating = list[index].floating
                if !floating.isEmpty && floating[id] != nil {
                    return (monitorID, index)
                }
                index -= 1
            }
            m -= 1
        }
        return nil
    }

    func contains(_ workspace: Workspace, on monitor: MonitorId) -> Bool {
        guard let i = entryIndex(for: monitor) else { return false }
        for item in entries[i].workspaces {
            if item === workspace { return true }
        }
        return false
    }

    public func setActiveWorkspace(index: Int, for monitor: MonitorId) {
        guard let i = entryIndex(for: monitor), entries[i].workspaces.indices.contains(index) else { return }
        entries[i].activeIndex = index
        updateWorkspaceRouting()
    }

    public func index(ofWorkspace id: Int, for monitor: MonitorId) -> Int? {
        guard let i = entryIndex(for: monitor) else { return nil }
        let list = entries[i].workspaces
        for index in 0..<list.count {
            if list[index].id == id { return index }
        }
        return nil
    }

    @discardableResult
    public func ensureWorkspace(id: Int, for monitor: MonitorId) -> Workspace? {
        guard id > 0, let i = entryIndex(for: monitor) else { return nil }
        var list = entries[i].workspaces
        if let existing = list.first(where: { $0.id == id }) { return existing }
        let activeIdx = entries[i].activeIndex
        let activeID = list.indices.contains(activeIdx) ? list[activeIdx].id : nil
        let workspace = Workspace(id: id)
        list.append(workspace)
        list.sort { $0.id < $1.id }
        entries[i].workspaces = list
        entries[i].nextID = max(entries[i].nextID, id)
        entries[i].activeIndex = activeID.flatMap { active in list.firstIndex { $0.id == active } } ?? 0
        updateWorkspaceRouting()
        return workspace
    }

    @discardableResult
    public func selectWorkspace(id: Int, for monitor: MonitorId) -> (previous: Int, next: Int)? {
        guard ensureWorkspace(id: id, for: monitor) != nil,
            let i = entryIndex(for: monitor),
            let next = entries[i].workspaces.firstIndex(where: { $0.id == id })
        else { return nil }
        let previous = entries[i].activeIndex
        entries[i].activeIndex = next
        updateWorkspaceRouting()
        return (previous, next)
    }

    public func adjacentWorkspace(for monitor: MonitorId, direction: Int) -> Int? {
        guard let i = entryIndex(for: monitor) else { return nil }
        let list = entries[i].workspaces
        let index = entries[i].activeIndex
        guard list.indices.contains(index) else { return nil }
        let next = index + (direction > 0 ? 1 : -1)
        guard list.indices.contains(next) else { return nil }
        return next
    }

    public func adjacentWorkspaceID(beyond id: Int, direction: Int, for monitor: MonitorId) -> Int? {
        guard let i = entryIndex(for: monitor) else { return nil }
        let list = entries[i].workspaces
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
        guard let i = entryIndex(for: monitor), !entries.isEmpty else { return false }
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
        self.entries[i].workspaces = installed
        self.entries[i].activeIndex = installed.firstIndex { $0.id == activeID } ?? 0
        self.entries[i].nextID = ids.max() ?? 1
        updateWorkspaceRouting()
        return true
    }

    public func resetToDefaults() {
        for i in 0..<entries.count {
            entries[i].workspaces = (1...initialWorkspaceCount).map { Workspace(id: $0) }
            entries[i].activeIndex = 0
            entries[i].nextID = initialWorkspaceCount
        }
        updateWorkspaceRouting()
    }

    public func workspaceIDs(for monitor: MonitorId) -> [Int] {
        guard let i = entryIndex(for: monitor) else { return [] }
        return entries[i].workspaces.map(\.id)
    }

    public func pruneEmptyInactive(for monitor: MonitorId) -> [Int: Int] {
        guard let i = entryIndex(for: monitor) else { return [:] }
        let old = entries[i].workspaces
        guard old.count > 1 else {
            return Dictionary(uniqueKeysWithValues: old.indices.map { ($0, $0) })
        }
        let active = entries[i].activeIndex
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
        entries[i].workspaces = kept
        entries[i].activeIndex = mapping[active] ?? 0
        updateWorkspaceRouting()
        return mapping
    }

    /// Adds workspaces of a context whose windows now belong to this display. A workspace id
    /// already in use is moved to the next free id; the active workspace object stays active.
    func appendWorkspaces(_ incoming: [Workspace], for monitor: MonitorId) {
        guard let i = entryIndex(for: monitor), !incoming.isEmpty else { return }
        var list = entries[i].workspaces
        let activeIdx = entries[i].activeIndex
        let active = list.indices.contains(activeIdx) ? list[activeIdx] : nil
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
        entries[i].workspaces = list
        entries[i].activeIndex = active.flatMap { workspace in
            list.firstIndex { $0 === workspace }
        } ?? 0
        entries[i].nextID = max(entries[i].nextID, list.map(\.id).max() ?? 0)
        updateWorkspaceRouting()
    }

    @discardableResult
    func graftContext(
        _ context: MonitorContext,
        originIdentity: String,
        into survivor: MonitorId
    ) -> [Workspace] {
        guard let i = entryIndex(for: survivor) else { return [] }
        var list = entries[i].workspaces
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
        let activeIdx = entries[i].activeIndex
        let active = list.indices.contains(activeIdx) ? list[activeIdx] : nil
        list.append(contentsOf: grafted)
        list.sort { $0.id < $1.id }
        entries[i].workspaces = list
        entries[i].activeIndex = active.flatMap { ws in list.firstIndex { $0 === ws } } ?? 0
        entries[i].nextID = max(entries[i].nextID, list.map(\.id).max() ?? 0)
        updateWorkspaceRouting()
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
        for i in 0..<entries.count {
            let monitor = monitors[i]
            let list = entries[i].workspaces
            let isGrafted = list.filter { $0.graftedFrom == originIdentity }
            guard !isGrafted.isEmpty else { continue }
            if holderFrame == nil { holderFrame = monitor.frame }
            holders.append(monitor.id)
            let activeIdx = entries[i].activeIndex
            let active = list.indices.contains(activeIdx) ? list[activeIdx] : nil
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
                entries[i].workspaces = [Workspace(id: 1)]
                entries[i].activeIndex = 0
                entries[i].nextID = 1
            } else {
                entries[i].workspaces = remaining
                entries[i].activeIndex = active.flatMap { ws in remaining.firstIndex { $0 === ws } } ?? 0
                entries[i].nextID = max(entries[i].nextID, remaining.map(\.id).max() ?? 0)
            }
        }
        guard !extracted.isEmpty || !holders.isEmpty else { return nil }
        updateWorkspaceRouting()
        extracted.sort { $0.id < $1.id }
        return GraftExtraction(
            workspaces: extracted, survivorActive: survivorActive, holderFrame: holderFrame, holders: holders
        )
    }

    package func replaceMonitorsPreservingContexts(_ newMonitors: [MonitorInfo]) {
        guard !newMonitors.isEmpty else { return }
        var preserved: [MonitorId: MonitorEntry] = [:]
        preserved.reserveCapacity(entries.count)
        for entry in entries { preserved[entry.id] = entry }
        var nextEntries: [MonitorEntry] = []
        nextEntries.reserveCapacity(newMonitors.count)
        for monitor in newMonitors {
            if let existing = preserved[monitor.id] {
                nextEntries.append(existing)
            } else {
                nextEntries.append(
                    MonitorEntry(
                        id: monitor.id,
                        workspaces: [Workspace(id: 1)],
                        activeIndex: 0,
                        nextID: initialWorkspaceCount
                    )
                )
            }
        }
        entries = nextEntries
        monitorFrames = newMonitors.map(\.frame)
        monitors = newMonitors
    }

}

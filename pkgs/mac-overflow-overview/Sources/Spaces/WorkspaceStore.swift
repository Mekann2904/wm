import AppKit
import CoreGraphics
import Foundation

public typealias MonitorId = CGDirectDisplayID

struct DisplayIdentity: Hashable {
    let value: String

    init(uuid: String?, runtime: MonitorId) {
        value = uuid.flatMap { UUID(uuidString: $0)?.uuidString } ?? "runtime:\(runtime)"
    }

    init(value: String) {
        self.value = value
    }
}

public struct MonitorInfo {
    public let id: MonitorId
    public let uuid: String?
    public let workArea: Box
    public let frame: Box
    public let backingScale: Double

    public init(
        id: MonitorId,
        workArea: Box,
        frame: Box,
        backingScale: Double = 1,
        uuid: String? = nil
    ) {
        self.id = id
        self.uuid = uuid
        self.workArea = workArea
        self.frame = frame
        self.backingScale = max(backingScale, 1)
    }

    var display: DisplayIdentity { DisplayIdentity(uuid: uuid, runtime: id) }
    var displayIdentity: String { display.value }

    public static func all() -> [MonitorInfo] {
        var result: [MonitorInfo] = []
        let primaryMaxY = NSScreen.screens.first.map { screen in
            let frame = screen.frame
            return frame.origin.y + frame.height
        } ?? 0

        struct Candidate {
            let screen: NSScreen
            let displayID: MonitorId
            let isBuiltIn: Bool
        }
        let candidates = NSScreen.screens.compactMap { screen -> Candidate? in
            let deviceID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            guard let displayID = deviceID?.uint32Value else { return nil }
            return Candidate(screen: screen, displayID: displayID, isBuiltIn: CGDisplayIsBuiltin(displayID) == 1)
        }
        let anyBuiltIn = candidates.contains { $0.isBuiltIn }

        for candidate in candidates {
            let screen = candidate.screen
            let visible = screen.visibleFrame
            let full = screen.frame
            let barReserve = MonitorInfo.showsBar(isBuiltIn: candidate.isBuiltIn, anyBuiltInPresent: anyBuiltIn)
                ? barTopReservation(
                    nativeTopInset: full.maxY - visible.maxY,
                    barHeight: BarStyle.barHeight
                )
                : 0
            let workArea = Box(
                x: Double(visible.origin.x),
                y: Double(primaryMaxY - (visible.origin.y + visible.height) + barReserve),
                width: Double(visible.width),
                height: Double(visible.height - barReserve)
            )
            let frame = Box(
                x: Double(full.origin.x),
                y: Double(primaryMaxY - (full.origin.y + full.height)),
                width: Double(full.width),
                height: Double(full.height)
            )
            result.append(
                MonitorInfo(
                    id: candidate.displayID,
                    workArea: workArea,
                    frame: frame,
                    backingScale: Double(screen.backingScaleFactor),
                    uuid: CGDisplayCreateUUIDFromDisplayID(candidate.displayID).map {
                        CFUUIDCreateString(nil, $0.takeRetainedValue()) as String
                    }
                )
            )
        }
        return result
    }

    public static func barTopReservation(
        nativeTopInset: Double,
        barHeight: Double
    ) -> Double {
        max(0, barHeight - nativeTopInset)
    }

    public static func showsBar(isBuiltIn: Bool, anyBuiltInPresent: Bool) -> Bool {
        isBuiltIn || !anyBuiltInPresent
    }
}

public final class Workspace {
    public internal(set) var id: Int
    public var state = WorkspaceState()
    public var floating: [WindowId: Box] = [:]
    public var maximized: WindowId?
    public var zen: WindowId?
    public var zenMaximized = false
    public var overlayRetreat = false
    public internal(set) var graftedFrom: String?
    public internal(set) var graftedOriginID: Int?
    public internal(set) var wasActiveOnOrigin = false

    public init(id: Int) {
        self.id = id
    }
}

public final class WorkspaceStore {
    public private(set) var monitors: [MonitorInfo]
    private var workspacesByMonitor: [MonitorId: [Workspace]] = [:]
    private var activeByMonitor: [MonitorId: Int] = [:]
    private var nextWorkspaceID: [MonitorId: Int] = [:]
    private let initialWorkspaceCount = 1

    public init(monitors: [MonitorInfo]) {
        self.monitors = monitors
        for monitor in monitors {
            workspacesByMonitor[monitor.id] = (1...initialWorkspaceCount).map { Workspace(id: $0) }
            activeByMonitor[monitor.id] = 0
            nextWorkspaceID[monitor.id] = initialWorkspaceCount
        }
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

    public func activeWorkspace(for monitor: MonitorId) -> Workspace? {
        let list = workspacesByMonitor[monitor] ?? []
        let index = activeByMonitor[monitor] ?? 0
        guard list.indices.contains(index) else { return nil }
        return list[index]
    }

    public func workspace(id: Int, for monitor: MonitorId) -> Workspace? {
        workspaces(for: monitor).first { $0.id == id }
    }

    struct MonitorContext {
        let workspaces: [Workspace]
        let activeIndex: Int
        let nextID: Int
    }

    func snapshotContext(for monitor: MonitorId) -> MonitorContext {
        MonitorContext(
            workspaces: workspaces(for: monitor),
            activeIndex: activeWorkspaceIndex(for: monitor),
            nextID: nextWorkspaceID[monitor] ?? initialWorkspaceCount
        )
    }

    func installContext(_ context: MonitorContext?, for monitor: MonitorId) {
        guard self.monitor(with: monitor) != nil else { return }
        workspacesByMonitor[monitor] = context?.workspaces ?? [Workspace(id: 1)]
        activeByMonitor[monitor] = context?.activeIndex ?? 0
        nextWorkspaceID[monitor] = context?.nextID ?? initialWorkspaceCount
    }

    func location(of id: WindowId) -> (monitor: MonitorId, index: Int)? {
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

    @discardableResult
    public func install(
        workspaces entries: [(id: Int, state: WorkspaceState, floating: [WindowId: Box], maximized: WindowId?, zen: WindowId?, zenMaximized: Bool)],
        activeID: Int,
        for monitor: MonitorId
    ) -> Bool {
        guard !entries.isEmpty else { return false }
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
                workspace.maximized = entry.maximized
                workspace.zen = entry.zen
                workspace.zenMaximized = entry.zenMaximized && entry.zen != nil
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
        let kept = old.filter { workspace in
            workspace.id == activeID || !workspace.state.columns.isEmpty || !workspace.floating.isEmpty
        }
        guard !kept.isEmpty, kept.count != old.count else {
            return Dictionary(uniqueKeysWithValues: old.indices.map { ($0, $0) })
        }
        var mapping: [Int: Int] = [:]
        for oldIndex in old.indices {
            if let newIndex = kept.firstIndex(where: { $0 === old[oldIndex] }) {
                mapping[oldIndex] = newIndex
            }
        }
        workspacesByMonitor[monitor] = kept
        activeByMonitor[monitor] = kept.firstIndex(where: { $0.id == activeID }) ?? 0
        return mapping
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
        let workspaces: [Workspace]
        let survivorActive: Workspace?
        let holderFrame: Box?
    }

    func extractGraftedWorkspaces(originIdentity: String) -> GraftExtraction? {
        var extracted: [Workspace] = []
        var survivorActive: Workspace?
        var holderFrame: Box?
        for monitor in monitors {
            let list = workspaces(for: monitor.id)
            let isGrafted = list.filter { $0.graftedFrom == originIdentity }
            guard !isGrafted.isEmpty else { continue }
            if holderFrame == nil { holderFrame = monitor.frame }
            let active = activeWorkspace(for: monitor.id)
            if let active, active.graftedFrom == originIdentity { survivorActive = active }
            let remaining = list.filter { $0.graftedFrom != originIdentity }
            for workspace in isGrafted {
                guard !workspace.state.columns.isEmpty || !workspace.floating.isEmpty else {
                    workspace.graftedFrom = nil
                    workspace.graftedOriginID = nil
                    continue
                }
                if let origin = workspace.graftedOriginID { workspace.id = origin }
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
        guard !extracted.isEmpty else { return nil }
        extracted.sort { $0.id < $1.id }
        return GraftExtraction(workspaces: extracted, survivorActive: survivorActive, holderFrame: holderFrame)
    }

    func replaceMonitorsPreservingContexts(_ newMonitors: [MonitorInfo]) {
        guard !newMonitors.isEmpty else { return }
        let survivors = Set(newMonitors.map(\.id))
        workspacesByMonitor = workspacesByMonitor.filter { survivors.contains($0.key) }
        activeByMonitor = activeByMonitor.filter { survivors.contains($0.key) }
        nextWorkspaceID = nextWorkspaceID.filter { survivors.contains($0.key) }
        monitors = newMonitors
        for monitor in newMonitors where workspacesByMonitor[monitor.id] == nil { installContext(nil, for: monitor.id) }
    }

}

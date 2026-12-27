import Foundation
import WmCore

package enum StatePersistence {
    public static let currentVersion = 10

    package static var testPathOverride: String?

    public static var path: String {
        testPathOverride ?? (NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview/state.json")
    }

    public struct Snapshot: Codable, Equatable {
        public var version: Int
        public var savedAt: Double
        public var monitors: [MonitorSnapshot]
        public var lastApplied: [FrameEntry]
        public var focusedWindowID: WindowId?
        public var inactiveMonitors: [MonitorSnapshot]?
        public var visibleColumnsByDisplay: [String: Int]?
        public var panelWidthsByDisplay: [String: Double]?

        public static func == (left: Snapshot, right: Snapshot) -> Bool {
            left.version == right.version
                && left.monitors == right.monitors
                && left.lastApplied == right.lastApplied
                && left.focusedWindowID == right.focusedWindowID
                && left.inactiveMonitors == right.inactiveMonitors
                && left.visibleColumnsByDisplay == right.visibleColumnsByDisplay
                && left.panelWidthsByDisplay == right.panelWidthsByDisplay
        }

        public init(
            version: Int = currentVersion,
            savedAt: Double = 0,
            monitors: [MonitorSnapshot] = [],
            lastApplied: [FrameEntry] = [],
            focusedWindowID: WindowId? = nil,
            inactiveMonitors: [MonitorSnapshot]? = nil,
            visibleColumnsByDisplay: [String: Int]? = nil,
            panelWidthsByDisplay: [String: Double]? = nil
        ) {
            self.version = version
            self.savedAt = savedAt
            self.monitors = monitors
            self.lastApplied = lastApplied
            self.focusedWindowID = focusedWindowID
            self.inactiveMonitors = inactiveMonitors
            self.visibleColumnsByDisplay = visibleColumnsByDisplay
            self.panelWidthsByDisplay = panelWidthsByDisplay
        }
    }

    public struct MonitorSnapshot: Codable, Equatable {
        public var monitorID: MonitorId
        public var displayUUID: String?
        public var nativeSpaceID: Int?
        public var windowServerSession: String?
        public var monitorFrame: Box?
        public var visibleColumns: Int?
        public var activeWorkspaceID: Int
        public var workspaces: [WorkspaceSnapshot]
        public var pinned: [FloatingPlacement]
        public var panelWidth: Double?

        public init(
            monitorID: MonitorId,
            activeWorkspaceID: Int,
            workspaces: [WorkspaceSnapshot],
            pinned: [FloatingPlacement] = [],
            panelWidth: Double? = nil,
            displayUUID: String? = nil,
            nativeSpaceID: Int? = nil,
            windowServerSession: String? = nil,
            monitorFrame: Box? = nil,
            visibleColumns: Int? = nil
        ) {
            self.monitorID = monitorID
            self.displayUUID = displayUUID
            self.nativeSpaceID = nativeSpaceID
            self.windowServerSession = windowServerSession
            self.monitorFrame = monitorFrame
            self.visibleColumns = visibleColumns
            self.activeWorkspaceID = activeWorkspaceID
            self.workspaces = workspaces
            self.pinned = pinned
            self.panelWidth = panelWidth
        }
    }

    public struct WorkspaceSnapshot: Codable, Equatable {
        public var id: Int
        public var state: WorkspaceState
        public var floating: [FloatingPlacement]
        /// The layout a workspace whose grid is off returns with. Nil while the grid is on, so a
        /// file from before the grid restores with every workspace on it.
        public var keptGrid: WorkspaceState?
        public var graftedFrom: String?
        public var graftedOriginID: Int?
        public var wasActiveOnOrigin: Bool?

        public init(
            id: Int,
            state: WorkspaceState,
            floating: [FloatingPlacement] = [],
            keptGrid: WorkspaceState? = nil,
            graftedFrom: String? = nil,
            graftedOriginID: Int? = nil,
            wasActiveOnOrigin: Bool? = nil
        ) {
            self.id = id
            self.state = state
            self.floating = floating
            self.keptGrid = keptGrid
            self.graftedFrom = graftedFrom
            self.graftedOriginID = graftedOriginID
            self.wasActiveOnOrigin = wasActiveOnOrigin
        }

        public var floatingFrames: [WindowId: Box] {
            Dictionary(uniqueKeysWithValues: floating.map { ($0.id, $0.frame) })
        }

        @inline(__always)
        private static func sameState(_ lhs: WorkspaceState, _ rhs: WorkspaceState) -> Bool {
            guard lhs.viewport == rhs.viewport,
                lhs.focused == rhs.focused,
                lhs.displayedPage == rhs.displayedPage,
                lhs.nextGroupId == rhs.nextGroupId
            else { return false }
            let lc = lhs.columns
            let rc = rhs.columns
            guard lc.count == rc.count else { return false }
            let sameColumnsBuffer = lc.withUnsafeBufferPointer { a in
                rc.withUnsafeBufferPointer { b in
                    a.baseAddress == b.baseAddress
                }
            }
            if !sameColumnsBuffer && lc != rc { return false }
            let lg = lhs.pageGroups
            let rg = rhs.pageGroups
            guard lg.count == rg.count else { return false }
            if !lg.isEmpty {
                let sameGroupsBuffer = lg.withUnsafeBufferPointer { a in
                    rg.withUnsafeBufferPointer { b in
                        a.baseAddress == b.baseAddress
                    }
                }
                if !sameGroupsBuffer && lg != rg { return false }
            }
            return true
        }

        public static func == (lhs: WorkspaceSnapshot, rhs: WorkspaceSnapshot) -> Bool {
            guard lhs.id == rhs.id,
                lhs.graftedFrom == rhs.graftedFrom,
                lhs.graftedOriginID == rhs.graftedOriginID,
                lhs.wasActiveOnOrigin == rhs.wasActiveOnOrigin,
                sameState(lhs.state, rhs.state),
                lhs.floating == rhs.floating
            else { return false }
            switch (lhs.keptGrid, rhs.keptGrid) {
            case (nil, nil): return true
            case let (l?, r?): return sameState(l, r)
            default: return false
            }
        }
    }

    public enum FloatingDisposition: String, Codable, Equatable {
        case naturallyFloating
        case userFloating
        case writeFailureFloating
        case gridOffFloating

        public init?(tilingMode: TilingMode) {
            switch tilingMode {
            case .tiled: return nil
            case .userFloating: self = .userFloating
            case .writeFailureFloating: self = .writeFailureFloating
            case .gridOffFloating: self = .gridOffFloating
            }
        }

        public var tilingMode: TilingMode? {
            switch self {
            case .naturallyFloating: nil
            case .userFloating: .userFloating
            case .writeFailureFloating: .writeFailureFloating
            case .gridOffFloating: .gridOffFloating
            }
        }
    }

    public struct FloatingPlacement: Codable, Equatable {
        public var id: WindowId
        public var disposition: FloatingDisposition
        public var frame: Box

        public init(id: WindowId, disposition: FloatingDisposition, frame: Box) {
            self.id = id
            self.disposition = disposition
            self.frame = frame
        }
    }

    public struct FrameEntry: Codable, Equatable {
        public var id: WindowId
        public var box: Box

        public init(id: WindowId, box: Box) {
            self.id = id
            self.box = box
        }
    }

    public static func isValid(_ snapshot: Snapshot) -> Bool {
        rejection(of: snapshot) == nil
    }

    public static func rejection(of snapshot: Snapshot) -> String? {
        guard snapshot.version == currentVersion else { return "version \(snapshot.version)" }
        var monitorIDs = Set<MonitorId>()
        var displayUUIDs = Set<String>()
        var windowIDs = Set<WindowId>()

        for monitor in snapshot.monitors {
            guard monitorIDs.insert(monitor.monitorID).inserted else { return "monitor \(monitor.monitorID) twice" }
            if let uuid = monitor.displayUUID {
                guard let normalized = UUID(uuidString: uuid)?.uuidString,
                    displayUUIDs.insert(normalized).inserted else { return "display \(uuid) twice" }
            }
        }
        for monitor in snapshot.inactiveMonitors ?? [] {
            guard monitor.nativeSpaceID != nil, let session = monitor.windowServerSession, !session.isEmpty else {
                return "inactive monitor \(monitor.monitorID) without a space or a session"
            }
        }
        var owners = Set<String>()
        for monitor in snapshot.monitors + (snapshot.inactiveMonitors ?? []) {
            if let uuid = monitor.displayUUID, UUID(uuidString: uuid) == nil { return "display \(uuid) is not a UUID" }
            let identity = monitor.displayUUID.flatMap { UUID(uuidString: $0)?.uuidString } ?? "runtime:\(monitor.monitorID)"
            guard owners.insert("\(identity):\(monitor.nativeSpaceID ?? 0)").inserted else {
                return "monitor \(monitor.monitorID) shares a display and space with another"
            }
            if let space = monitor.nativeSpaceID, space <= 0 { return "monitor \(monitor.monitorID) has space \(space)" }
            if monitor.windowServerSession?.isEmpty == true { return "monitor \(monitor.monitorID) has an empty session" }
            let workspaceIDs = Set(monitor.workspaces.map(\.id))
            guard workspaceIDs.count == monitor.workspaces.count,
                workspaceIDs.contains(monitor.activeWorkspaceID)
            else { return "monitor \(monitor.monitorID) has duplicate workspace ids or no active workspace" }

            for workspace in monitor.workspaces {
                let shape = Model.layoutShape(workspace.state)
                guard shape.isEmpty else {
                    return "workspace \(workspace.id) has an empty column or a zero id"
                }
                let columns = workspace.state.columns
                let tiled = columns.flatMap { $0 }
                for id in tiled where !windowIDs.insert(id).inserted {
                    return "window \(id) is tiled in two workspaces"
                }
                for placement in workspace.floating {
                    guard placement.id != 0 else { return "a floating window has a zero id" }
                    guard windowIDs.insert(placement.id).inserted else {
                        return "window \(placement.id) is placed in two workspaces"
                    }
                }
                if let kept = workspace.keptGrid {
                    guard columns.isEmpty else {
                        return "workspace \(workspace.id) has a column while its grid is off"
                    }
                    guard Model.layoutShape(kept).isEmpty else {
                        return "workspace \(workspace.id) keeps an empty column or a zero id"
                    }
                    let floated = Set(workspace.floating.map(\.id))
                    let keptWindows = kept.columns.flatMap { $0 }
                    if let orphaned = keptWindows.first(where: { !floated.contains($0) }) {
                        return
                            "workspace \(workspace.id) keeps the column window \(orphaned) that does not float"
                    }
                    if let focused = kept.focused, !keptWindows.contains(focused) {
                        return
                            "workspace \(workspace.id) keeps its focus on the window \(focused) outside the kept columns"
                    }
                    if let displayed = kept.displayedPage,
                        !keptWindows.contains(displayed.anchorWindow)
                    {
                        return
                            "workspace \(workspace.id) keeps a page anchored on the window \(displayed.anchorWindow) outside the kept columns"
                    }
                }
                if workspace.keptGrid == nil,
                    let floating = workspace.floating.first(where: {
                        $0.disposition == .gridOffFloating
                    })
                {
                    return
                        "workspace \(workspace.id) floats the window \(floating.id) because of a grid that is on"
                }
                if let focused = workspace.state.focused,
                    !tiled.contains(focused), !workspace.floating.contains(where: { $0.id == focused })
                { return "workspace \(workspace.id) focuses the absent window \(focused)" }
                if let displayed = workspace.state.displayedPage, !tiled.contains(displayed.anchorWindow) {
                    return "workspace \(workspace.id) displays a page anchored on the absent window \(displayed.anchorWindow)"
                }
            }
            for placement in monitor.pinned {
                guard placement.id != 0 else { return "a pinned window has a zero id" }
                guard windowIDs.insert(placement.id).inserted else {
                    return "window \(placement.id) is pinned and placed"
                }
            }
            if let panelWidth = monitor.panelWidth,
                !(160...4096).contains(panelWidth)
            {
                return "monitor \(monitor.monitorID) has panel width \(panelWidth)"
            }
        }

        var applied = Set<WindowId>()
        for frame in snapshot.lastApplied {
            guard frame.id != 0 else { return "an applied frame has a zero window id" }
            guard applied.insert(frame.id).inserted else { return "a window is applied twice" }
        }
        if let focused = snapshot.focusedWindowID, !windowIDs.contains(focused) {
            return "the focused window \(focused) is not placed"
        }
        return nil
    }

    public static func liveFiltered(_ snapshot: Snapshot, liveIds: Set<WindowId>) -> Snapshot {
        var filtered = snapshot
        func filteredState(_ state: WorkspaceState) -> WorkspaceState {
            var updated = state
            var surviving: [[WindowId]] = []
            surviving.reserveCapacity(state.columns.count)
            // offsets[i] counts surviving columns before original column i.
            var offsets = state.pageGroups.isEmpty ? [] : [0]
            for column in state.columns {
                if let missing = column.firstIndex(where: { !liveIds.contains($0) }) {
                    var kept: [WindowId] = []
                    kept.reserveCapacity(column.count - 1)
                    kept.append(contentsOf: column[..<missing])
                    for id in column[(missing + 1)...] where liveIds.contains(id) { kept.append(id) }
                    if !kept.isEmpty { surviving.append(kept) }
                } else if !column.isEmpty {
                    surviving.append(column)
                }
                if !offsets.isEmpty { offsets.append(surviving.count) }
            }
            updated.columns = surviving
            updated.pageGroups = state.pageGroups.compactMap { group in
                guard Model.groupRangeFits(group, state.columns.count) else { return nil }
                let first = offsets[group.firstColumn]
                let width = group.columnShares.count
                guard offsets[group.firstColumn + width] - first == width else { return nil }
                var memberCount = 0
                var newRowShares: [[Double]] = []
                newRowShares.reserveCapacity(width)
                for offset in group.columnShares.indices {
                    let column = state.columns[group.firstColumn + offset]
                    let kept = surviving[first + offset]
                    memberCount += kept.count
                    let saved = offset < group.rowShares.count ? group.rowShares[offset] : []
                    guard saved.count == column.count, saved.allSatisfy({ $0.isFinite }), saved.reduce(0, +) > 0 else {
                        newRowShares.append(Array(repeating: 1.0 / Double(kept.count), count: kept.count))
                        continue
                    }
                    if kept.count == column.count {
                        newRowShares.append(saved)
                        continue
                    }
                    // Reverse removal gives each gap to the next live row and the tail to the last one.
                    var shares = Array(repeating: 0.0, count: kept.count)
                    var row = kept.count - 1
                    for slot in column.indices.reversed() {
                        if row > 0 && column[slot] == kept[row - 1] { row -= 1 }
                        shares[row] += saved[slot]
                    }
                    newRowShares.append(shares)
                }
                guard memberCount >= 2 else { return nil }
                var shifted = group
                shifted.firstColumn = first
                shifted.rowShares = newRowShares
                return shifted
            }
            if let focused = updated.focused, !liveIds.contains(focused) {
                updated.focused = updated.columns.first?.first
            }
            if let displayed = updated.displayedPage, !liveIds.contains(displayed.anchorWindow) {
                updated.displayedPage = nil
            }
            return updated
        }
        func filterMonitor(_ monitor: MonitorSnapshot) -> MonitorSnapshot {
            var updated = monitor
            updated.workspaces = monitor.workspaces.map { workspace in
                var updated = workspace
                updated.state = filteredState(workspace.state)
                updated.keptGrid = workspace.keptGrid.map(filteredState)
                updated.floating = workspace.floating.filter { liveIds.contains($0.id) }
                return updated
            }
            updated.pinned = monitor.pinned.filter { liveIds.contains($0.id) }
            return updated
        }
        filtered.monitors = snapshot.monitors.map(filterMonitor)
        filtered.inactiveMonitors = snapshot.inactiveMonitors?.map(filterMonitor)
        filtered.lastApplied = snapshot.lastApplied.filter { liveIds.contains($0.id) }
        if let focused = filtered.focusedWindowID, !liveIds.contains(focused) {
            filtered.focusedWindowID = nil
        }
        return filtered
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    @discardableResult
    public static func save(_ snapshot: Snapshot, to path: String = StatePersistence.path) -> Bool {
        if let reason = rejection(of: snapshot) {
            Trace.log("persist rejected: \(reason)")
            return false
        }
        guard let data = try? encoder.encode(snapshot) else { return false }

        let directory = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let temporary = "\(path).tmp.\(getpid()).\(UUID().uuidString)"
        guard FileManager.default.createFile(atPath: temporary, contents: data) else { return false }
        if let handle = FileHandle(forWritingAtPath: temporary) {
            _ = try? handle.synchronize()
            try? handle.close()
        }
        if rename(temporary, path) == 0 { return true }
        try? FileManager.default.removeItem(atPath: temporary)
        return false
    }

    public static func load(from path: String = StatePersistence.path) -> Snapshot? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return StatePersistenceMigration.decode(data)
    }
}

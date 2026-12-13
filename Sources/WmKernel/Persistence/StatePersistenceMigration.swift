import Foundation
import WmCore

package enum StatePersistenceMigration {
    private struct VersionEnvelope: Decodable { var version: Int }

    private struct LegacyMonitorSnapshot: Decodable {
        var monitorID: MonitorId
        var activeWorkspaceID: Int
        var workspaces: [LegacyWorkspaceSnapshot]
    }

    private struct LegacyWorkspaceSnapshot: Decodable {
        var id: Int
        var state: WorkspaceState
        var floating: [StatePersistence.FrameEntry]
    }

    private struct LegacySnapshotV1ToV3: Decodable {
        var version: Int
        var savedAt: Double
        var monitors: [LegacyMonitorSnapshot]
        var assignments: [LegacyAssignment]
        var floatingAssignments: [LegacyFloatingAssignment]
        var tilingModes: [LegacyTilingMode]?
        var lastApplied: [StatePersistence.FrameEntry]
        var focusedWindowID: WindowId?
    }

    private struct LegacySnapshotV4: Decodable {
        var savedAt: Double
        var monitors: [LegacyMonitorSnapshot]
        var placements: [LegacyPlacement]
        var lastApplied: [StatePersistence.FrameEntry]
        var focusedWindowID: WindowId?
    }

    private struct LegacyAssignment: Decodable {
        var id: WindowId
        var monitorID: MonitorId
        var workspaceID: Int
    }

    private struct LegacyFloatingAssignment: Decodable {
        var id: WindowId
        var monitorID: MonitorId
        var workspaceID: Int
        var disposition: LegacyDisposition?
    }

    private struct LegacyTilingMode: Decodable {
        var id: WindowId
        var mode: TilingMode
    }

    private struct LegacyPlacement: Decodable {
        var id: WindowId
        var monitorID: MonitorId
        var workspaceID: Int
        var disposition: LegacyDisposition
    }

    private enum LegacyDisposition: String, Decodable {
        case tiled
        case naturallyFloating
        case userFloating
        case writeFailureFloating

        var floating: StatePersistence.FloatingDisposition? {
            switch self {
            case .tiled: nil
            case .naturallyFloating: .naturallyFloating
            case .userFloating: .userFloating
            case .writeFailureFloating: .writeFailureFloating
            }
        }
    }

    package static func decode(_ data: Data) -> StatePersistence.Snapshot? {
        let decoder = JSONDecoder()
        guard let version = try? decoder.decode(VersionEnvelope.self, from: data).version else {
            return nil
        }

        if version == StatePersistence.currentVersion {
            guard let snapshot = try? decoder.decode(StatePersistence.Snapshot.self, from: data),
                StatePersistence.isValid(snapshot)
            else { return nil }
            return snapshot
        }

        if version == 4 {
            guard let legacy = try? decoder.decode(LegacySnapshotV4.self, from: data) else { return nil }
            return canonicalSnapshot(
                savedAt: legacy.savedAt,
                monitors: legacy.monitors,
                placements: legacy.placements,
                lastApplied: legacy.lastApplied,
                focusedWindowID: legacy.focusedWindowID
            )
        }

        if version == 7 || version == 8 || version == 9 {
            guard var snapshot = try? decoder.decode(StatePersistence.Snapshot.self, from: data) else {
                return nil
            }
            snapshot.version = StatePersistence.currentVersion
            guard StatePersistence.isValid(snapshot) else { return nil }
            return snapshot
        }

        if version == 6 {
            guard var snapshot = try? decoder.decode(StatePersistence.Snapshot.self, from: data) else {
                return nil
            }
            snapshot.version = StatePersistence.currentVersion
            guard StatePersistence.isValid(snapshot) else { return nil }
            return snapshot
        }

        if version == 5 {
            guard var snapshot = try? decoder.decode(StatePersistence.Snapshot.self, from: data) else {
                return nil
            }
            snapshot.version = StatePersistence.currentVersion
            guard StatePersistence.isValid(snapshot) else { return nil }
            return snapshot
        }

        guard (1...3).contains(version),
            let legacy = try? decoder.decode(LegacySnapshotV1ToV3.self, from: data)
        else { return nil }

        var modesByID: [WindowId: TilingMode] = [:]
        for entry in legacy.tilingModes ?? [] {
            guard modesByID.updateValue(entry.mode, forKey: entry.id) == nil else { return nil }
        }

        var placements = legacy.assignments.map {
            LegacyPlacement(id: $0.id, monitorID: $0.monitorID, workspaceID: $0.workspaceID, disposition: .tiled)
        }
        for entry in legacy.floatingAssignments {
            let disposition: LegacyDisposition
            switch version {
            case 1:
                disposition = .writeFailureFloating
            case 2:
                switch modesByID[entry.id] {
                case .userFloating?: disposition = .userFloating
                case .writeFailureFloating?: disposition = .writeFailureFloating
                case .tiled?, .gridOffFloating?, nil: disposition = .naturallyFloating
                }
            case 3:
                guard let stored = entry.disposition, stored != .tiled else { return nil }
                disposition = stored
            default:
                return nil
            }
            placements.append(
                LegacyPlacement(
                    id: entry.id,
                    monitorID: entry.monitorID,
                    workspaceID: entry.workspaceID,
                    disposition: disposition
                )
            )
        }

        return canonicalSnapshot(
            savedAt: legacy.savedAt,
            monitors: legacy.monitors,
            placements: placements,
            lastApplied: legacy.lastApplied,
            focusedWindowID: legacy.focusedWindowID
        )
    }

    private static func canonicalSnapshot(
        savedAt: Double,
        monitors legacyMonitors: [LegacyMonitorSnapshot],
        placements: [LegacyPlacement],
        lastApplied: [StatePersistence.FrameEntry],
        focusedWindowID: WindowId?
    ) -> StatePersistence.Snapshot? {
        var placementByID: [WindowId: LegacyPlacement] = [:]
        for placement in placements {
            guard placementByID.updateValue(placement, forKey: placement.id) == nil else { return nil }
        }
        var frames: [WindowId: Box] = [:]
        for entry in lastApplied {
            guard frames.updateValue(entry.box, forKey: entry.id) == nil else { return nil }
        }
        var represented = Set<WindowId>()
        var monitors: [StatePersistence.MonitorSnapshot] = []

        for monitor in legacyMonitors {
            var workspaces: [StatePersistence.WorkspaceSnapshot] = []
            for workspace in monitor.workspaces {
                let tiled = workspace.state.columns.flatMap { $0 }
                for id in tiled {
                    guard let placement = placementByID[id],
                        placement.monitorID == monitor.monitorID,
                        placement.workspaceID == workspace.id,
                        placement.disposition == .tiled,
                        represented.insert(id).inserted
                    else { return nil }
                }

                var floating: [StatePersistence.FloatingPlacement] = []
                for frame in workspace.floating {
                    guard let placement = placementByID[frame.id],
                        placement.monitorID == monitor.monitorID,
                        placement.workspaceID == workspace.id,
                        let disposition = placement.disposition.floating,
                        represented.insert(frame.id).inserted
                    else { return nil }
                    floating.append(
                        StatePersistence.FloatingPlacement(
                            id: frame.id,
                            disposition: disposition,
                            frame: frame.box
                        )
                    )
                }
                workspaces.append(
                    StatePersistence.WorkspaceSnapshot(
                        id: workspace.id,
                        state: workspace.state,
                        floating: floating.sorted { $0.id < $1.id }
                    )
                )
            }

            var pinned: [StatePersistence.FloatingPlacement] = []
            for placement in placements where placement.monitorID == monitor.monitorID && placement.workspaceID < 0 {
                guard let disposition = placement.disposition.floating,
                    represented.insert(placement.id).inserted
                else { return nil }
                pinned.append(
                    StatePersistence.FloatingPlacement(
                        id: placement.id,
                        disposition: disposition,
                        frame: frames[placement.id] ?? Box()
                    )
                )
            }
            monitors.append(
                StatePersistence.MonitorSnapshot(
                    monitorID: monitor.monitorID,
                    activeWorkspaceID: monitor.activeWorkspaceID,
                    workspaces: workspaces,
                    pinned: pinned.sorted { $0.id < $1.id }
                )
            )
        }

        guard represented.count == placementByID.count else { return nil }
        let snapshot = StatePersistence.Snapshot(
            savedAt: savedAt,
            monitors: monitors,
            lastApplied: lastApplied,
            focusedWindowID: focusedWindowID
        )
        return StatePersistence.isValid(snapshot) ? snapshot : nil
    }
}

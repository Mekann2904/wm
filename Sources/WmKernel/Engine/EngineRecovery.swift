import Foundation
import WmCore

extension Engine {
    func recoverUnassignedWindowsFast(locations: FlatWindowMap<(monitor: MonitorId, index: Int)>) -> Set<MonitorId> {
        let hasAdoptions = !deferred.adoptions.isEmpty
        let heldFromAdoption = hasAdoptions ? Set(deferred.adoptions) : []
        let hasRegionClaims = !deferred.regionClaims.isEmpty
        let hasActiveDrags = changes.hasActiveDrags
        var orphans: [WindowRecord] = []
        catalog.fastRecords.forEach { id, record in
            guard locations[id] == nil, record.classification != .unmanaged,
                !isOwned(id),
                !regionHolds(id),
                !(hasAdoptions && heldFromAdoption.contains(id)),
                !(hasRegionClaims && deferred.regionClaims.contains(id)),
                layoutExtension?.expectsNewcomer(record) != true,
                !(hasActiveDrags && (changes.isDragging(id) || changes.isResizing(id))) else { return }
            orphans.append(record)
        }
        guard !orphans.isEmpty else { return [] }
        return recoverUnassignedWindows(locations: locations.toDictionary())
    }

    package func recoverUnassignedWindows(locations provided: WindowLocations? = nil) -> Set<MonitorId> {
        let locations = provided ?? placementSnapshot()
        let hasAdoptions = !deferred.adoptions.isEmpty
        let heldFromAdoption = hasAdoptions ? Set(deferred.adoptions) : []
        let hasRegionClaims = !deferred.regionClaims.isEmpty
        var orphans: [WindowRecord] = []
        for record in catalog.records.values {
            let id = record.windowID
            guard locations[id] == nil, record.classification != .unmanaged,
                !isOwned(id),
                !regionHolds(id),
                !(hasAdoptions && heldFromAdoption.contains(id)),
                !(hasRegionClaims && deferred.regionClaims.contains(id)),
                layoutExtension?.expectsNewcomer(record) != true,
                !changes.isDragging(id), !changes.isResizing(id) else { continue }
            orphans.append(record)
        }
        guard !orphans.isEmpty else { return [] }
        var touched = Set<MonitorId>()
        var tiles: [MonitorId: (target: AdmissionTarget, records: [WindowRecord])] = [:]
        if orphans.count > 1 { orphans.sort { $0.windowID < $1.windowID } }
        for record in orphans {
            let id = record.windowID
            guard let target = admissionTarget(for: record, locations: locations) else { continue }
            stampAdmission(record, target: target)
            if Engine.seat(for: record, in: target.workspace) == .column {
                record.tilingMode = .tiled
                if tiles[target.monitor.id] == nil { tiles[target.monitor.id] = (target, []) }
                tiles[target.monitor.id]?.records.append(record)
            } else if target.workspace.grid.isOn {
                target.workspace.floating[id] = record.frame
            } else {
                // The target's grid is off, so the orphan lands as a free window at its own
                // frame, and Model.reconstruct runs for the grid-on targets only.
                landFree(record, in: target.workspace, on: target.monitor, frame: record.frame)
            }
            touched.insert(target.monitor.id)
        }
        for entry in tiles.values {
            let target = entry.target
            if entry.records.count == 1, let record = entry.records.first,
                catalog.discoveredIDs.contains(record.windowID), !record.offScreen,
                let focused = target.workspace.state.focused, focused == focusedWindowID,
                let insertion = createdInsertion(in: target)
            {
                insertTile(insertion, for: record.windowID, in: target.workspace, on: target.monitor, keeping: focused)
                continue
            }
            let boxes = Dictionary(uniqueKeysWithValues: entry.records.map { ($0.windowID, $0.frame) })
            let recovered = Model.reconstruct(boxes, tilingArea(for: entry.target.monitor).x)
            entry.target.workspace.state.columns.append(contentsOf: recovered.columns)
        }
        return touched
    }

    func repairInactiveParking(on monitor: MonitorInfo, sessionUnavailable: Bool? = nil) {
        let sessionUnavailable = sessionUnavailable ?? platform.sessionIsBlind
        guard !sessionUnavailable, !suspendedDisplays.contains(monitor.id),
            !hasActiveTransition(on: monitor.id), !work(on: monitor.id).pan.pending else { return }
        let active = store.activeWorkspaceIndex(for: monitor.id)
        let records = catalog.fastRecords
        if !minimizedConfirmed.isEmpty {
            minimizedConfirmed = minimizedConfirmed.filter { records[$0]?.offScreen == true }
        }
        if !offScreenChecked.isEmpty {
            offScreenChecked = offScreenChecked.filter { records[$0]?.offScreen == true }
        }
        if !minimizedNotices.isEmpty {
            minimizedNotices = minimizedNotices.filter { records[$0.key] != nil }
        }
        let workspaces = store.workspaces(for: monitor.id)
        guard workspaces.count > 1 else { return }
        let now = clock()
        let minAge = DragGate.minimumAge * 2
        let monitors = store.monitors
        let corner = ParkCorner.parkingCorner(for: monitor, monitors: monitors)
        let pubCtx = makeMonitorPublishContext(for: monitor.id)
        let hasActiveGesture = changes.hasActiveDrags
        let hasSuspended = !suspendedDisplays.isEmpty
        var rawSuspects: [(WindowRecord, Int)] = []
        var rawUnparked: [(WindowRecord, Box)] = []

        @inline(__always)
        func checkMember(_ id: WindowId, workspaceIndex: Int) {
            guard let record = records[id],
                !(hasActiveGesture && (changes.isDragging(id) || changes.isResizing(id))),
                now - record.createdAt >= minAge,
                !(hasSuspended && frameOnSuspendedDisplay(record.frame)) else { return }
            if record.offScreen {
                rawSuspects.append((record, workspaceIndex))
                return
            }
            guard !frameWriteSuppressed(record, context: pubCtx) else { return }
            let target = parkFrame(for: record, monitor: monitor, corner: corner)
            guard !parker.matchesParkedTarget(
                record.frame, target: target, monitors: monitors
            ) else { return }
            rawUnparked.append((record, target))
        }

        for index in 0..<workspaces.count where index != active {
            let workspace = workspaces[index]
            for column in workspace.state.columns {
                for id in column { checkMember(id, workspaceIndex: index) }
            }
            if !workspace.floating.isEmpty {
                for id in workspace.floating.keys { checkMember(id, workspaceIndex: index) }
            }
        }
        guard !rawSuspects.isEmpty || !rawUnparked.isEmpty else { return }
        let (occlusionSuspects, repark): ([(WindowRecord, Int)], [(WindowRecord, Box)]) =
            applier.withReadOnlyWriteState(now: now) { inFlight, _ in
                let suspects = rawSuspects.filter { !inFlight($0.0.windowID) }
                let unparked = rawUnparked.filter { !inFlight($0.0.windowID) }
                return (suspects, unparked)
            }
        for (record, target) in repark {
            applier.invalidate(record.windowID)
            applyFrame(record.windowID, target, on: monitor.id)
        }
        guard !occlusionSuspects.isEmpty else { return }
        verifyOcclusionSuspects(occlusionSuspects, monitor: monitor)
    }

    private func verifyOcclusionSuspects(_ suspects: [(WindowRecord, Int)], monitor: MonitorInfo) {
        for (record, workspaceIndex) in suspects
        where !minimizedConfirmed.contains(record.windowID) && !offScreenChecked.contains(record.windowID) {
            let id = record.windowID
            let epoch = contextEpoch(on: monitor.id)
            minimizedNotices[id, default: 0] &+= 1
            let asked = minimizedNotices[id]
            platform.isMinimized(record) { [weak self] minimized in
                guard let self, let live = self.catalog.records[id], live === record, live.offScreen,
                    self.minimizedNotices[id] == asked else { return }
                if minimized {
                    self.minimizedConfirmed.insert(id)
                    return
                }
                guard self.isCurrent(epoch),
                    self.store.activeWorkspaceIndex(for: monitor.id) != workspaceIndex,
                    self.store.workspaces(for: monitor.id).indices.contains(workspaceIndex),
                    (self.store.workspaces(for: monitor.id)[workspaceIndex].floating[id] != nil
                        || self.store.workspaces(for: monitor.id)[workspaceIndex]
                            .state.columns.contains { $0.contains(id) }) else { return }
                // Not minimized, yet off-screen: the application hides it. The flag stays, and if it
                // is stale the next scan's restored branch clears it; nothing is rewritten here.
                self.offScreenChecked.insert(id)
                Trace.log("occlusion flag kept id=\(id) owner=\(live.ownerName)")
            }
        }
    }
}

import Foundation
import WmCore

package final class StateWriter {
    private let queue = DispatchQueue(label: "wm.state-writer", qos: .utility)
    private let lock = UnfairLock()
    private var pending: StatePersistence.Snapshot?
    /// The snapshot a save is writing, from its dequeue to its answer. A snapshot equal to the
    /// last completed write is skipped only while nothing is in flight: during another save the
    /// file is about to hold that other snapshot, so the engine's latest is written after it.
    private var saving: StatePersistence.Snapshot?
    private var lastWritten: StatePersistence.Snapshot?
    private let save: (StatePersistence.Snapshot) -> Bool

    package init(save: @escaping (StatePersistence.Snapshot) -> Bool = { StatePersistence.save($0) }) {
        self.save = save
    }

    private func drainAndSave() -> Bool {
        lock.lock()
        let work = pending
        pending = nil
        saving = work
        lock.unlock()
        guard let work else { return true }
        let ok = save(work)
        lock.lock()
        saving = nil
        if ok {
            lastWritten = work
        }
        lock.unlock()
        return ok
    }

    package func enqueue(_ snapshot: StatePersistence.Snapshot) {
        lock.lock()
        let needsDrain = pending == nil
        if needsDrain, saving == nil, lastWritten == snapshot {
            lock.unlock()
            return
        }
        pending = snapshot
        lock.unlock()
        guard needsDrain else { return }
        queue.async { [weak self] in
            _ = self?.drainAndSave()
        }
    }

    /// Returns when every save queued before the call has finished.
    package func wait() {
        queue.sync {}
    }

    @discardableResult
    package func flushNow(_ snapshot: StatePersistence.Snapshot) -> Bool {
        lock.lock()
        pending = nil
        lock.unlock()
        return queue.sync {
            self.lock.lock()
            self.saving = snapshot
            self.lock.unlock()
            let ok = self.save(snapshot)
            self.lock.lock()
            self.saving = nil
            if ok { self.lastWritten = snapshot }
            self.lock.unlock()
            return ok
        }
    }
}

extension Engine {
    private func workspaceSnapshot(
        _ workspace: Workspace,
        state: WorkspaceState,
        floating: [StatePersistence.FloatingPlacement],
        keptGrid: WorkspaceState?
    ) -> StatePersistence.WorkspaceSnapshot {
        StatePersistence.WorkspaceSnapshot(
            id: workspace.id,
            state: state,
            floating: floating,
            keptGrid: keptGrid,
            graftedFrom: workspace.graftedFrom,
            graftedOriginID: workspace.graftedOriginID,
            wasActiveOnOrigin: workspace.wasActiveOnOrigin ? true : nil
        )
    }

    /// The layout an off workspace returns with, as the file keeps it. A column window the
    /// workspace does not float is a hole the return cannot fill, so it is dropped; the kept
    /// focus and page then name a window the kept columns still hold, as the file's rules ask.
    private func keptGridSnapshot(
        of workspace: Workspace,
        floating: [StatePersistence.FloatingPlacement],
        on monitor: MonitorId
    ) -> WorkspaceState? {
        guard case .off(let kept) = workspace.grid else { return nil }
        var reconciled = kept
        let floated = Set(floating.map(\.id))
        _ = Model.reconcile(
            &reconciled,
            reconciled.columns.flatMap { $0 }.filter { floated.contains($0) },
            policy: modelPolicy(on: monitor)
        )
        if let focused = reconciled.focused,
            !reconciled.columns.contains(where: { $0.contains(focused) })
        {
            reconciled.focused = reconciled.columns.first?.first
        }
        if let displayed = reconciled.displayedPage,
            !reconciled.columns.contains(where: { $0.contains(displayed.anchorWindow) })
        {
            reconciled.displayedPage = nil
        }
        return reconciled
    }

    private static func reinstateGraftMarkers(
        from saved: StatePersistence.MonitorSnapshot,
        in store: WorkspaceStore,
        for monitor: MonitorId
    ) {
        for savedWorkspace in saved.workspaces {
            guard let grafted = savedWorkspace.graftedFrom,
                let workspace = store.workspace(id: savedWorkspace.id, for: monitor)
            else { continue }
            workspace.graftedFrom = grafted
            workspace.graftedOriginID = savedWorkspace.graftedOriginID
            workspace.wasActiveOnOrigin = savedWorkspace.wasActiveOnOrigin ?? false
        }
    }

    public func snapshotForPersistence() -> StatePersistence.Snapshot {
        let hasDeferredFloating = !deferred.floatingRestores.isEmpty
        let fastRecords = catalog.fastRecords
        func floatingPlacement(id: WindowId, frame: Box,
                               savedDisposition: StatePersistence.FloatingDisposition? = nil) -> StatePersistence.FloatingPlacement? {
            var disposition: StatePersistence.FloatingDisposition
            if let saved = savedDisposition ?? (hasDeferredFloating ? deferred.floatingRestores[id] : nil) {
                disposition = saved
            } else {
                guard let record = fastRecords[id] else { return nil }
                if record.classification == .tiled {
                    guard let mode = StatePersistence.FloatingDisposition(tilingMode: record.tilingMode) else {
                        return nil
                    }
                    disposition = mode
                } else {
                    disposition = .naturallyFloating
                }
            }
            return StatePersistence.FloatingPlacement(id: id, disposition: disposition, frame: frame)
        }

        let spaceSession = platform.nativeSpaceSession
        let hasInactive = spaceSession != nil && !spaceContexts.isEmpty
        var monitors: [StatePersistence.MonitorSnapshot] = []
        monitors.reserveCapacity(store.monitors.count)
        var savedMembers = Set<WindowId>()
        if hasInactive { savedMembers.reserveCapacity(catalog.records.count) }
        let wantedFocus = focusedWindowID
        var focusSaved = false
        for monitor in store.monitors {
            if suspendedDisplays.contains(monitor.id), let space = spaceOfDisplay[monitor.id],
                spaceContexts[SpaceContextKey(monitor: monitor.id, space: space, uuid: monitor.uuid)] != nil { continue }
            let list = store.workspaces(for: monitor.id)
            let active = store.activeWorkspaceIndex(for: monitor.id)
            let activeID = list.indices.contains(active) ? list[active].id : 1
            var workspaces: [StatePersistence.WorkspaceSnapshot] = []
            workspaces.reserveCapacity(list.count)
            for (index, workspace) in list.enumerated()
            where index == active || !workspace.state.columns.isEmpty || !workspace.floating.isEmpty {
                let floating: [StatePersistence.FloatingPlacement]
                if workspace.floating.isEmpty {
                    floating = []
                } else {
                    var placed: [StatePersistence.FloatingPlacement] = []
                    placed.reserveCapacity(workspace.floating.count)
                    for (id, frame) in workspace.floating {
                        if let item = floatingPlacement(id: id, frame: frame) {
                            placed.append(item)
                            if hasInactive { savedMembers.insert(id) }
                            if id == wantedFocus { focusSaved = true }
                        }
                    }
                    if placed.count > 1 { placed.sort { $0.id < $1.id } }
                    floating = placed
                }
                if hasInactive {
                    for column in workspace.state.columns {
                        for id in column {
                            savedMembers.insert(id)
                            if id == wantedFocus { focusSaved = true }
                        }
                    }
                } else if let wantedFocus, !focusSaved {
                    outer: for column in workspace.state.columns {
                        if column.contains(wantedFocus) {
                            focusSaved = true
                            break outer
                        }
                    }
                }
                workspaces.append(
                    workspaceSnapshot(
                        workspace,
                        state: workspace.state,
                        floating: floating,
                        keptGrid: keptGridSnapshot(
                            of: workspace, floating: floating, on: monitor.id)
                    )
                )
            }
            let pinned: [StatePersistence.FloatingPlacement]
            if pinnedPlacements.isEmpty {
                pinned = []
            } else {
                var placed: [StatePersistence.FloatingPlacement] = []
                for (id, placement) in pinnedPlacements where placement.monitor == monitor.id {
                    if let item = floatingPlacement(id: id, frame: placement.frame) {
                        placed.append(item)
                        if hasInactive { savedMembers.insert(id) }
                        if id == wantedFocus { focusSaved = true }
                    }
                }
                if placed.count > 1 { placed.sort { $0.id < $1.id } }
                pinned = placed
            }
            monitors.append(
                StatePersistence.MonitorSnapshot(
                    monitorID: monitor.id,
                    activeWorkspaceID: activeID,
                    workspaces: workspaces,
                    pinned: pinned,
                    panelWidth: regionWidthsByDisplay[monitor.display],
                    displayUUID: monitor.uuid,
                    nativeSpaceID: spaceOfDisplay[monitor.id] ?? (store.monitors.count == 1 ? activeSpaceID : nil),
                    windowServerSession: spaceSession,
                    monitorFrame: monitor.frame,
                    visibleColumns: visibleColumns(on: monitor.id)
                )
            )
        }

        // What the shown monitors hold; the inactive spaces add to savedMembers below, and the
        // saved focus may only name a shown window. (Dec 18)
        let savedFocus = focusSaved ? wantedFocus : nil
        var inactive: [StatePersistence.MonitorSnapshot] = []
        if hasInactive {
            inactive.reserveCapacity(sortedSpaceContextKeys.count)
            for key in sortedSpaceContextKeys where key.space > 0 {
                guard let box = spaceContexts[key] else { continue }
                let space = key.space
                func belongsToSpace(_ id: WindowId) -> Bool {
                    guard let current = catalog.records[id]?.spaceID else { return true }
                    return current == space
                }
                func retained(_ id: WindowId) -> Bool {
                    belongsToSpace(id) && !savedMembers.contains(id)
                }
                let archivedList = box.workspaces.workspaces
                guard archivedList.indices.contains(box.workspaces.activeIndex) else { continue }
                let dormantActiveID = archivedList[box.workspaces.activeIndex].id
                var keptWorkspaces: [StatePersistence.WorkspaceSnapshot] = []
                keptWorkspaces.reserveCapacity(archivedList.count)
                for workspace in archivedList {
                    var state = workspace.state
                    let focus = state.focused
                    var focusInTiled = false
                    for column in workspace.state.columns {
                        for id in column {
                            guard belongsToSpace(id), savedMembers.insert(id).inserted else {
                                Model.remove(&state, id, policy: modelPolicy(for: key.display))
                                continue
                            }
                            if id == focus { focusInTiled = true }
                        }
                    }
                    let floating: [StatePersistence.FloatingPlacement]
                    if workspace.floating.isEmpty {
                        floating = []
                    } else {
                        var placed: [StatePersistence.FloatingPlacement] = []
                        placed.reserveCapacity(workspace.floating.count)
                        for (id, frame) in workspace.floating where retained(id) {
                            if let item = floatingPlacement(
                                id: id, frame: frame, savedDisposition: box.floatingDispositions[id]
                            ) {
                                placed.append(item)
                                savedMembers.insert(id)
                            }
                        }
                        if placed.count > 1 { placed.sort { $0.id < $1.id } }
                        floating = placed
                    }
                    if let focus, !focusInTiled {
                        let inFloat = floating.contains { $0.id == focus }
                        if !inFloat {
                            state.focused = state.columns.first?.first
                        }
                    }
                    if workspace.id == dormantActiveID || !state.columns.isEmpty || !floating.isEmpty {
                        keptWorkspaces.append(
                            workspaceSnapshot(
                                workspace,
                                state: state,
                                floating: floating,
                                keptGrid: keptGridSnapshot(
                                    of: workspace, floating: floating, on: key.monitor)
                            )
                        )
                    }
                }
                let pinned: [StatePersistence.FloatingPlacement]
                if box.pinnedPlacements.isEmpty {
                    pinned = []
                } else {
                    var placed: [StatePersistence.FloatingPlacement] = []
                    placed.reserveCapacity(box.pinnedPlacements.count)
                    for (id, placement) in box.pinnedPlacements where retained(id) {
                        if let item = floatingPlacement(
                            id: id, frame: placement.frame, savedDisposition: box.floatingDispositions[id]
                        ) {
                            placed.append(item)
                            savedMembers.insert(id)
                        }
                    }
                    if placed.count > 1 { placed.sort { $0.id < $1.id } }
                    pinned = placed
                }
                inactive.append(.init(monitorID: key.monitor,
                    activeWorkspaceID: dormantActiveID,
                    workspaces: keptWorkspaces, pinned: pinned, panelWidth: box.regionWidth,
                    displayUUID: key.uuid, nativeSpaceID: key.space, windowServerSession: spaceSession,
                    monitorFrame: box.monitorFrame,
                    visibleColumns: visibleColumns(for: key.display)))
            }
        }

        let currentVersion = catalog.membershipVersion
        if sortedCatalogIDsCache.version != currentVersion {
            var ids: [WindowId] = []
            ids.reserveCapacity(fastRecords.count)
            fastRecords.forEach { id, _ in ids.append(id) }
            if ids.count > 1 { ids.sort() }
            sortedCatalogIDsCache = (currentVersion, ids)
        }
        let sortedIDs = sortedCatalogIDsCache.ids
        let applied = appliedBoxes
        var appliedEntries: [StatePersistence.FrameEntry] = []
        appliedEntries.reserveCapacity(min(applied.count, sortedIDs.count))
        for id in sortedIDs {
            if let box = applied[id] {
                appliedEntries.append(StatePersistence.FrameEntry(id: id, box: box))
            }
        }

        return StatePersistence.Snapshot(
            savedAt: clock(),
            monitors: monitors,
            lastApplied: appliedEntries,
            focusedWindowID: savedFocus,
            inactiveMonitors: inactive.isEmpty ? nil : inactive,
            visibleColumnsByDisplay: Self.displayKeyed(visibleColumnsByDisplay),
            panelWidthsByDisplay: Self.displayKeyed(regionWidthsByDisplay)
        )
    }

    private static func displayKeyed<Value>(_ table: [DisplayIdentity: Value]) -> [String: Value]? {
        guard !table.isEmpty else { return nil }
        var result: [String: Value] = [:]
        result.reserveCapacity(table.count)
        for (key, value) in table {
            result[key.value] = value
        }
        return result
    }

    struct PersistFingerprint: Equatable {
        var focusedWindowID: WindowId?
        var layoutGeneration: UInt
        var workspaceRouting: Int
        var writerID: ObjectIdentifier
        var activeFocusHash: Int
    }

    func currentPersistFingerprint() -> PersistFingerprint {
        var hasher = Hasher()
        for monitor in store.monitors {
            hasher.combine(monitor.id)
            hasher.combine(store.activeWorkspace(for: monitor.id)?.state.focused)
        }
        return PersistFingerprint(
            focusedWindowID: focusedWindowID,
            layoutGeneration: layoutGeneration,
            workspaceRouting: store.workspaceRouting(),
            writerID: ObjectIdentifier(stateWriter),
            activeFocusHash: hasher.finalize()
        )
    }

    func persistState(sessionUnavailable: Bool? = nil) {
        let sessionUnavailable = sessionUnavailable ?? platform.sessionIsBlind
        _ = commit(.applied, at: .persistence)
        guard !sessionUnavailable, !catalog.lastScanFailed,
            !suspendedDisplays.hasUnknownTopology
        else { return }
        lastPersistedFingerprint = currentPersistFingerprint()
        stateWriter.enqueue(snapshotForPersistence())
    }

    package func persistStateNow() {
        _ = commit(.applied, at: .persistence)
        guard !platform.sessionIsBlind, !catalog.lastScanFailed,
            !suspendedDisplays.hasUnknownTopology
        else { return }
        lastPersistedFingerprint = currentPersistFingerprint()
        if !stateWriter.flushNow(snapshotForPersistence()) {
            FileHandle.standardError.write(
                Data("[wm] state save failed at \(StatePersistence.path)\n".utf8)
            )
        }
    }

    @discardableResult
    package func restoreOrRebuild() -> Bool {
        if let snapshot = StatePersistence.load() {
            if restore(from: snapshot) {
                return true
            }
            store.resetToDefaults()
        }
        guard !platform.sessionIsBlind else { return false }
        rebuildFromWindows()
        return false
    }

    package static func restorePlan(
        monitor: StatePersistence.MonitorSnapshot,
        sighted: Bool,
        awaitingAX: Set<WindowId> = [],
        policy: LayoutPolicy = LayoutPolicy(),
        recordInfo: (WindowId) -> (classification: WindowClass, isTiled: Bool)?
    ) -> (workspaces: [StatePersistence.WorkspaceSnapshot], pinned: [StatePersistence.FloatingPlacement], deferredModes: [WindowId: TilingMode]) {
        func columnSurvives(_ id: WindowId) -> Bool {
            guard sighted else { return true }
            return recordInfo(id)?.isTiled ?? awaitingAX.contains(id)
        }

        func placementSurvives(_ placement: StatePersistence.FloatingPlacement) -> Bool {
            guard sighted else { return true }
            guard let info = recordInfo(placement.id) else { return awaitingAX.contains(placement.id) }
            switch info.classification {
            case .floatingTracked: return true
            case .tiled: return placement.disposition.tilingMode != nil
            case .unmanaged: return false
            }
        }

        var deferredModes: [WindowId: TilingMode] = [:]
        let workspaces = monitor.workspaces.map { workspace -> StatePersistence.WorkspaceSnapshot in
            var updated = workspace
            updated.state.columns = workspace.state.columns
                .map { $0.filter(columnSurvives) }
                .filter { !$0.isEmpty }
            Model.pruneGroups(&updated.state, policy: policy)
            updated.floating = workspace.floating.filter(placementSurvives)
            let surviving = Set(updated.state.columns.flatMap { $0 }).union(updated.floating.map(\.id))
            if let focused = updated.state.focused, !surviving.contains(focused) {
                updated.state.focused = updated.state.columns.first?.first
            }
            if let kept = workspace.keptGrid {
                var filtered = kept
                filtered.columns = kept.columns
                    .map { $0.filter(columnSurvives) }
                    .filter { !$0.isEmpty }
                let floated = Set(updated.floating.map(\.id))
                _ = Model.reconcile(
                    &filtered,
                    filtered.columns.flatMap { $0 }.filter { floated.contains($0) },
                    policy: policy
                )
                if let focused = filtered.focused, !floated.contains(focused) {
                    filtered.focused = filtered.columns.first?.first
                }
                updated.keptGrid = filtered
            }
            for placement in updated.floating {
                deferredModes[placement.id] = placement.disposition.tilingMode
            }
            return updated
        }
        let pinned = monitor.pinned.filter(placementSurvives)
        for placement in pinned {
            deferredModes[placement.id] = placement.disposition.tilingMode
        }
        return (workspaces, pinned, deferredModes)
    }

    package func restorationMonitor(for saved: StatePersistence.MonitorSnapshot) -> MonitorInfo? {
        let monitor: MonitorInfo?
        if let uuid = saved.displayUUID.flatMap({ UUID(uuidString: $0)?.uuidString }) {
            monitor = store.monitors.first { $0.uuid.flatMap { UUID(uuidString: $0)?.uuidString } == uuid }
        } else {
            monitor = store.monitor(with: saved.monitorID)
        }
        guard let monitor, !suspendedDisplays.contains(monitor.id) else { return nil }
        if let session = saved.windowServerSession, session != platform.nativeSpaceSession { return nil }
        let currentSpace = spaceOfDisplay[monitor.id] ?? (store.monitors.count == 1 ? activeSpaceID : nil)
        if let savedSpace = saved.nativeSpaceID {
            guard savedSpace == currentSpace, let session = platform.nativeSpaceSession,
                saved.windowServerSession == session,
                saved.displayUUID != nil || monitor.uuid == nil else { return nil }
        } else {
            guard activeSpaceID == nil, spaceOfDisplay.isEmpty else { return nil }
        }
        return monitor
    }

    private func hibernateSavedContext(_ saved: StatePersistence.MonitorSnapshot) -> Bool {
        guard let session = platform.nativeSpaceSession, saved.windowServerSession == session,
            let space = saved.nativeSpaceID, space > 0 else { return false }
        let frame = saved.monitorFrame
        let store = WorkspaceStore(monitors: [MonitorInfo(id: saved.monitorID, workArea: frame ?? Box(), frame: frame ?? Box(), uuid: saved.displayUUID)])
        guard store.install(workspaces: saved.workspaces.map {
            ($0.id, $0.state, $0.floatingFrames, $0.keptGrid)
        }, activeID: saved.activeWorkspaceID, for: saved.monitorID) else { return false }
        Self.reinstateGraftMarkers(from: saved, in: store, for: saved.monitorID)
        let placements = saved.workspaces.flatMap(\.floating) + saved.pinned
        let context = store.snapshotContext(for: saved.monitorID)
        // The file's runtime id may be stale (a reconnected display has another): the box is keyed
        // by the display's current id, the one every reader of the key uses.
        let currentID = saved.displayUUID.flatMap { saved -> MonitorId? in
            let uuid = UUID(uuidString: saved)?.uuidString
            return self.store.monitors.first { $0.uuid.flatMap { UUID(uuidString: $0)?.uuidString } == uuid }?.id
        } ?? saved.monitorID
        spaceContexts[SpaceContextKey(monitor: currentID, space: space, uuid: saved.displayUUID)] = SpaceContextBox(
            workspaces: context, monitorFrame: frame,
            focusedWindowID: context.workspaces[context.activeIndex].state.focused,
            pinnedPlacements: Dictionary(uniqueKeysWithValues: saved.pinned.map {
                ($0.id, PinnedPlacement(monitor: saved.monitorID, frame: $0.frame))
            }),
            floatingDispositions: Dictionary(uniqueKeysWithValues: placements.map { ($0.id, $0.disposition) }),
            region: region.contextWithoutWindows(on: saved.displayUUID.map(DisplayIdentity.init(value:))),
            regionWidth: saved.panelWidth,
            ownedWindows: []
        )
        return true
    }

    @discardableResult
    func graftRelocatedDetachedContexts(
        focusedWindowID requestedFocus: WindowId?,
        sessionUnavailable: Bool? = nil
    ) -> Set<MonitorId> {
        guard !spaceContexts.isEmpty else { return [] }
        let sessionUnavailable = sessionUnavailable ?? platform.sessionIsBlind
        guard !sessionUnavailable,
            let survivor = store.monitors.first,
            !suspendedDisplays.contains(survivor.id),
            let survivorSpace = spaceOfDisplay[survivor.id]
                ?? (store.monitors.count == 1 ? activeSpaceID : nil)
        else { return [] }

        let connected = Set(store.monitors.map(\.displayIdentity))
        let candidates = spaceContexts.keys
            .filter { key in
                guard let uuid = key.uuid else { return false }
                return !connected.contains(uuid)
            }
            .sorted { lhs, rhs in
                let left = "\(lhs.uuid ?? ""):\(lhs.space)"
                let right = "\(rhs.uuid ?? ""):\(rhs.space)"
                return left < right
            }
        var rehosted = Set<MonitorId>()

        for key in candidates {
            guard let context = spaceContexts[key], let origin = key.uuid else { continue }
            let windowIDs = Set(context.workspaces.workspaces.flatMap {
                $0.state.columns.flatMap { $0 } + Array($0.floating.keys)
            })
            let relocated = windowIDs.contains { id in
                guard let record = catalog.records[id], record.classification != .unmanaged,
                    !record.offScreen,
                    !parker.isParked(record.frame, monitors: store.monitors)
                else { return false }
                return observedWindowMonitor(record)?.id == survivor.id
            }
            guard relocated else { continue }

            let workspaces = store.graftContext(
                context.workspaces, originIdentity: origin, into: survivor.id, policy: modelPolicy(on: survivor.id)
            )
            guard !workspaces.isEmpty else { continue }
            spaceContexts.removeValue(forKey: key)

            let oldFrame = context.monitorFrame ?? survivor.frame
            let dx = survivor.frame.x - oldFrame.x
            let dy = survivor.frame.y - oldFrame.y
            var graftedIDs = Set<WindowId>()
            for workspace in workspaces {
                workspace.floating = workspace.floating.mapValues { frame in
                    Box(x: frame.x + dx, y: frame.y + dy,
                        width: frame.width, height: frame.height)
                }
                graftedIDs.formUnion(workspace.state.columns.flatMap { $0 })
                graftedIDs.formUnion(workspace.floating.keys)
            }
            for id in graftedIDs {
                catalog.records[id]?.spaceID = survivorSpace
                lastApplied[id] = nil
                applier.invalidate(id)
            }
            // The box's floating reasons and pins travel with its windows, as they do when the
            // context is installed or a running display is reclaimed.
            for (id, disposition) in context.floatingDispositions where graftedIDs.contains(id) {
                if catalog.records[id] == nil { deferred.floatingRestores[id] = disposition }
                if let mode = disposition.tilingMode {
                    if let record = catalog.records[id] { record.tilingMode = mode }
                    else { deferred.tilingModeRestores[id] = mode }
                }
            }
            func shownOnSurvivor(_ id: WindowId) -> Bool {
                guard let record = catalog.records[id], !record.offScreen else { return false }
                return observedWindowMonitor(record)?.id == survivor.id
            }
            for (id, placement) in context.pinnedPlacements
            where pinnedPlacements[id] == nil && shownOnSurvivor(id) {
                var moved = placement
                moved.graftedFrom = moved.graftedFrom ?? DisplayIdentity(value: origin)
                moved.monitor = survivor.id
                moved.frame = Box(
                    x: placement.frame.x + dx, y: placement.frame.y + dy,
                    width: placement.frame.width, height: placement.frame.height
                ).clamped(into: survivor.frame)
                pinnedPlacements[id] = moved
            }

            // The live focus wins when it is placed: the file's focus is another display's memory.
            let placed = requestedFocus.flatMap { assignment(of: $0) != nil ? $0 : nil }
            if let focus = [placed, placed == nil ? context.focusedWindowID : nil]
                .compactMap({ $0 }).first(where: { graftedIDs.contains($0) }),
                let target = workspaces.first(where: { workspace in
                    workspace.state.columns.contains { $0.contains(focus) }
                        || workspace.floating[focus] != nil
                }),
                let index = store.index(ofWorkspace: target.id, for: survivor.id)
            {
                store.setActiveWorkspace(index: index, for: survivor.id)
                target.state.focused = focus
                self.focusedWindowID = focus
            }
            rehosted.insert(survivor.id)
        }
        return rehosted
    }

    @discardableResult
    package func restore(from snapshot: StatePersistence.Snapshot) -> Bool {
        if let reason = StatePersistence.rejection(of: snapshot) {
            Trace.log("restore rejected: \(reason)")
            return false
        }
        for (identity, density) in snapshot.visibleColumnsByDisplay ?? [:] {
            visibleColumnsByDisplay[DisplayIdentity(value: identity)] = density
        }
        for (identity, width) in snapshot.panelWidthsByDisplay ?? [:] {
            regionWidthsByDisplay[DisplayIdentity(value: identity)] = width
        }
        catalog.refresh()
        let savedContexts = snapshot.monitors + (snapshot.inactiveMonitors ?? [])
        for saved in savedContexts where platform.nativeSpaceSession != nil && saved.windowServerSession == platform.nativeSpaceSession {
            guard let space = saved.nativeSpaceID else { continue }
            let ids = saved.workspaces.flatMap { $0.state.columns.flatMap { $0 } + $0.floating.map(\.id) } + saved.pinned.map(\.id)
            for id in ids where catalog.records[id]?.spaceID == nil { catalog.records[id]?.spaceID = space }
        }
        let sighted = !platform.sessionIsBlind
        let recordedIDs = Set(catalog.records.keys)
        let savedIDs = Set(savedContexts.flatMap {
            $0.workspaces.flatMap { $0.state.columns.flatMap { $0 } + $0.floating.map(\.id) } + $0.pinned.map(\.id)
        })
        let liveIDs = recordedIDs.union(catalog.windowServerIDs ?? savedIDs).subtracting(catalog.ignored.keys)
        let awaitingAX = liveIDs.subtracting(recordedIDs)
        var restoredAnyLiveWindow = false
        var restoredIDs = Set<WindowId>()
        var restoredOffsets: [WindowId: Point] = [:]
        for saved in savedContexts {
            guard let monitor = restorationMonitor(for: saved) else {
                if hibernateSavedContext(saved) { restoredAnyLiveWindow = true }
                continue
            }
            let monitorSnapshot = sighted
                ? StatePersistence.liveFiltered(.init(monitors: [saved]), liveIds: liveIDs).monitors[0] : saved
            if let density = monitorSnapshot.visibleColumns {
                visibleColumnsByDisplay[monitor.display] = density
            }
            let dx = monitor.frame.x - (saved.monitorFrame?.x ?? monitor.frame.x)
            let dy = monitor.frame.y - (saved.monitorFrame?.y ?? monitor.frame.y)
            func translated(_ frame: Box) -> Box {
                Box(x: frame.x + dx, y: frame.y + dy, width: frame.width, height: frame.height)
            }
            if let width = monitorSnapshot.panelWidth {
                regionWidthsByDisplay[monitor.display] = width
            }

            let plan = Engine.restorePlan(monitor: monitorSnapshot, sighted: sighted, awaitingAX: awaitingAX, policy: modelPolicy(on: monitor.id)) { id in
                guard let record = catalog.records[id], windowAllowed(record, on: monitor.id) else { return nil }
                return (record.classification, record.isTiled)
            }
            guard store.install(
                workspaces: plan.workspaces.map { (
                    $0.id,
                    $0.state,
                    $0.floatingFrames.mapValues(translated),
                    $0.keptGrid
                ) },
                activeID: monitorSnapshot.activeWorkspaceID,
                for: monitor.id
            ) else { continue }
            Self.reinstateGraftMarkers(from: monitorSnapshot, in: store, for: monitor.id)
            if sighted {
                pruneEmptyInactiveWorkspaces(on: monitor.id)
            }
            if monitorSnapshot.nativeSpaceID != nil { restoredAnyLiveWindow = true }

            for workspace in plan.workspaces {
                restoredIDs.formUnion(workspace.state.columns.flatMap { $0 })
                restoredIDs.formUnion(workspace.floating.map(\.id))
                if !workspace.state.columns.flatMap({ $0 }).isEmpty || !workspace.floating.isEmpty {
                    restoredAnyLiveWindow = true
                }
                for placement in workspace.floating {
                    deferred.tilingModeRestores[placement.id] = placement.disposition.tilingMode
                    deferred.floatingRestores[placement.id] = placement.disposition
                }
            }

            for placement in plan.pinned {
                pinnedPlacements[placement.id] = PinnedPlacement(
                    monitor: monitor.id,
                    frame: translated(placement.frame)
                )
                deferred.tilingModeRestores[placement.id] = placement.disposition.tilingMode
                deferred.floatingRestores[placement.id] = placement.disposition
                restoredIDs.insert(placement.id)
                restoredAnyLiveWindow = true
            }
            for workspace in plan.workspaces {
                for id in workspace.state.columns.flatMap({ $0 }) + workspace.floating.map(\.id) {
                    restoredOffsets[id] = Point(x: dx, y: dy)
                }
            }
            for placement in plan.pinned { restoredOffsets[placement.id] = Point(x: dx, y: dy) }
        }

        guard restoredAnyLiveWindow else { return false }
        graftRelocatedDetachedContexts(focusedWindowID: snapshot.focusedWindowID)
        restampDisplaySpaces()
        for entry in snapshot.lastApplied where restoredIDs.contains(entry.id) {
            let offset = restoredOffsets[entry.id] ?? Point()
            appliedBoxes[entry.id] = Box(x: entry.box.x + offset.x, y: entry.box.y + offset.y,
                                       width: entry.box.width, height: entry.box.height)
        }
        if let focus = snapshot.focusedWindowID, restoredIDs.contains(focus) { focusedWindowID = focus }

        for monitor in store.monitors {
            let active = store.activeWorkspaceIndex(for: monitor.id)
            for index in store.workspaces(for: monitor.id).indices where index != active {
                park(monitorID: monitor.id, workspaceIndex: index)
            }
        }
        fullReconcile()
        relayoutAll(animated: false)
        persistState()
        return true
    }

    @discardableResult
    public func prepareHandover() -> Bool {
        defer { commit(at: .command) }
        changes.cancelGesturesBeforeSaving()
        askOverlay { $0.close(immediate: true) }
        guard !platform.sessionIsBlind, !catalog.lastScanFailed,
            !suspendedDisplays.hasUnknownTopology
        else { return true }
        let saved = stateWriter.flushNow(snapshotForPersistence())
        if !saved {
            FileHandle.standardError.write(
                Data("[wm] state save failed at \(StatePersistence.path)\n".utf8)
            )
        }
        return saved
    }

    public func waitForWrites() {
        applier.flushAndWait()
        stateWriter.wait()
    }

    func restoreMonitor(_ monitor: MonitorInfo) {
        let area = tilingArea(for: monitor)
        let workspaces = store.workspaces(for: monitor.id)
        restoreTiles(of: store.snapshotContext(for: monitor.id), on: monitor, write: restoreMember)

        for (id, assignment) in floatingPlacements() where assignment.monitor == monitor.id {
            // A float parked with its workspace has the park frame in lastApplied; the frame
            // it was parked from is the one its workspace keeps.
            let assigned = workspaces.indices.contains(assignment.index)
                ? workspaces[assignment.index] : nil
            let holder = assigned?.floating[id] != nil
                ? assigned : workspaces.first { $0.floating[id] != nil }
            let kept = holder?.floating[id] ?? appliedBoxes[id] ?? catalog.fastRecords[id]?.frame ?? Box()
            let frame = holder.map { floatLanding(kept, of: $0, on: monitor) }
                ?? kept.clamped(into: area)
            restoreMember(id, frame)
        }

        // The other Spaces' workspaces are boxed until their Space returns; their parked windows
        // would outlive the daemon with nothing left to bring them back.
        for (key, box) in spaceContexts where key.monitor == monitor.id {
            restoreTiles(of: box.workspaces, on: monitor, write: restoreFrame)
            for workspace in box.workspaces.workspaces {
                for (id, frame) in workspace.floating {
                    restoreFrame(id, floatLanding(frame, of: workspace, on: monitor))
                }
            }
        }

        // The owner's hidden windows are parked too; without the daemon they take the region's
        // place. The plan the daemon captured stands once the owner's plugin resigned.
        let live = region.shutdownRestore(on: monitor).map { restore in
            RegionRestoration.Display(
                frame: restore.frame, windows: restore.windows,
                archived: archivedRegionWindows(on: monitor))
        }
        if let restore = regionRestoration?.displays[monitor.id] ?? live {
            for id in restore.windows {
                restoreMember(id, restore.frame)
            }
            for id in restore.archived {
                restoreFrame(id, restore.frame)
            }
        }
    }

    // A member the listing reports off-screen (minimized) is written like a window of another
    // Space: the ordinary write refuses it, and it would stay parked with no daemon left.
    // Any other member takes the ordinary, verified write.
    private func restoreMember(_ id: WindowId, _ frame: Box) {
        if catalog.records[id]?.offScreen == true {
            restoreFrame(id, frame)
        } else {
            applyFrame(id, frame)
        }
    }

    // Every window of the Space's workspaces in one page, the active workspace's windows first.
    // `write` is the engine's frame write for the Space at hand.
    private func restoreTiles(
        of context: WorkspaceStore.MonitorContext,
        on monitor: MonitorInfo,
        write: (WindowId, Box) -> Void
    ) {
        let workspaces = context.workspaces
        let active = context.activeIndex

        var orderedWindows: [WindowId] = []
        for offset in 0..<max(workspaces.count, 1) {
            let index = (active + offset) % max(workspaces.count, 1)
            guard workspaces.indices.contains(index) else { continue }
            orderedWindows.append(contentsOf: workspaces[index].state.columns.flatMap { $0 })
        }

        let columns = visibleColumns(on: monitor.id)
        var state = WorkspaceState()
        var column: [WindowId] = []
        for id in orderedWindows {
            column.append(id)
            if column.count >= Int(ceil(Double(orderedWindows.count) / Double(columns))) {
                state.columns.append(column)
                column = []
            }
        }
        if !column.isEmpty {
            state.columns.append(column)
        }

        let geometry = layoutGeometry(state, monitor: monitor)
        let area = tilingArea(for: monitor)
        for (id, box) in geometry.boxes {
            write(id, Box(x: box.x + area.x, y: box.y + area.y, width: box.width, height: box.height))
        }
    }
}

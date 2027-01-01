import Foundation
import WmCore

extension Engine {
    package struct SpaceContextKey: Hashable {
        package let monitor: MonitorId
        let space: Int
        let uuid: String?

        let display: DisplayIdentity

        package init(monitor: MonitorId, space: Int, uuid: String? = nil) {
            self.monitor = monitor
            self.space = space
            self.uuid = uuid.flatMap { UUID(uuidString: $0)?.uuidString }
            // Parsed once; every dictionary lookup on this key used to re-parse the UUID.
            display = DisplayIdentity(uuid: self.uuid, runtime: monitor)
        }
        package static func == (lhs: Self, rhs: Self) -> Bool { lhs.display == rhs.display && lhs.space == rhs.space }
        package func hash(into hasher: inout Hasher) { hasher.combine(display); hasher.combine(space) }
    }

    package struct SpaceContextBox {
        package let workspaces: WorkspaceStore.MonitorContext
        let monitorFrame: Box?
        let focusedWindowID: WindowId?
        let pinnedPlacements: [WindowId: PinnedPlacement]
        let floatingDispositions: [WindowId: StatePersistence.FloatingDisposition]
        let region: RegionContextState?
        /// The reserved region's width in this context; nil when the context keeps none.
        let regionWidth: Double?
        /// The region owner's windows of this context: bookkeeping, so the context's windows are whole.
        let ownedWindows: Set<WindowId>

        package init(
            workspaces: WorkspaceStore.MonitorContext,
            monitorFrame: Box?,
            focusedWindowID: WindowId?,
            pinnedPlacements: [WindowId: PinnedPlacement],
            floatingDispositions: [WindowId: StatePersistence.FloatingDisposition],
            region: RegionContextState?,
            regionWidth: Double?,
            ownedWindows: Set<WindowId>
        ) {
            self.workspaces = workspaces
            self.monitorFrame = monitorFrame
            self.focusedWindowID = focusedWindowID
            self.pinnedPlacements = pinnedPlacements
            self.floatingDispositions = floatingDispositions
            self.region = region
            self.regionWidth = regionWidth
            self.ownedWindows = ownedWindows
        }

        var windowIDs: Set<WindowId> {
            Set(workspaces.workspaces.flatMap { $0.state.columns.flatMap { $0 } + Array($0.floating.keys) })
                .union(pinnedPlacements.keys).union(ownedWindows)
        }
    }

    func spaceLog(_ message: String) {
        FileHandle.standardError.write(Data("[wm] space: \(message)\n".utf8))
    }

    package func startSpaceTracking() {
        if let snapshot = platform.spaceSnapshot(for: store.monitors) {
            commitSpaceSnapshot(snapshot)
        } else {
            handleUnknownSpaceTopology()
        }
        spaceTrackingStarted = true
        spaceLog("sight active=\(activeSpaceID.map(String.init) ?? "nil") suspended=\(suspendedDisplays.sorted())")
    }

    package func sessionSpaceDidChange() {
        observeSpaceTopology()
    }

    func validateTopologyBeforeMutation() {
        if spaceTrackingStarted { observeSpaceTopology() }
    }

    func observeSpaceTopology() {
        guard let snapshot = platform.spaceSnapshot(for: store.monitors) else {
            spaceChangeConfirmTimer?.invalidate()
            spaceChangeConfirmTimer = nil
            pendingSpaceSnapshot = nil
            handleUnknownSpaceTopology()
            return
        }
        var spacesMatch = snapshot.displays.count == spaceOfDisplay.count
        if spacesMatch {
            for (monitorID, display) in snapshot.displays {
                if spaceOfDisplay[monitorID] != display.id {
                    spacesMatch = false
                    break
                }
            }
        }
        if spacesMatch {
            listedSpaceIDs = snapshot.listedSpaceIDs
            let hadPending = pendingSpaceSnapshot != nil || spaceChangeConfirmTimer != nil
            spaceChangeConfirmTimer?.invalidate()
            spaceChangeConfirmTimer = nil
            pendingSpaceSnapshot = nil
            var uuidsMatch = false
            if !hadPending,
                snapshot.displays.count == store.monitors.count,
                snapshot.focusedSpace == activeSpaceID
            {
                var nonNilUUIDCount = 0
                uuidsMatch = true
                for (monitorID, display) in snapshot.displays {
                    if let uuid = display.uuid {
                        nonNilUUIDCount += 1
                        if spaceUUIDOfDisplay[monitorID] != uuid {
                            uuidsMatch = false
                            break
                        }
                    }
                }
                if uuidsMatch && nonNilUUIDCount != spaceUUIDOfDisplay.count {
                    uuidsMatch = false
                }
            }
            if uuidsMatch,
                // A display suspended for an unknown topology has the same membership as one
                // on a full screen Space; only the cause tells a settled observation apart.
                store.monitors.allSatisfy({ monitor in
                    guard let display = snapshot.displays[monitor.id] else { return false }
                    return suspendedDisplays.cause(of: monitor.id) == (display.isUserSpace ? nil : .nonUserSpace)
                }),
                (spaceContexts.isEmpty || !store.monitors.contains(where: { monitor in
                    guard let space = snapshot.displays[monitor.id]?.id, !suspendedDisplays.contains(monitor.id) else {
                        return false
                    }
                    return spaceContexts[SpaceContextKey(monitor: monitor.id, space: space, uuid: monitor.uuid)] != nil
                })),
                !store.monitors.contains(where: { monitor in
                    store.workspaces(for: monitor.id).contains { $0.graftedFrom != nil }
                }),
                (spaceContexts.isEmpty || !spaceContexts.values.contains(where: { box in
                    box.workspaces.workspaces.contains { $0.graftedFrom != nil }
                }))
            {
                return
            }
            commitSpaceSnapshot(snapshot)
            return
        }
        let spaces = snapshot.displays.mapValues(\.id)
        if let pending = pendingSpaceSnapshot, spaceChangeConfirmTimer?.isValid == true,
            pending.displays == snapshot.displays, pending.separateSpaces == snapshot.separateSpaces { return }
        spaceChangeConfirmTimer?.invalidate()
        pendingSpaceSnapshot = snapshot
        suspendDisplayWork(
            on: Set(spaces.filter { spaceOfDisplay[$0.key] != $0.value }.keys),
            because: .awaitingConfirmation
        )
        spaceChangeConfirmTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] timer in
            timer.invalidate()
            guard let self, self.pendingSpaceSnapshot?.displays == snapshot.displays else { return }
            self.spaceChangeConfirmTimer = nil
            self.pendingSpaceSnapshot = nil
            guard let confirmed = self.platform.spaceSnapshot(for: self.store.monitors) else {
                self.handleUnknownSpaceTopology()
                return
            }
            guard confirmed.displays == snapshot.displays,
                confirmed.separateSpaces == snapshot.separateSpaces else {
                // The topology moved on: read it again under the same rule rather than leave the
                // suspended display to the next notice or command.
                self.observeSpaceTopology()
                return
            }
            self.commitSpaceSnapshot(confirmed)
        }
        RunLoop.main.add(spaceChangeConfirmTimer!, forMode: .common)
    }

    private func suspendDisplayWork(
        on displays: Set<MonitorId>,
        because cause: SuspendedDisplays.Cause
    ) {
        let newlySuspended = displays.filter { !suspendedDisplays.contains($0) }
        for id in displays {
            suspendedDisplays.suspend(id, because: cause)
        }
        for id in newlySuspended {
            closeContextWork(on: id, windowIDs: contextWindowIDs(on: id, space: spaceOfDisplay[id] ?? activeSpaceID ?? -1))
        }
    }

    private func handleUnknownSpaceTopology() {
        if store.monitors.count == 1, let monitor = store.monitors.first {
            suspendedDisplays.resume(monitor.id)
            if let space = platform.activeSpaceID { commitSpaceChange(to: space, on: monitor.id) }
        } else {
            let previous = suspendedDisplays
            suspendDisplayWork(on: Set(store.monitors.map(\.id)), because: .unknownTopology)
            if previous != suspendedDisplays {
                spaceLog("unknown topology; contexts retained, multi-display publication suspended")
            }
        }
    }

    package func commitSpaceSnapshot(_ snapshot: SpaceSight.Snapshot) {
        defer { commit(at: .event) }
        guard Set(snapshot.displays.keys) == Set(store.monitors.map(\.id)) else {
            handleUnknownSpaceTopology()
            return
        }
        listedSpaceIDs = snapshot.listedSpaceIDs
        let previousSuspended = suspendedDisplays
        let previousUUIDs = spaceUUIDOfDisplay
        var changed: [(MonitorInfo, Int, Int, Set<WindowId>)] = []
        var remaps: [(monitor: MonitorInfo, old: Int, new: Int)] = []
        for monitor in store.monitors {
            guard let old = spaceOfDisplay[monitor.id], let display = snapshot.displays[monitor.id],
                old != display.id else { continue }
            if let oldUUID = previousUUIDs[monitor.id], oldUUID == display.uuid {
                remaps.append((monitor, old, display.id))
            } else {
                changed.append((monitor, old, display.id, contextWindowIDs(on: monitor.id, space: old)))
            }
        }
        let changedIDs = Set(changed.map { $0.0.id })
        let remappedIDs = Set(remaps.map { $0.monitor.id })
        spaceOfDisplay = snapshot.displays.mapValues(\.id)
        spaceUUIDOfDisplay = snapshot.displays.compactMapValues(\.uuid)
        var focused = snapshot.focusedSpace
        if let current = focused, let remap = remaps.first(where: { $0.old == current }) {
            focused = remap.new
        }
        activeSpaceID = focused
        var suspended: [MonitorId: SuspendedDisplays.Cause] = [:]
        for (id, display) in snapshot.displays where !display.isUserSpace {
            suspended[id] = .nonUserSpace
        }
        suspendedDisplays.replaceAll(suspended)
        for (monitor, _, _, ids) in changed { closeContextWork(on: monitor.id, windowIDs: ids) }
        for remap in remaps {
            for record in catalog.records.values where record.spaceID == remap.old {
                record.spaceID = remap.new
            }
            let keys = spaceContexts.keys.filter {
                $0.space == remap.old && $0.display == remap.monitor.display
            }
            for key in keys {
                guard let box = spaceContexts.removeValue(forKey: key) else { continue }
                let moved = SpaceContextKey(
                    monitor: remap.monitor.id, space: remap.new, uuid: remap.monitor.uuid
                )
                spaceContexts[moved] = box
            }
            spaceLog("display \(remap.monitor.id) Space id \(remap.old) -> \(remap.new) kept (same uuid)")
        }
        for (monitor, old, new, _) in changed { installSpaceChange(on: monitor, from: old, to: new) }
        for monitor in store.monitors
        where !changedIDs.contains(monitor.id) && !remappedIDs.contains(monitor.id) {
            guard let space = spaceOfDisplay[monitor.id], !suspendedDisplays.contains(monitor.id) else { continue }
            if reclaimGraftedWorkspaces(for: monitor, space: space) { continue }
            if let box = spaceContexts.removeValue(forKey: SpaceContextKey(monitor: monitor.id, space: space, uuid: monitor.uuid)) {
                installSpaceContext(box, for: monitor.id)
                relayout(monitor: monitor, animated: false)
            }
        }
        retagGraftedWorkspacesToKnownSpaces()
        reclaimPinnedPlacements()
        for id in suspendedDisplays.subtracting(previousSuspended).subtracting(changedIDs) {
            closeContextWork(on: id, windowIDs: contextWindowIDs(on: id, space: spaceOfDisplay[id] ?? -1))
        }
        for id in previousSuspended.subtracting(suspendedDisplays) where !changedIDs.contains(id) {
            if let monitor = store.monitor(with: id) { relayout(monitor: monitor, animated: false) }
        }
        if !changed.isEmpty || !remaps.isEmpty { finishSpaceChanges() }
    }

    package func commitSpaceChange(to newID: Int, on display: MonitorId? = nil) {
        defer { commit(at: .event) }
        if display == nil, visibleSpaceIDs.contains(newID) {
            guard newID != activeSpaceID else { return }
            activeSpaceID = newID
            noteDecoration(.hide)
            persistState()
            return
        }
        guard let monitor = display.flatMap({ store.monitor(with: $0) })
            ?? (store.monitors.count == 1 ? store.monitors.first : nil) else {
            spaceLog("switch \(newID) waits for display attribution")
            return
        }
        let oldSpace = spaceOfDisplay[monitor.id]
            ?? (store.monitors.count == 1 ? activeSpaceID : nil)
        guard oldSpace != newID else {
            activeSpaceID = newID
            spaceOfDisplay[monitor.id] = newID
            if !suspendedDisplays.contains(monitor.id),
                let box = spaceContexts.removeValue(forKey: SpaceContextKey(monitor: monitor.id, space: newID, uuid: monitor.uuid)) {
                installSpaceContext(box, for: monitor.id)
                relayout(monitor: monitor, animated: false)
            }
            return
        }
        guard let oldSpace else {
            activeSpaceID = newID
            spaceOfDisplay[monitor.id] = newID
            spaceUUIDOfDisplay.removeValue(forKey: monitor.id)
            let key = SpaceContextKey(monitor: monitor.id, space: newID, uuid: monitor.uuid)
            if let box = spaceContexts.removeValue(forKey: key) {
                installSpaceContext(box, for: monitor.id)
                relayout(monitor: monitor, animated: false)
            }
            return
        }
        activeSpaceID = newID
        let outgoingIDs = contextWindowIDs(on: monitor.id, space: oldSpace)
        spaceOfDisplay[monitor.id] = newID
        // A direct switch names a different Space whose UUID this path did not read: keeping the
        // old UUID would later misread a return to the old Space as a rename of the current one.
        spaceUUIDOfDisplay.removeValue(forKey: monitor.id)
        closeContextWork(on: monitor.id, windowIDs: outgoingIDs)
        installSpaceChange(on: monitor, from: oldSpace, to: newID)
        finishSpaceChanges()
    }

    private func installSpaceChange(on monitor: MonitorInfo, from oldSpace: Int, to newSpace: Int) {
        let oldKey = SpaceContextKey(monitor: monitor.id, space: oldSpace, uuid: monitor.uuid)
        spaceContexts[oldKey] = snapshotSpaceContext(for: monitor.id)
        let newKey = SpaceContextKey(monitor: monitor.id, space: newSpace, uuid: monitor.uuid)
        installSpaceContext(spaceContexts.removeValue(forKey: newKey), for: monitor.id)
        spaceLog("display \(monitor.id) change \(oldSpace) -> \(newSpace)")
        if !suspendedDisplays.contains(monitor.id) {
            parkPending(on: monitor.id)
            drainPendingAdoptions(on: monitor.id)
            _ = store.pruneEmptyInactive(for: monitor.id)
            relayout(monitor: monitor, animated: false)
        }
        askOverlay { $0.workspaceChanged(monitorID: monitor.id) }
    }

    private func finishSpaceChanges() {
        fullReconcileAsync(topologyFresh: true)
        refreshCaptureWanted()
        persistState()
        regionChanged.send()
    }

    package func snapshotSpaceContext(for monitor: MonitorId) -> SpaceContextBox {
        let focused = focusedWindowID.flatMap { id -> WindowId? in
            if assignment(of: id)?.monitor == monitor
                || (monitor == region.regionMonitor && region.regionWindow(id)) { return id }
            return nil
        } ?? store.activeWorkspace(for: monitor)?.state.focused
        return SpaceContextBox(
            workspaces: store.snapshotContext(for: monitor),
            monitorFrame: store.monitor(with: monitor)?.frame ?? Box(),
            focusedWindowID: focused,
            pinnedPlacements: pinnedPlacements.filter { $0.value.monitor == monitor },
            floatingDispositions: Dictionary(uniqueKeysWithValues: (
                store.workspaces(for: monitor).flatMap { Array($0.floating.keys) }
                    + pinnedPlacements.filter { $0.value.monitor == monitor }.map(\.key)
            ).map { id in
                let mode = deferred.tilingModeRestores[id] ?? catalog.records[id]?.tilingMode
                return (id, mode.flatMap(StatePersistence.FloatingDisposition.init(tilingMode:)) ?? .naturallyFloating)
            }),
            region: region.contextWillArchive(on: monitor),
            regionWidth: store.monitor(with: monitor).flatMap { regionWidthsByDisplay[$0.display] },
            ownedWindows: region.regionMonitor == monitor ? region.regionWindows : []
        )
    }

    package func installSpaceContext(_ box: SpaceContextBox?, for monitor: MonitorId) {
        let survivingFocus = focusedWindowID.flatMap { id -> WindowId? in
            let owner = assignment(of: id)?.monitor ?? (region.regionWindow(id) ? region.regionMonitor : nil)
            guard let owner, owner != monitor, let record = catalog.records[id],
                belongsToActiveSpace(record), windowBelongsToContext(record, on: owner)
            else { return nil }
            return id
        }
        let locations = placementSnapshot()
        let occupied = Set(locations.filter { $0.value.monitor != monitor }.keys)
            .union(region.regionWindows)
        let currentFrame = store.monitor(with: monitor)?.frame ?? Box()
        let dx = currentFrame.x - (box?.monitorFrame?.x ?? currentFrame.x)
        let dy = currentFrame.y - (box?.monitorFrame?.y ?? currentFrame.y)
        func translated(_ frame: Box) -> Box {
            Box(x: frame.x + dx, y: frame.y + dy, width: frame.width, height: frame.height)
        }
        for id in box?.windowIDs ?? [] where !occupied.contains(id) {
            if let space = spaceOfDisplay[monitor] { catalog.records[id]?.spaceID = space }
            if let frame = lastApplied[id] { lastApplied[id] = translated(frame) }
        }
        for workspace in box?.workspaces.workspaces ?? [] {
            Model.pruneGroups(&workspace.state, policy: modelPolicy(on: monitor))
            let allowed = workspace.state.columns.flatMap { $0 }.filter { id in
                !occupied.contains(id) && (catalog.records[id].map { windowBelongsToContext($0, on: monitor) } ?? true)
            }
            _ = Model.reconcile(&workspace.state, allowed, policy: modelPolicy(on: monitor))
            workspace.floating = workspace.floating.filter { id, _ in
                !occupied.contains(id) && (catalog.records[id].map { windowBelongsToContext($0, on: monitor) } ?? true)
            }.mapValues(translated)
            let members = Set(allowed).union(workspace.floating.keys)
            if let id = workspace.state.focused, !members.contains(id) { workspace.state.focused = allowed.first }
            if case .off(var kept) = workspace.grid {
                let floated = Set(workspace.floating.keys)
                _ = Model.reconcile(
                    &kept,
                    kept.columns.flatMap { $0 }.filter { floated.contains($0) },
                    policy: modelPolicy(on: monitor)
                )
                if let focused = kept.focused, !floated.contains(focused) {
                    kept.focused = kept.columns.first?.first
                }
                workspace.grid = .off(kept: kept)
            }
            if let info = store.monitor(with: monitor) {
                releaseStaleLayoutPins(in: (info, workspace))
            }
        }
        store.installContext(box?.workspaces, for: monitor)
        for (id, disposition) in box?.floatingDispositions ?? [:] {
            if catalog.records[id] == nil { deferred.floatingRestores[id] = disposition }
            if let mode = disposition.tilingMode {
                if let record = catalog.records[id] { record.tilingMode = mode }
                else { deferred.tilingModeRestores[id] = mode }
            }
        }
        pinnedPlacements = pinnedPlacements.filter { $0.value.monitor != monitor }
        for (id, placement) in box?.pinnedPlacements ?? [:] {
            if !occupied.contains(id), catalog.records[id].map({ windowBelongsToContext($0, on: monitor) }) ?? true {
                var restored = placement
                restored.monitor = monitor
                restored.frame = translated(placement.frame)
                pinnedPlacements[id] = restored
            }
        }
        region.contextInstalled(box?.region, on: monitor) { id in
            catalog.records[id].map { windowBelongsToContext($0, on: monitor) } ?? false
        }
        if let display = store.monitor(with: monitor)?.display {
            regionWidthsByDisplay[display] = box?.regionWidth
        }
        focusedWindowID = survivingFocus ?? box?.focusedWindowID.flatMap { id in
            guard let record = catalog.records[id], windowBelongsToContext(record, on: monitor) else { return nil }
            return id
        }
    }

    private func reclaimPinnedPlacements() {
        for (id, placement) in pinnedPlacements {
            guard let origin = placement.graftedFrom,
                let monitor = store.monitors.first(where: { $0.display == origin }),
                let holder = store.monitor(with: placement.monitor),
                let space = spaceOfDisplay[monitor.id], !suspendedDisplays.contains(monitor.id)
            else { continue }
            var frame = placement.frame
            frame.x += monitor.frame.x - holder.frame.x
            frame.y += monitor.frame.y - holder.frame.y
            frame = frame.clamped(into: monitor.frame)
            pinnedPlacements[id] = PinnedPlacement(monitor: monitor.id, frame: frame)
            catalog.records[id]?.spaceID = space
            writeFrame(id, frame, on: monitor.id)
        }
    }

    @discardableResult
    func reclaimGraftedWorkspaces(for monitor: MonitorInfo, space: Int) -> Bool {
        guard let reclaimed = liveGrafts(originIdentity: monitor.displayIdentity)
            ?? archivedGrafts(originIdentity: monitor.displayIdentity)
        else { return false }
        if reclaimed.workspaces.isEmpty {
            for holder in reclaimed.holders where holder != monitor.id {
                if let survivor = store.monitor(with: holder) { relayout(monitor: survivor, animated: false) }
            }
            return false
        }
        for id in graftMembers(reclaimed.workspaces) {
            catalog.records[id]?.spaceID = space
        }
        installSpaceContext(SpaceContextBox(
            workspaces: WorkspaceStore.MonitorContext(
                workspaces: reclaimed.workspaces,
                activeIndex: reclaimed.workspaces.firstIndex { $0 === reclaimed.preferred } ?? 0,
                nextID: reclaimed.workspaces.map(\.id).max() ?? 1
            ),
            monitorFrame: reclaimed.holderFrame,
            focusedWindowID: nil,
            pinnedPlacements: Dictionary(uniqueKeysWithValues: reclaimed.pins.map { id, frame in
                (id, PinnedPlacement(monitor: monitor.id, frame: frame))
            }),
            floatingDispositions: reclaimed.dispositions,
            region: region.contextWithoutWindows(on: monitor.display),
            regionWidth: regionWidthsByDisplay[monitor.display],
            ownedWindows: []
        ), for: monitor.id)
        relayout(monitor: monitor, animated: false)
        // A holder that showed a graft has its own workspace active again and nothing on screen:
        // its windows were parked when it followed the focused one onto the graft.
        for holder in reclaimed.holders where holder != monitor.id {
            if let survivor = store.monitor(with: holder) { relayout(monitor: survivor, animated: false) }
        }
        return true
    }

    private struct ReclaimedGrafts {
        package let workspaces: [Workspace]
        let preferred: Workspace?
        let holderFrame: Box?
        let pins: [WindowId: Box]
        let dispositions: [WindowId: StatePersistence.FloatingDisposition]
        var holders: [MonitorId] = []
    }

    private func graftMembers(_ workspaces: [Workspace]) -> Set<WindowId> {
        Set(workspaces.flatMap { $0.state.columns.flatMap { $0 } + Array($0.floating.keys) })
    }

    private func liveGrafts(originIdentity: String) -> ReclaimedGrafts? {
        guard let extraction = store.extractGraftedWorkspaces(originIdentity: originIdentity) else {
            return nil
        }
        let members = graftMembers(extraction.workspaces)
        var pins: [WindowId: Box] = [:]
        for (id, placement) in pinnedPlacements where members.contains(id) {
            pins[id] = placement.frame
            pinnedPlacements[id] = nil
        }
        return ReclaimedGrafts(
            workspaces: extraction.workspaces,
            preferred: extraction.survivorActive ?? extraction.workspaces.first { $0.wasActiveOnOrigin },
            holderFrame: extraction.holderFrame,
            pins: pins,
            dispositions: Dictionary(uniqueKeysWithValues: members.map { id in
                let mode = catalog.records[id]?.tilingMode
                return (id, mode.flatMap(StatePersistence.FloatingDisposition.init(tilingMode:)) ?? .naturallyFloating)
            }),
            holders: extraction.holders
        )
    }

    private func archivedGrafts(originIdentity: String) -> ReclaimedGrafts? {
        var reclaimed: [Workspace] = []
        var usedIDs = Set<Int>()
        var preferred: Workspace?
        var holderFrame: Box?
        var pins: [WindowId: Box] = [:]
        var dispositions: [WindowId: StatePersistence.FloatingDisposition] = [:]
        for (key, box) in spaceContexts {
            let active = box.workspaces.workspaces.indices.contains(box.workspaces.activeIndex)
                ? box.workspaces.workspaces[box.workspaces.activeIndex] : nil
            var kept: [Workspace] = []
            var taken: [Workspace] = []
            for workspace in box.workspaces.workspaces {
                guard workspace.graftedFrom == originIdentity else {
                    kept.append(workspace)
                    continue
                }
                guard !workspace.state.columns.isEmpty || !workspace.floating.isEmpty else {
                    workspace.graftedFrom = nil
                    workspace.graftedOriginID = nil
                    continue
                }
                WorkspaceStore.restoreGraftIdentity(workspace, usedIDs: &usedIDs)
                taken.append(workspace)
            }
            guard !taken.isEmpty else { continue }
            if holderFrame == nil { holderFrame = box.monitorFrame }
            if preferred == nil, let active, taken.contains(where: { $0 === active }) {
                preferred = active
            }
            let members = graftMembers(taken)
            for id in members {
                if let frame = box.pinnedPlacements[id]?.frame { pins[id] = frame }
                if let disposition = box.floatingDispositions[id] { dispositions[id] = disposition }
            }
            reclaimed.append(contentsOf: taken)
            let remaining = kept.isEmpty ? [Workspace(id: 1)] : kept
            spaceContexts[key] = SpaceContextBox(
                workspaces: WorkspaceStore.MonitorContext(
                    workspaces: remaining,
                    activeIndex: remaining.firstIndex { $0 === active } ?? 0,
                    nextID: box.workspaces.nextID
                ),
                monitorFrame: box.monitorFrame,
                focusedWindowID: box.focusedWindowID,
                pinnedPlacements: box.pinnedPlacements.filter { !members.contains($0.key) },
                floatingDispositions: box.floatingDispositions.filter { !members.contains($0.key) },
                region: box.region,
                regionWidth: box.regionWidth,
                ownedWindows: box.ownedWindows
            )
        }
        guard !reclaimed.isEmpty else { return nil }
        reclaimed.sort { $0.id < $1.id }
        return ReclaimedGrafts(
            workspaces: reclaimed,
            preferred: preferred ?? reclaimed.first { $0.wasActiveOnOrigin },
            holderFrame: holderFrame,
            pins: pins,
            dispositions: dispositions
        )
    }

    /// An archived Space context whose live windows are all visible on a connected display is
    /// no longer a hidden Space: macOS moved its windows into the Space that display shows now
    /// (for example when a display's Space list was rebuilt). Merge what is visible into the
    /// active context instead of leaving the windows foreign and hibernated forever.
    @discardableResult
    package func reclaimVisibleSpaceContexts() -> Set<MonitorId> {
        guard activeSpaceID != nil, pendingSpaceSnapshot == nil, !spaceContexts.isEmpty else { return [] }
        var touched = Set<MonitorId>()
        let ordered = spaceContexts.keys.sorted {
            ($0.display.value, $0.space) < ($1.display.value, $1.space)
        }
        for key in ordered {
            // A scan can still see the outgoing desktop during a Space animation.
            guard !listedSpaceIDs.contains(key.space), let box = spaceContexts[key],
                let monitor = store.monitors.first(where: { $0.display == key.display }),
                let currentSpace = spaceOfDisplay[monitor.id],
                key.space != currentSpace,
                !suspendedDisplays.contains(monitor.id)
            else { continue }
            let live = box.windowIDs.compactMap { catalog.records[$0] }
            guard !live.isEmpty,
                live.allSatisfy({ !$0.offScreen && ($0.spaceID == nil || $0.spaceID == key.space) })
            else { continue }
            spaceLog("reclaim context space=\(key.space) -> \(currentSpace) monitor=\(monitor.id) windows=\(live.count)")
            spaceContexts.removeValue(forKey: key)
            for record in live { record.spaceID = currentSpace }
            mergeReclaimedContext(
                box, into: monitor, space: currentSpace
            )
            touched.insert(monitor.id)
        }
        return touched
    }

    private func mergeReclaimedContext(_ box: SpaceContextBox, into monitor: MonitorInfo, space: Int) {
        let dx = monitor.frame.x - (box.monitorFrame?.x ?? monitor.frame.x)
        let dy = monitor.frame.y - (box.monitorFrame?.y ?? monitor.frame.y)
        func translated(_ frame: Box) -> Box {
            Box(x: frame.x + dx, y: frame.y + dy, width: frame.width, height: frame.height)
        }
        var assigned = Set(store.monitors.flatMap { mon in
            store.workspaces(for: mon.id).flatMap {
                $0.state.columns.flatMap { $0 } + Array($0.floating.keys)
            }
        })
        assigned.formUnion(pinnedPlacements.keys)
        assigned.formUnion(region.regionWindows)
        let activeIndex = box.workspaces.activeIndex
        let archivedActive = box.workspaces.workspaces.indices.contains(activeIndex)
            ? box.workspaces.workspaces[activeIndex] : nil
        var promotedToTiled = Set<WindowId>()
        if let current = store.activeWorkspace(for: monitor.id), let archivedActive {
            if current.grid.isOn {
                for column in archivedActive.state.columns {
                    let kept = column.filter { catalog.records[$0] != nil && !assigned.contains($0) }
                    guard !kept.isEmpty else { continue }
                    current.state.columns.append(kept)
                    assigned.formUnion(kept)
                }
                for (id, frame) in archivedActive.floating.sorted(by: { $0.key < $1.key })
                where catalog.records[id] != nil && !assigned.contains(id) {
                    let record = catalog.records[id]!
                    let isGridOffFloat = box.floatingDispositions[id] == .gridOffFloating
                        || record.tilingMode == .gridOffFloating
                    if isGridOffFloat && record.classification == .tiled {
                        record.tilingMode = .tiled
                        current.state.columns.append([id])
                        promotedToTiled.insert(id)
                    } else {
                        current.floating[id] = translated(frame)
                    }
                    assigned.insert(id)
                }
            } else {
                var keptGrid: WorkspaceState?
                if case .off(let existing) = current.grid { keptGrid = existing }
                for column in archivedActive.state.columns {
                    let kept = column.filter { catalog.records[$0] != nil && !assigned.contains($0) }
                    guard !kept.isEmpty else { continue }
                    for id in kept {
                        if let record = catalog.records[id] {
                            record.tilingMode = .gridOffFloating
                            current.floating[id] = record.frame
                            deferred.floatingRestores[id] = .gridOffFloating
                        }
                    }
                    keptGrid?.columns.append(kept)
                    assigned.formUnion(kept)
                }
                if let keptGrid { current.grid = .off(kept: keptGrid) }
                for (id, frame) in archivedActive.floating
                where catalog.records[id] != nil && !assigned.contains(id) {
                    current.floating[id] = translated(frame)
                    assigned.insert(id)
                }
            }
            if current.state.focused == nil {
                current.state.focused = current.state.columns.first?.first ?? current.floating.keys.min()
            }
            Model.pruneGroups(&current.state, policy: modelPolicy(on: monitor.id))
        }
        var incoming: [Workspace] = []
        for workspace in box.workspaces.workspaces where workspace !== archivedActive {
            let allowed = workspace.state.columns.flatMap { $0 }.filter {
                catalog.records[$0] != nil && !assigned.contains($0)
            }
            _ = Model.reconcile(&workspace.state, allowed, policy: modelPolicy(on: monitor.id))
            workspace.floating = workspace.floating.filter {
                catalog.records[$0.key] != nil && !assigned.contains($0.key)
            }.mapValues(translated)
            let members = Set(workspace.state.columns.flatMap { $0 }).union(workspace.floating.keys)
            if let focused = workspace.state.focused, !members.contains(focused) {
                workspace.state.focused = workspace.state.columns.first?.first
            }
            if case .off(var kept) = workspace.grid {
                let floated = Set(workspace.floating.keys)
                _ = Model.reconcile(
                    &kept,
                    kept.columns.flatMap { $0 }.filter { floated.contains($0) },
                    policy: modelPolicy(on: monitor.id)
                )
                if let focused = kept.focused, !floated.contains(focused) {
                    kept.focused = kept.columns.first?.first
                }
                workspace.grid = .off(kept: kept)
            }
            guard !workspace.state.columns.isEmpty || !workspace.floating.isEmpty else { continue }
            incoming.append(workspace)
            assigned.formUnion(members)
        }
        if !incoming.isEmpty {
            store.appendWorkspaces(incoming, for: monitor.id)
        }
        for (id, placement) in box.pinnedPlacements
        where catalog.records[id] != nil && pinnedPlacements[id] == nil && !assigned.contains(id) {
            pinnedPlacements[id] = PinnedPlacement(monitor: monitor.id, frame: translated(placement.frame))
            assigned.insert(id)
        }
        for (id, disposition) in box.floatingDispositions {
            guard !promotedToTiled.contains(id), let record = catalog.records[id] else { continue }
            if let mode = disposition.tilingMode { record.tilingMode = mode }
            if disposition != .naturallyFloating { deferred.floatingRestores[id] = disposition }
        }
        for id in box.ownedWindows where catalog.records[id] != nil {
            catalog.records[id]?.spaceID = space
        }
    }

    func forgetWindowFromArchivedContexts(_ id: WindowId) {
        guard !spaceContexts.isEmpty else { return }
        let keys = spaceContexts.keys.filter { spaceContexts[$0]?.windowIDs.contains(id) == true }
        for key in keys {
            guard let box = spaceContexts[key] else { continue }
            let policy = modelPolicy(for: key.display)
            for workspace in box.workspaces.workspaces {
                if workspace.state.columns.contains(where: { $0.contains(id) }) {
                    Model.remove(&workspace.state, id, policy: policy)
                    if workspace.state.focused == id {
                        workspace.state.focused = workspace.state.columns.first?.first
                            ?? workspace.floating.keys.min()
                    }
                }
                if workspace.floating.removeValue(forKey: id) != nil {
                    if case .off(var kept) = workspace.grid {
                        Model.remove(&kept, id, policy: policy)
                        if kept.focused == id { kept.focused = kept.columns.first?.first }
                        workspace.grid = .off(kept: kept)
                    }
                    if workspace.state.focused == id {
                        workspace.state.focused = workspace.state.columns.first?.first
                            ?? workspace.floating.keys.min()
                    }
                }
            }
            spaceContexts[key] = SpaceContextBox(
                workspaces: WorkspaceStore.MonitorContext(
                    workspaces: box.workspaces.workspaces,
                    activeIndex: box.workspaces.activeIndex,
                    nextID: box.workspaces.nextID
                ),
                monitorFrame: box.monitorFrame,
                focusedWindowID: box.focusedWindowID == id ? nil : box.focusedWindowID,
                pinnedPlacements: box.pinnedPlacements.filter { $0.key != id },
                floatingDispositions: box.floatingDispositions.filter { $0.key != id },
                region: box.region,
                regionWidth: box.regionWidth,
                ownedWindows: box.ownedWindows.subtracting([id])
            )
        }
    }

    func retagGraftedWorkspacesToKnownSpaces() {
        for monitor in store.monitors {
            guard let space = spaceOfDisplay[monitor.id], !suspendedDisplays.contains(monitor.id) else { continue }
            for workspace in store.workspaces(for: monitor.id) where workspace.graftedFrom != nil {
                for id in workspace.state.columns.flatMap({ $0 }) + Array(workspace.floating.keys) {
                    catalog.records[id]?.spaceID = space
                }
            }
        }
    }

    package func belongsToActiveSpace(_ record: WindowRecord) -> Bool {
        guard let space = record.spaceID else { return true }
        if !visibleSpaceIDs.isEmpty { return visibleSpaceIDs.contains(space) }
        return activeSpaceID.map { space == $0 } ?? true
    }

    enum PublicationRefusal: Equatable {
        case foreignSpace
        case hibernated
        case displaySuspended(MonitorId)
        case notInContextSpace
    }

    func windowRefusal(_ record: WindowRecord, on monitor: MonitorId) -> PublicationRefusal? {
        if suspendedDisplays.contains(monitor) { return .displaySuspended(monitor) }
        return windowBelongsToContext(record, on: monitor) ? nil : .notInContextSpace
    }

    func windowAllowed(_ record: WindowRecord, on monitor: MonitorId) -> Bool {
        windowRefusal(record, on: monitor) == nil
    }

    private func windowBelongsToContext(_ record: WindowRecord, on monitor: MonitorId) -> Bool {
        SpaceSight.writeAllowed(
            recordSpace: record.spaceID,
            recordDisplaySpace: spaceOfDisplay[monitor],
            activeSpace: activeSpaceID
        )
    }

    func spaceMonitor(for record: WindowRecord, locations: WindowLocations? = nil) -> MonitorInfo? {
        if let location = assignment(of: record.windowID, in: locations), let monitor = store.monitor(with: location.monitor) {
            return monitor
        }
        if region.regionWindow(record.windowID) {
            return region.regionMonitor.flatMap { store.monitor(with: $0) }
        }
        return observedWindowMonitor(record)
    }

    package func focusScope(of id: WindowId) -> MonitorId? {
        catalog.records[id].flatMap { spaceMonitor(for: $0)?.id }
    }

    func publicationRefusal(_ record: WindowRecord, to monitor: MonitorId? = nil) -> PublicationRefusal? {
        guard belongsToActiveSpace(record) else { return .foreignSpace }
        if !hibernatedWindowIDs.isEmpty, hibernatedWindowIDs.contains(record.windowID),
            assignment(of: record.windowID) == nil,
            !(!region.isRegionVacant && region.regionWindow(record.windowID)) { return .hibernated }
        let destination: MonitorId?
        if let monitor {
            destination = monitor
        } else if !region.isRegionVacant && region.regionWindow(record.windowID) {
            destination = region.regionMonitor
        } else {
            destination = spaceMonitor(for: record)?.id
        }
        return destination.flatMap { windowRefusal(record, on: $0) }
    }

    package func canPublish(_ record: WindowRecord, to monitor: MonitorId? = nil) -> Bool {
        publicationRefusal(record, to: monitor) == nil
    }

    package func frameWriteSuppressed(_ record: WindowRecord, to monitor: MonitorId? = nil) -> Bool {
        record.offScreen || record.isNativeFullscreen || !canPublish(record, to: monitor)
    }

    struct MonitorPublishContext {
        let monitorID: MonitorId
        let displaySpace: Int?
        let displaySpaceVisible: Bool
        let hasHibernated: Bool
        let suspended: Bool
    }

    func makeMonitorPublishContext(for monitorID: MonitorId) -> MonitorPublishContext {
        let suspended = suspendedDisplays.contains(monitorID)
        let displaySpace = spaceOfDisplay[monitorID]
        let displaySpaceVisible: Bool
        if let ds = displaySpace {
            if !visibleSpaceIDs.isEmpty {
                displaySpaceVisible = visibleSpaceIDs.contains(ds)
            } else {
                displaySpaceVisible = activeSpaceID.map { ds == $0 } ?? true
            }
        } else {
            displaySpaceVisible = true
        }
        return MonitorPublishContext(
            monitorID: monitorID,
            displaySpace: displaySpace,
            displaySpaceVisible: displaySpaceVisible,
            hasHibernated: !hibernatedWindowIDs.isEmpty,
            suspended: suspended
        )
    }

    @inline(__always)
    func frameWriteSuppressed(_ record: WindowRecord, context: MonitorPublishContext) -> Bool {
        let flags = record.publishFlags
        if flags.offScreen || flags.isNativeFullscreen || context.suspended { return true }
        if let space = flags.spaceID {
            if let displaySpace = context.displaySpace {
                if space != displaySpace || !context.displaySpaceVisible { return true }
            } else {
                if !visibleSpaceIDs.isEmpty, !visibleSpaceIDs.contains(space) { return true }
                if let active = activeSpaceID, space != active { return true }
            }
        }
        if context.hasHibernated, hibernatedWindowIDs.contains(record.windowID),
            assignment(of: record.windowID) == nil,
            !(!region.isRegionVacant && region.regionWindow(record.windowID))
        {
            return true
        }
        return false
    }

    func observedWindowMonitor(_ record: WindowRecord) -> MonitorInfo? {
        if let parked = parker.parkedMonitor(of: record.frame, monitors: store.monitors) {
            return store.monitor(with: parked)
        }
        return store.monitor(
            at: Point(x: record.frame.x + record.frame.width / 2, y: record.frame.y + record.frame.height / 2),
            inFrame: true
        )
    }

    func isForeignFocus(_ id: WindowId) -> Bool {
        catalog.records[id].map { !belongsToActiveSpace($0) } ?? false
    }

    func frameOnSuspendedDisplay(_ frame: Box) -> Bool {
        guard !suspendedDisplays.isEmpty else { return false }
        let center = Point(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
        for monitor in store.monitors {
            if suspendedDisplays.contains(monitor.id) && monitor.frame.contains(center) {
                return true
            }
        }
        return false
    }

    func pruneForeignWindowsFast(locations: FlatWindowMap<(monitor: MonitorId, index: Int)>) {
        guard activeSpaceID != nil else { return }
        let hasSuspended = !suspendedDisplays.isEmpty
        let fastRecords = catalog.fastRecords
        var toPrune: [(id: WindowId, monitor: MonitorId, owner: String)] = []
        locations.forEach { id, location in
            guard let record = fastRecords[id],
                (!hasSuspended || !suspendedDisplays.contains(location.monitor)),
                !windowAllowed(record, on: location.monitor)
            else { return }
            toPrune.append((id, location.monitor, record.ownerName))
        }
        guard !toPrune.isEmpty else { return }
        var touched: Set<MonitorId> = []
        for item in toPrune {
            spaceLog("prune id=\(item.id) owner=\(item.owner)")
            removeWindow(id: item.id)
            touched.insert(item.monitor)
            if focusedWindowID == item.id { focusedWindowID = nil }
        }
        for monitor in touched {
            pruneEmptyInactiveWorkspaces(on: monitor)
        }
    }

    package func pruneForeignWindows(locations: WindowLocations? = nil) {
        guard activeSpaceID != nil else { return }
        let membership = locations ?? placementSnapshot()
        let hasSuspended = !suspendedDisplays.isEmpty
        var touched: Set<MonitorId> = []
        for (id, location) in membership {
            guard let record = catalog.records[id],
                (!hasSuspended || !suspendedDisplays.contains(location.monitor)),
                !windowAllowed(record, on: location.monitor)
            else { continue }
            spaceLog("prune id=\(id) owner=\(record.ownerName)")
            removeWindow(id: id)
            touched.insert(location.monitor)
            if focusedWindowID == id { focusedWindowID = nil }
        }
        if !touched.isEmpty {
            for monitor in touched {
                pruneEmptyInactiveWorkspaces(on: monitor)
            }
        }
    }
}

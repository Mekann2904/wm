import Foundation

extension Engine {
    func updateDisplayContexts(to monitors: [MonitorInfo]) -> Set<MonitorId> {
        defer { commit(at: .event) }
        let old = store.monitors
        guard !monitors.isEmpty,
            Set(monitors.map(\.id)).count == monitors.count,
            Set(monitors.map(\.displayIdentity)).count == monitors.count else { return [] }
        if let docked = panel?.windows.values {
            for id in docked {
                panelLoss[id] = .expected
            }
        }
        let oldByIdentity = Dictionary(uniqueKeysWithValues: old.map { ($0.displayIdentity, $0) })
        let newByIdentity = Dictionary(uniqueKeysWithValues: monitors.map { ($0.displayIdentity, $0) })
        func unchanged(_ previous: MonitorInfo, _ next: MonitorInfo) -> Bool {
            previous.id == next.id && previous.frame == next.frame && previous.workArea == next.workArea
                && previous.backingScale == next.backingScale
        }
        var affected = Set(monitors.filter { next in
            oldByIdentity[next.displayIdentity].map { !unchanged($0, next) } ?? true
        }.map(\.id))
        var retired = Set(old.filter { previous in
            newByIdentity[previous.displayIdentity].map { !unchanged(previous, $0) } ?? true
        }.map(\.id))
        if panel != nil, old.first?.displayIdentity != monitors.first?.displayIdentity {
            if let primary = old.first {
                retired.insert(primary.id)
                if let next = newByIdentity[primary.displayIdentity] { affected.insert(next.id) }
            }
            if let primary = monitors.first {
                affected.insert(primary.id)
                if let previous = oldByIdentity[primary.displayIdentity] { retired.insert(previous.id) }
            }
        }
        let oldSpaces = spaceOfDisplay
        let oldSuspended = suspendedDisplays
        spaceChangeConfirmTimer?.invalidate()
        spaceChangeConfirmTimer = nil
        pendingSpaceSnapshot = nil
        var retiredWindowIDs = Set<WindowId>()
        var relocatedWindowIDs = Set<WindowId>()
        var retiredContexts: [(identity: String, id: MonitorId, context: WorkspaceStore.MonitorContext, frame: Box)] = []
        for monitor in old where retired.contains(monitor.id) {
            let space = oldSpaces[monitor.id]
            let ids = contextWindowIDs(on: monitor.id, space: space ?? activeSpaceID ?? -1)
            retiredWindowIDs.formUnion(ids)
            closeContextWork(on: monitor.id,
                windowIDs: ids)
            if newByIdentity[monitor.displayIdentity] != nil {
                if let space {
                    spaceContexts[SpaceContextKey(monitor: monitor.id, space: space, uuid: monitor.uuid)] = snapshotSpaceContext(for: monitor.id)
                }
            } else {
                retiredContexts.append((monitor.displayIdentity, monitor.id, store.snapshotContext(for: monitor.id), monitor.frame))
                relocatedWindowIDs.formUnion(ids)
            }
        }
        store.replaceMonitorsPreservingContexts(monitors)
        let pinSurvivor = monitors[0]
        for entry in retiredContexts {
            let dx = pinSurvivor.frame.x - entry.frame.x
            let dy = pinSurvivor.frame.y - entry.frame.y
            for (id, placement) in pinnedPlacements where placement.monitor == entry.id {
                pinnedPlacements[id] = PinnedPlacement(
                    monitor: pinSurvivor.id,
                    frame: Box(x: placement.frame.x + dx, y: placement.frame.y + dy,
                               width: placement.frame.width, height: placement.frame.height)
                )
            }
        }
        parkRetiredWindows(relocatedWindowIDs, on: monitors[0])
        let survivors = Set(monitors.map(\.id))
        spaceOfDisplay = Dictionary(uniqueKeysWithValues: monitors.compactMap { next in
            oldByIdentity[next.displayIdentity].flatMap { oldSpaces[$0.id] }.map { (next.id, $0) }
        })
        if let marker = activeSpaceID, !visibleSpaceIDs.contains(marker) { activeSpaceID = nil }
        var suspended: [MonitorId: SuspendedDisplays.Cause] = [:]
        for next in monitors {
            if let previous = oldByIdentity[next.displayIdentity] {
                if let cause = oldSuspended.cause(of: previous.id) {
                    suspended[next.id] = cause
                }
            } else if monitors.count > 1 || activeSpaceID != nil {
                suspended[next.id] = .awaitingConfirmation
            }
        }
        suspendedDisplays.replaceAll(suspended)
        pinnedPlacements = pinnedPlacements.filter { survivors.contains($0.value.monitor) }
        for monitor in monitors where affected.contains(monitor.id) {
            guard let space = spaceOfDisplay[monitor.id] else { continue }
            if reclaimGraftedWorkspaces(for: monitor, space: space) { continue }
            let key = SpaceContextKey(monitor: monitor.id, space: space, uuid: monitor.uuid)
            if let context = spaceContexts.removeValue(forKey: key) { installSpaceContext(context, for: monitor.id) }
        }
        for id in retired { discardPublishedBoxes(on: id) }
        displayWork = displayWork.filter { survivors.contains($0.key) }
        let survivor = monitors[0]
        let survivorSpace = spaceOfDisplay[survivor.id]
        var followIndex: Int?
        for entry in retiredContexts {
            let grafted = store.graftContext(entry.context, originIdentity: entry.identity, into: survivor.id)
            guard !grafted.isEmpty else { continue }
            let dx = survivor.frame.x - entry.frame.x
            let dy = survivor.frame.y - entry.frame.y
            for workspace in grafted {
                for id in workspace.state.columns.flatMap({ $0 }) + Array(workspace.floating.keys) {
                    if let space = survivorSpace { catalog.records[id]?.spaceID = space }
                }
                workspace.floating = workspace.floating.mapValues { frame in
                    Box(x: frame.x + dx, y: frame.y + dy, width: frame.width, height: frame.height)
                }
            }
            if followIndex == nil,
                let focused = focusedWindowID, retiredWindowIDs.contains(focused),
                let target = grafted.first(where: { $0.wasActiveOnOrigin }),
                let index = store.index(ofWorkspace: target.id, for: survivor.id),
                !suspendedDisplays.contains(survivor.id)
            {
                followIndex = index
            }
        }
        if let followIndex {
            switchWorkspace(monitorID: survivor.id, toIndex: followIndex, forceInstant: true)
        }
        return affected
    }

    private func parkRetiredWindows(_ ids: Set<WindowId>, on monitor: MonitorInfo) {
        let corner = ParkCorner.parkingCorner(for: monitor, monitors: store.monitors)
        for id in ids {
            guard let record = catalog.records[id],
                !record.presumedMinimized,
                !record.isNativeFullscreen,
                !isPanelWindow(id)
            else { continue }
            let size = lastApplied[id] ?? record.frame
            let frame = parker.parkedFrame(
                windowSize: (size.width, size.height),
                monitor: monitor,
                corner: corner
            )
            lastApplied[id] = frame
            applier.enqueue(record, frame: frame, verifiable: false, anchoredRight: false)
            record.writeFailures = 0
        }
    }
}

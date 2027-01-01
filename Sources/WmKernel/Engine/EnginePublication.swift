import Foundation
import WmCore

extension WindowRecord {
    func fittingTile(_ tile: Box) -> Box {
        guard isFixedSize else { return tile }
        return Box(x: tile.x + max(0, (tile.width - frame.width) / 2).rounded(),
                   y: tile.y + max(0, (tile.height - frame.height) / 2).rounded(),
                   width: frame.width, height: frame.height)
    }

    func writableFrame(_ target: Box) -> Box {
        guard isFixedSize else { return target }
        return Box(x: target.x, y: target.y, width: frame.width, height: frame.height)
    }
}

extension Engine {
    package func healModel(monitorID: MonitorId, workspaceIndex: Int) {
        guard let workspace = store.workspace(monitorID: monitorID, index: workspaceIndex) else { return }
        // Asked per window of the workspace: the union of every known window used to be built
        // for each relayout. (Dec 18)
        let listed = catalog.windowServerIDs
        let fastRecords = catalog.fastRecords
        // Without a window-server list every member counts as known, as the union did.
        var hasStale = false
        outer: for column in workspace.state.columns {
            for id in column {
                if fastRecords[id] == nil && !(listed?.contains(id) ?? true) {
                    hasStale = true
                    break outer
                }
            }
        }
        guard hasStale else { return }
        if platform.sessionIsBlind { return }
        guard let context = workspaceContext(monitorID: monitorID, index: workspaceIndex) else { return }

        var stale: [WindowId] = []
        var present: [WindowId] = []
        for column in workspace.state.columns {
            for id in column {
                if fastRecords[id] != nil || (listed?.contains(id) ?? true) {
                    present.append(id)
                } else {
                    stale.append(id)
                }
            }
        }
        _ = Model.reconcile(
            &workspace.state,
            present,
            policy: modelPolicy(on: monitorID)
        )
        for id in stale { appliedBoxes.removeValue(forKey: id) }
        if let focused = workspace.state.focused, stale.contains(focused) {
            workspace.state.focused = workspace.state.columns.first?.first
        }
        if let focused = focusedWindowID, stale.contains(focused) {
            focusedWindowID = nil
        }
        releaseStaleLayoutPins(in: context)
    }

    func appendFloatingWrites(
        for monitor: MonitorInfo,
        workspaceIndex: Int,
        into batch: inout [FrameApplier.BatchWrite]
    ) {
        guard let workspace = store.workspace(monitorID: monitor.id, index: workspaceIndex) else { return }
        guard !workspace.floating.isEmpty else { return }
        appendFloatingWrites(
            workspace: workspace,
            monitor: monitor,
            workspaceIndex: workspaceIndex,
            pubCtx: makeMonitorPublishContext(for: monitor.id),
            hasActiveGesture: changes.hasActiveDrags,
            regionVacant: region.isRegionVacant,
            monitors: store.monitors,
            fastRecords: catalog.fastRecords,
            applied: appliedBoxes,
            into: &batch
        )
    }

    func appendFloatingWrites(
        workspace: Workspace,
        monitor: MonitorInfo,
        workspaceIndex: Int,
        pubCtx: MonitorPublishContext,
        hasActiveGesture: Bool,
        regionVacant: Bool,
        monitors: [MonitorInfo],
        fastRecords: FlatWindowMap<WindowRecord>,
        applied: FlatWindowMap<Box>,
        into batch: inout [FrameApplier.BatchWrite]
    ) {
        let pin = pins.providers.isEmpty ? nil : layoutPin(monitor: monitor.id, workspaceIndex: workspaceIndex)
        guard pin?.solitary != true else { return }
        let hasPinned = !pinnedPlacements.isEmpty
        let workArea = monitor.workArea
        let parkerLocal = parker
        let floating = workspace.floating
        let gridOn = workspace.grid.isOn
        let clampArea = gridOn ? tilingArea(for: monitor) : monitor.frame
        let minParkY = Parker.minimumParkY(for: monitors)
        for (id, savedFrame) in floating {
            if hasPinned && pinnedPlacements[id] != nil { continue }
            if id == pin?.window { continue }
            guard let record = fastRecords[id] else { continue }
            let landing = gridOn
                ? savedFrame.clamped(into: clampArea)
                : savedFrame.hangingInside(clampArea, strip: Engine.floatingDragStrip)
            if frameWriteSuppressed(record, context: pubCtx) { continue }
            if hasActiveGesture && (changes.isDragging(id) || changes.isResizing(id)) {
                Trace.log("refused write-during-gesture id=\(id) frame=(\(landing.x),\(landing.y))")
                continue
            }
            let frame = record.writableFrame(landing)
            let previous = applied.updateValue(frame, forKey: id) ?? record.frame
            let parked = frame.y >= minParkY && parkerLocal.isParked(frame, monitors: monitors)
            let wasParked = previous.y >= minParkY && parkerLocal.isParked(previous, monitors: monitors)
            let anchoredRight = !regionVacant && region.regionWindow(id)
            let positionFirst = !parked && !anchoredRight && !wasParked
                && FrameApplier.positionBeforeSize(
                    reference: previous, target: frame, workArea: workArea
                )
            batch.append(
                FrameApplier.BatchWrite(
                    record: record,
                    frame: frame,
                    verifiable: !parked,
                    anchoredRight: anchoredRight,
                    forceSize: false,
                    positionFirst: positionFirst,
                    background: parked && wasParked
                )
            )
        }
    }

    func applyFloating(for monitor: MonitorInfo, workspaceIndex: Int) {
        guard let workspace = store.workspace(monitorID: monitor.id, index: workspaceIndex),
            !workspace.floating.isEmpty else { return }
        var localBatch: [FrameApplier.BatchWrite] = []
        swap(&localBatch, &batchScratch)
        localBatch.removeAll(keepingCapacity: true)
        if localBatch.capacity < workspace.floating.count {
            localBatch.reserveCapacity(workspace.floating.count)
        }
        appendFloatingWrites(for: monitor, workspaceIndex: workspaceIndex, into: &localBatch)
        applier.enqueueBatch(localBatch)
        localBatch.removeAll(keepingCapacity: true)
        swap(&localBatch, &batchScratch)
    }

    /// A shutdown restore writes a window wherever it is, on another Space or minimized: with
    /// the daemon going away, nothing would be left to bring a parked window back. The write is
    /// not verified, since a window that is not on the shown Space has no frame to read back
    /// that means anything here.
    func restoreFrame(_ id: WindowId, _ frame: Box) {
        guard let record = catalog.fastRecords[id], !record.isNativeFullscreen else { return }
        if changes.isDragging(id) || changes.isResizing(id) { return }
        let frame = record.writableFrame(frame)
        appliedBoxes[id] = frame
        applier.enqueue(record, frame: frame, verifiable: false)
    }

    public func applyFrame(_ id: WindowId, _ frame: Box, on monitor: MonitorId? = nil, forceSize: Bool = false) {
        writeFrame(id, frame, on: monitor, forceSize: forceSize)
    }

    /// A landing; one written for a transition carries its operation, so the write lane
    /// refuses the frame when the kernel ended the transition meanwhile. False when the
    /// kernel knows no such window, holds its writes, or a gesture has it.
    @discardableResult func writeFrame(
        _ id: WindowId, _ frame: Box, on monitor: MonitorId?, forceSize: Bool = false,
        operation: (any TransitionOperation)? = nil, knownParked: Bool? = nil
    ) -> Bool {
        guard let record = catalog.fastRecords[id] else { return false }
        if frameWriteSuppressed(record, to: monitor) {
            return false
        }
        if changes.isDragging(id) || changes.isResizing(id) {
            Trace.log("refused write-during-gesture id=\(id) frame=(\(frame.x),\(frame.y))")
            return false
        }
        let frame = record.writableFrame(frame)
        let previous = appliedBoxes.updateValue(frame, forKey: id) ?? record.frame
        let parked = knownParked ?? parker.isParked(frame, monitors: store.monitors)
        let wasParked = parker.isParked(previous, monitors: store.monitors)
        let anchoredRight = region.regionWindow(id)
        let moveFirst: Bool
        if forceSize && parked {
            moveFirst = true
        } else if !parked, !anchoredRight,
            let monitorID = monitor, let workArea = store.monitor(with: monitorID)?.workArea,
            !wasParked
        {
            moveFirst = FrameApplier.positionBeforeSize(
                reference: previous, target: frame, workArea: workArea
            )
        } else {
            moveFirst = false
        }
        applier.enqueue(
            record,
            frame: frame,
            verifiable: !parked,
            anchoredRight: anchoredRight,
            forceSize: forceSize,
            positionFirst: moveFirst,
            background: parked && wasParked,
            operation: operation
        )
        return true
    }

    package static func frameIsVisiblyNew(_ last: Box?, _ next: Box) -> Bool {
        guard let last else { return true }
        return last.x.rounded() != next.x.rounded()
            || last.y.rounded() != next.y.rounded()
            || last.width.rounded() != next.width.rounded()
            || last.height.rounded() != next.height.rounded()
    }

    /// A glide's frame: newest first, written once, never read back. The
    /// landing is an `applyFrame`, which is verified.
    package func dispatchFrame(
        id: WindowId, frame: Box, on monitor: MonitorId, forceSize: Bool = false, operation: (any TransitionOperation)? = nil
    ) -> Bool {
        guard let record = catalog.fastRecords[id] else { return false }
        if frameWriteSuppressed(record, to: monitor) {
            return true
        }
        let frame = record.writableFrame(frame)
        guard forceSize || Engine.frameIsVisiblyNew(appliedBoxes[id], frame) else { return true }
        appliedBoxes[id] = frame
        let now = clock()
        if let last = lastGlideFrameAt[monitor], now - last > 0.03 {
            Trace.log("glide frame gap \(Trace.ms(last))")
        }
        lastGlideFrameAt[monitor] = now
        applier.stream(record, frame: frame, anchoredRight: region.regionWindow(id), forceSize: forceSize, operation: operation)
        return true
    }

    /// The kernel's handling of an ended cover: the switch settles, the focus lands when it
    /// may, and the neighbours of the new workspace warm their snapshots.
    package func coverEnded(focusMonitor: MonitorId, focusRequest: FocusRequest?) {
        settleAfterPublication(on: focusMonitor)
        if mayLandPublicationFocus(on: focusMonitor, request: focusRequest) {
            focusSwitchedWorkspaceAnchor(monitorID: focusMonitor)
        }
        prewarmAdjacentWorkspaceSlides(on: focusMonitor)
    }

    private func prewarmAdjacentWorkspaceSlides(on monitorID: MonitorId) {
        guard slidesAnimate, let monitor = store.monitor(with: monitorID),
            let transitions = transitionExtension else { return }
        let active = store.activeWorkspaceIndex(for: monitorID)
        let list = store.workspaces(for: monitorID)
        var windows: [WindowId] = []
        for index in [active - 1, active + 1] where list.indices.contains(index) {
            windows += resolveTargetBoxes(monitor: monitor, workspaceIndex: index).keys
            windows += list[index].floating.keys
        }
        transitions.prewarmSnapshots(of: windows)
    }

    package func mayLandPublicationFocus(on monitor: MonitorId, request: FocusRequest? = nil) -> Bool {
        if let request { return focusRequestIsCurrent(request, on: monitor) }
        guard let focused = focusedWindowID, let owner = assignment(of: focused)?.monitor else { return true }
        return owner == monitor
    }

    package func settleAfterPublication(on monitorID: MonitorId) {
        defer { commit(at: .event) }
        lastGlideFrameAt[monitorID] = nil
        guard let monitor = store.monitor(with: monitorID) else { return }
        parkPending(on: monitorID)
        pruneEmptyInactiveWorkspaces(on: monitorID)
        deferred.prunes.remove(monitorID)
        drainPendingAdoptions(on: monitorID)
        relayout(monitor: monitor, animated: false)
        if deferred.reveals.remove(monitorID) != nil {
            revealFocused(monitorID: monitorID)
        }
        raiseDeferredFloaters(on: monitorID)
        persistState()
    }

    package func drainPendingAdoptions(on monitor: MonitorId? = nil) {
        guard !deferred.regionClaims.isEmpty || !deferred.adoptions.isEmpty else { return }
        let claims = deferred.regionClaims.filter { id in
            guard let monitor, let record = catalog.records[id] else { return true }
            return spaceMonitor(for: record)?.id == monitor || region.regionMonitor == monitor
        }
        deferred.regionClaims.removeAll { claims.contains($0) }
        for id in claims {
            guard let record = catalog.records[id] else { continue }
            switch region.disposition(of: record, titleKnown: true) {
            case .claim:
                if region.claim(record) { continue }
            case .pending(let grace):
                holdForRegion(record, grace: grace)
                continue
            case .unowned:
                break
            }
            // The owner no longer takes the window: the kernel places it with the adoptions.
            if !deferred.adoptions.contains(id) { deferred.adoptions.append(id) }
        }
        let ids = deferred.adoptions.filter { id in
            monitor == nil || deferred.createdPlacements[id]?.monitor == monitor
                || (deferred.createdPlacements[id] == nil && catalog.records[id].flatMap { spaceMonitor(for: $0)?.id } == monitor)
        }
        let drained = Set(ids)
        deferred.adoptions.removeAll { drained.contains($0) }
        for id in ids {
            guard let record = catalog.records[id], let target = createdPlacementTarget(for: record) else { continue }
            _ = adoptCreatedPlacement(record, target: target)
        }
        refreshCaptureWanted()
    }

    func pruneEmptyInactiveWorkspaces(on display: MonitorId? = nil) {
        var pruned = false
        for monitor in store.monitors where display == nil || monitor.id == display {
            let before = store.workspaces(for: monitor.id).count
            _ = store.pruneEmptyInactive(for: monitor.id)
            if store.workspaces(for: monitor.id).count != before { pruned = true }
        }
        if pruned { askOverlay { $0.refresh() } }
    }

    package static func raiseOrder(
        columns: [[WindowId]],
        boxes: [WindowId: Box],
        viewport: Double,
        area: Box,
        floating: [(id: WindowId, frame: Box, pinned: Bool)],
        focused: WindowId?
    ) -> [WindowId] {
        var order: [WindowId] = []
        var seen = Set<WindowId>()
        for column in columns {
            for id in column where !seen.contains(id) {
                guard let box = boxes[id] else { continue }
                if Box(x: box.x - viewport, y: box.y, width: box.width, height: box.height).overlaps(area) {
                    order.append(id)
                    seen.insert(id)
                }
            }
        }
        for entry in floating where !seen.contains(entry.id) {
            if entry.pinned || entry.frame.overlaps(area) {
                order.append(entry.id)
                seen.insert(entry.id)
            }
        }
        if let focused, let index = order.firstIndex(of: focused) {
            order.remove(at: index)
            order.append(focused)
        }
        return order
    }

    func parkPending(on display: MonitorId? = nil) {
        guard !deferred.parks.isEmpty else { return }
        let pending = deferred.parks.filter { display == nil || $0.0 == display }
        deferred.parks.removeAll { display == nil || $0.0 == display }
        for (monitorID, workspaceID) in pending {
            guard let index = store.index(ofWorkspace: workspaceID, for: monitorID),
                store.activeWorkspace(for: monitorID)?.id != workspaceID
            else { continue }
            park(monitorID: monitorID, workspaceIndex: index)
        }
    }

    package static func captureSlotPixels(for box: Box, scale: Double) -> PictureSize {
        PictureSize(
            width: max(Int((box.width * scale).rounded()), 1),
            height: max(Int((box.height * scale).rounded()), 1)
        )
    }

    /// The parking corner of `record`, at the size it was last written, or at `size` for a window
    /// parked ahead of the layout that will show it.
    public func parkFrame(
        for record: WindowRecord, monitor: MonitorInfo, corner: ParkCorner? = nil,
        size: (width: Double, height: Double)? = nil
    ) -> Box {
        let frame = appliedBoxes[record.windowID] ?? record.frame
        let windowSize = record.isFixedSize ? (record.frame.width, record.frame.height) : size ?? (frame.width, frame.height)
        return parker.parkedFrame(
            windowSize: windowSize,
            monitor: monitor,
            corner: corner ?? ParkCorner.parkingCorner(for: monitor, monitors: store.monitors)
        )
    }

    /// Parks a workspace that is not shown. Each window takes the size the workspace's layout
    /// gives it, so the switch that shows it writes positions alone: a resize on that switch
    /// reached the app after the slide's cover lifted, and the slide staged the window at its
    /// old size and stretched its snapshot into the new one.
    package func park(monitorID: MonitorId, workspaceIndex: Int) {
        guard let monitor = store.monitor(with: monitorID),
            let workspace = store.workspace(monitorID: monitorID, index: workspaceIndex) else { return }
        let columns = workspace.state.columns
        let pinned = pins.providers.isEmpty ? nil : pinnedFrame(monitor: monitor.id, workspaceIndex: workspaceIndex)
        let monitors = store.monitors
        let corner = ParkCorner.parkingCorner(for: monitor, monitors: monitors)
        let regionVacant = region.isRegionVacant
        let pubCtx = makeMonitorPublishContext(for: monitor.id)
        let hasActiveGesture = changes.hasActiveDrags
        var totalMembers = workspace.floating.count
        for column in columns { totalMembers += column.count }
        var localBatch: [FrameApplier.BatchWrite] = []
        swap(&localBatch, &batchScratch)
        localBatch.removeAll(keepingCapacity: true)
        if localBatch.capacity < totalMembers {
            localBatch.reserveCapacity(totalMembers)
        }
        let fastRecords = catalog.fastRecords
        let parkerLocal = parker
        let appliedLocal = appliedBoxes
        let minParkY = Parker.minimumParkY(for: monitors)
        var resized: [WindowId] = []
        let trackResized = slidesAnimate && abs(workspaceIndex - store.activeWorkspaceIndex(for: monitorID)) == 1

        if workspace.state.pageGroups.isEmpty, pins.providers.isEmpty, !workspace.overlayRetreat,
            !columns.isEmpty, !catalog.hasSizeConstraints(in: columns)
        {
            let policy = modelPolicy(on: monitor.id)
            Model.normalizeDisplayedPage(&workspace.state, policy: policy)
            let area = tilingArea(for: monitor)
            let count = columns.count
            let pageColumns = min(count, policy.visibleColumns)
            let gap = max(config.innerGap, 0)
            let gapFraction = area.width > 0 ? gap / area.width : 0
            let fraction = pageColumns <= 1
                ? 1.0
                : (1.0 - gapFraction * Double(pageColumns - 1)) / Double(pageColumns)
            let colWidth = max(1, (area.width * fraction).rounded())
            let rowGapFraction = area.height > 0 ? max(0, gap / area.height) : 0
            for column in columns {
                let rowCount = column.count
                guard rowCount > 0 else { continue }
                let available = max(0, 1 - rowGapFraction * Double(rowCount - 1))
                let rowHeight = max(1, (area.height * (available / Double(rowCount))).rounded())
                let rawParked = parkerLocal.parkedFrame(
                    windowSize: (colWidth, rowHeight),
                    monitor: monitor,
                    corner: corner
                )
                for id in column {
                    guard let record = fastRecords[id] else { continue }
                    if frameWriteSuppressed(record, context: pubCtx) { continue }
                    if hasActiveGesture && (changes.isDragging(id) || changes.isResizing(id)) {
                        Trace.log("refused write-during-gesture id=\(id) frame=(\(rawParked.x),\(rawParked.y))")
                        continue
                    }
                    let frame = record.writableFrame(rawParked)
                    let previous = appliedLocal.updateValue(frame, forKey: id) ?? record.frame
                    let wasParked = previous.y >= minParkY && parkerLocal.isParked(previous, monitors: monitors)
                    let anchoredRight = !regionVacant && region.regionWindow(id)
                    localBatch.append(
                        FrameApplier.BatchWrite(
                            record: record,
                            frame: frame,
                            verifiable: false,
                            anchoredRight: anchoredRight,
                            forceSize: false,
                            positionFirst: false,
                            background: wasParked
                        )
                    )
                    if trackResized, previous.width != frame.width || previous.height != frame.height {
                        resized.append(id)
                    }
                }
            }
        } else {
            let layout = resolveTargets(monitor: monitor, workspaceIndex: workspaceIndex).boxes
            for column in columns {
                for id in column {
                    guard let record = fastRecords[id] else { continue }
                    if frameWriteSuppressed(record, context: pubCtx) { continue }
                    let baseSize: (Double, Double)
                    if record.isFixedSize {
                        let base = appliedLocal[id] ?? record.frame
                        baseSize = (base.width, base.height)
                    } else if let box = layout[id] {
                        baseSize = (box.width, box.height)
                    } else {
                        let base = appliedLocal[id] ?? record.frame
                        baseSize = (base.width, base.height)
                    }
                    let rawFrame = parkerLocal.parkedFrame(
                        windowSize: baseSize,
                        monitor: monitor,
                        corner: corner
                    )
                    if hasActiveGesture && (changes.isDragging(id) || changes.isResizing(id)) {
                        Trace.log("refused write-during-gesture id=\(id) frame=(\(rawFrame.x),\(rawFrame.y))")
                        continue
                    }
                    let frame = record.writableFrame(rawFrame)
                    let previous = appliedLocal.updateValue(frame, forKey: id) ?? record.frame
                    let wasParked = parkerLocal.isParked(previous, monitors: monitors)
                    let anchoredRight = !regionVacant && region.regionWindow(id)
                    localBatch.append(
                        FrameApplier.BatchWrite(
                            record: record,
                            frame: frame,
                            verifiable: false,
                            anchoredRight: anchoredRight,
                            forceSize: false,
                            positionFirst: false,
                            background: wasParked
                        )
                    )
                    if trackResized, previous.width != frame.width || previous.height != frame.height {
                        resized.append(id)
                    }
                }
            }
        }

        if !workspace.floating.isEmpty {
            for id in Array(workspace.floating.keys) {
                guard let record = fastRecords[id] else { continue }
                let current = appliedLocal[id] ?? record.frame
                // A pinned free window is written at the pin's frame, not at the one it keeps. Its
                // stored frame is the one the workspace gives back when the pin ends.
                if !parkerLocal.isParked(current, monitors: monitors), id != pinned?.pin.window {
                    workspace.floating[id] = current
                }
                if frameWriteSuppressed(record, context: pubCtx) { continue }
                let landing = id == pinned?.pin.window ? pinned?.frame : workspace.floating[id]
                let baseSize: (Double, Double)
                if record.isFixedSize {
                    baseSize = (current.width, current.height)
                } else if let box = landing {
                    baseSize = (box.width, box.height)
                } else {
                    baseSize = (current.width, current.height)
                }
                let rawFrame = parkerLocal.parkedFrame(
                    windowSize: baseSize,
                    monitor: monitor,
                    corner: corner
                )
                if hasActiveGesture && (changes.isDragging(id) || changes.isResizing(id)) {
                    Trace.log("refused write-during-gesture id=\(id) frame=(\(rawFrame.x),\(rawFrame.y))")
                    continue
                }
                let frame = record.writableFrame(rawFrame)
                let previous = appliedLocal.updateValue(frame, forKey: id) ?? record.frame
                let wasParked = parkerLocal.isParked(previous, monitors: monitors)
                let anchoredRight = !regionVacant && region.regionWindow(id)
                localBatch.append(
                    FrameApplier.BatchWrite(
                        record: record,
                        frame: frame,
                        verifiable: false,
                        anchoredRight: anchoredRight,
                        forceSize: false,
                        positionFirst: false,
                        background: wasParked
                    )
                )
                if trackResized, previous.width != frame.width || previous.height != frame.height {
                    resized.append(id)
                }
            }
        }
        applier.enqueueBatch(localBatch)
        localBatch.removeAll(keepingCapacity: true)
        swap(&localBatch, &batchScratch)
        // The slide's snapshots are keyed by size: a window resized here has none until its
        // workspace's neighbours warm again, and the switch to it would capture the window itself.
        // The warm waits for the resize to be written; a capture of the queued resize reads the
        // window at its old size. Only workspaces adjacent to the active one warm snapshots here;
        // distant workspaces still pre-resize and warm once the user moves beside them.
        if trackResized, !resized.isEmpty {
            snapshotWarms.formUnion(resized)
        }
    }
}

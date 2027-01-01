import CoreGraphics
import Foundation
import WmCore

extension Engine {
    package func rebuildFromWindows() {
        defer { commit(at: .event) }
        catalog.refresh()
        region.claimVacant(explicit: false, locations: nil)
        let rebuildLocations = placementSnapshot()

        for monitor in store.monitors {
            let managed = catalog.records.values
                .filter { $0.isTiled }
                .filter { !region.regionWindow($0.windowID) }
                .filter { !regionHolds($0.windowID) }
                .compactMap { record -> (WindowRecord, AdmissionTarget)? in
                    guard let target = admissionTarget(for: record, locations: rebuildLocations), target.monitor.id == monitor.id else { return nil }
                    return (record, target)
                }

            var boxes: [WindowId: Box] = [:]
            for (record, target) in managed {
                stampAdmission(record, target: target)
                boxes[record.windowID] = record.frame
            }

            var state = Model.reconstruct(boxes, tilingArea(for: monitor).x)
            state.viewport = snapViewport(state.viewport, monitor: monitor)
            store.workspaces(for: monitor.id)[store.activeWorkspaceIndex(for: monitor.id)].state = state
        }

        let floatingLocations = placementSnapshot()
        for record in catalog.records.values
        where record.isFloating && belongsToActiveSpace(record)
        {
            anchorFloatingWindow(record, locations: floatingLocations)
        }

        if focusedWindowID == nil {
            for monitor in store.monitors {
                guard let workspace = store.activeWorkspace(for: monitor.id) else { continue }
                if let id = workspace.state.focused ?? workspace.state.columns.first?.first {
                    focusedWindowID = id
                    workspace.state.focused = id
                    break
                }
            }
        }

        observeKnownApps()
        refreshCaptureWanted()
        relayoutAll(animated: false)
    }

    private func snapViewport(_ viewport: Double, monitor: MonitorInfo) -> Double {
        let columnWidth = tilingArea(for: monitor).width / Double(visibleColumns(on: monitor.id))
        guard columnWidth > 0 else { return viewport }
        return max(0, (viewport / columnWidth).rounded() * columnWidth)
    }

    private func removalsAllowedFast(
        locations: FlatWindowMap<(monitor: MonitorId, index: Int)>,
        sessionUnavailable: Bool,
        isKnown: (WindowId) -> Bool
    ) -> (allowed: Bool, hasMissing: Bool) {
        guard catalog.windowServerIDs != nil else { return (false, false) }
        let totalCount = locations.count
        guard totalCount > 0 else { return (true, false) }
        var missing = 0
        locations.forEach { id, _ in
            if !isKnown(id) { missing += 1 }
        }

        let verdict = PresencePolicy.verdict(
            missing: missing,
            total: totalCount,
            sessionUnavailable: missing > 0 && sessionUnavailable,
            streak: catalog.lastScanVerdict.streak
        )
        return (verdict.allowsRemoval, missing > 0)
    }

    private func removalsAllowed(
        locations: WindowLocations,
        sessionUnavailable: Bool,
        isKnown: (WindowId) -> Bool
    ) -> (allowed: Bool, hasMissing: Bool) {
        guard catalog.windowServerIDs != nil else { return (false, false) }
        let totalCount = locations.count
        guard totalCount > 0 else { return (true, false) }
        var missing = 0
        for id in locations.keys where !isKnown(id) { missing += 1 }

        let verdict = PresencePolicy.verdict(
            missing: missing,
            total: totalCount,
            sessionUnavailable: missing > 0 && sessionUnavailable,
            streak: catalog.lastScanVerdict.streak
        )
        return (verdict.allowsRemoval, missing > 0)
    }

    private func hasVisibleDrift(monitor: MonitorInfo, workspaceIndex: Int) -> Bool {
        guard let workspace = store.workspace(monitorID: monitor.id, index: workspaceIndex) else {
            return false
        }
        let workArea = monitor.workArea
        let now = clock()
        let monitors = store.monitors
        let records = catalog.fastRecords
        let pubCtx = makeMonitorPublishContext(for: monitor.id)
        let hasActiveGesture = changes.hasActiveDrags
        let hasSuspended = !suspendedDisplays.isEmpty

        var candidates: [(id: WindowId, actual: Box, target: Box, parked: Bool)] = []

        @inline(__always)
        func checkBox(id: WindowId, box: Box, parked: Bool) {
            guard let record = records[id], !frameWriteSuppressed(record, context: pubCtx),
                !(hasSuspended && frameOnSuspendedDisplay(record.frame)) else { return }
            if now - record.createdAt < DragGate.minimumAge * 2 { return }
            if hasActiveGesture && (changes.isDragging(id) || changes.isResizing(id)) { return }
            guard box.overlaps(workArea) else { return }
            if parked {
                if !parker.matchesParkedTarget(record.frame, target: box, monitors: monitors) {
                    candidates.append((id, record.frame, box, true))
                }
                return
            }
            if abs(record.frame.x - box.x) > 1 || abs(record.frame.y - box.y) > 1
                || abs(record.frame.width - box.width) > 1 || abs(record.frame.height - box.height) > 1
            {
                candidates.append((id, record.frame, box, false))
            }
        }

        func finishDriftCheck() -> Bool {
            guard !candidates.isEmpty else { return false }
            let drifted: [(id: WindowId, actual: Box, target: Box, parked: Bool)] =
                applier.withReadOnlyWriteState(now: now) { inFlight, isConstrained in
                    candidates.filter { item in
                        if item.parked {
                            return !inFlight(item.id)
                        }
                        return !isConstrained(item.id, item.target) && !inFlight(item.id)
                    }
                }
            guard !drifted.isEmpty else { return false }
            for item in drifted {
                if !item.parked {
                    Trace.log("drift id=\(item.id) actual=(\(item.actual.x),\(item.actual.y)) target=(\(item.target.x),\(item.target.y))")
                }
                applier.invalidate(item.id)
            }
            return true
        }

        // Fast zero-allocation path for ordinary column layouts (no page groups, pins, retreat, or fixed-size).
        if workspace.state.pageGroups.isEmpty, pins.providers.isEmpty, !workspace.overlayRetreat {
            let columns = workspace.state.columns
            if columns.isEmpty {
                Model.normalizeDisplayedPage(&workspace.state, policy: modelPolicy(on: monitor.id))
                return false
            }
            let area = tilingArea(for: monitor)
            if area.width <= 0 || area.height <= 0 || !catalog.hasSizeConstraints(in: columns) {
                let visible = visibleColumns(on: monitor.id)
                Model.normalizeDisplayedPage(&workspace.state, policy: LayoutPolicy(visibleColumns: visible))
                let count = columns.count
                let pageColumns = min(count, visible)
                let gap = max(config.innerGap, 0)
                let gapFraction = area.width > 0 ? gap / area.width : 0
                let fraction = pageColumns <= 1
                    ? 1.0
                    : (1.0 - gapFraction * Double(pageColumns - 1)) / Double(pageColumns)
                let colWidth = area.width * fraction
                let rowGapFraction = area.height > 0 ? max(0, gap / area.height) : 0
                let contentWidth = Double(count) * colWidth + Double(count - 1) * gap
                var viewport = workspace.state.viewport
                if let page = workspace.state.displayedPage {
                    for c in 0..<count {
                        if columns[c].contains(page.anchorWindow) {
                            viewport = Double(c) * (colWidth + gap)
                            break
                        }
                    }
                }
                viewport = Model.clampViewport(viewport, contentWidth, area.width)
                let corner = ParkCorner.parkingCorner(for: monitor, monitors: monitors)
                var x = 0.0
                for columnIndex in 0..<count {
                    if columnIndex > 0 { x += gap }
                    let column = columns[columnIndex]
                    let rowCount = column.count
                    if rowCount > 0 {
                        let available = max(0, 1 - rowGapFraction * Double(rowCount - 1))
                        let height = area.height * (available / Double(rowCount))
                        var y = 0.0
                        for slot in 0..<rowCount {
                            if slot > 0 { y += gap }
                            let id = column[slot]
                            let screenBox = Engine.alignBoxPreservingSize(
                                Box(x: x + area.x - viewport, y: y + area.y, width: colWidth, height: height)
                            )
                            if screenBox.overlaps(area) {
                                checkBox(id: id, box: screenBox, parked: false)
                            } else {
                                let parkedBox = parker.parkedFrame(
                                    windowSize: (screenBox.width, screenBox.height),
                                    monitor: monitor,
                                    corner: corner
                                )
                                checkBox(id: id, box: parkedBox, parked: true)
                            }
                            y += height
                        }
                    }
                    x += colWidth
                }
                return finishDriftCheck()
            }
        }

        let viewportBefore = workspace.state.viewport
        defer { workspace.state.viewport = viewportBefore }
        let boxes = resolveTargetBoxes(monitor: monitor, workspaceIndex: workspaceIndex)
        for (id, box) in boxes {
            checkBox(id: id, box: box, parked: parker.isParked(box, monitors: monitors))
        }
        return finishDriftCheck()
    }

    package static func shouldAdoptFrontmostFocus(
        id: WindowId,
        currentFocus: WindowId?,
        known: Bool,
        assigned: Bool,
        isPanel: Bool
    ) -> Bool {
        id != currentFocus && known && (assigned || isPanel)
    }

    package static func shouldProbeFrontmostFocus(
        focused: WindowId?,
        focusedPid: Int32?,
        frontmostPid: Int32
    ) -> Bool {
        guard focused != nil else { return true }
        return focusedPid != frontmostPid
    }

    private func adoptFrontmostFocus() {
        guard let pid = platform.frontmostPID else { return }
        guard Engine.shouldProbeFrontmostFocus(
            focused: focusedWindowID,
            focusedPid: focusedWindowID.flatMap { catalog.records[$0]?.pid },
            frontmostPid: pid
        ) else { return }
        guard let anyRecord = catalog.records.values.first(where: { $0.pid == pid }) else { return }
        let request = issueFocusRequest()
        platform.focusedWindow(of: anyRecord) { [weak self] id in
            guard let self, self.platform.frontmostPID == pid, let id,
                Engine.shouldAdoptFrontmostFocus(
                    id: id,
                    currentFocus: self.focusedWindowID,
                    known: self.catalog.records[id] != nil,
                    // A float of the shown workspace is the application's window too.
                    assigned: self.assignment(of: id) != nil,
                    isPanel: self.region.regionWindow(id)
                )
            else { return }
            self.acceptFocusObservation(id, request: request, reveal: true)
        }
    }

    package func fullReconcile() {
        catalog.refresh()
        fullReconcileBody()
    }

    package static func scanStride(quietTicks: Int) -> Int {
        if quietTicks < 4 { return 1 }
        if quietTicks < 20 { return 2 }
        if quietTicks < 40 { return 4 }
        if quietTicks < 90 { return 8 }
        return 15
    }

    package static func scanLadderStep(current: Int, quietTick: Bool) -> (ticks: Int, runsScan: Bool) {
        let ticks = quietTick ? current + 1 : 0
        let stride = scanStride(quietTicks: ticks)
        // Align the 15-tick (30 s) rung to the last 8-tick scan at tick 88 so the transition
        // from 16 s to 30 s never fires a 4-second aliased scan at tick 90.
        let runsScan = ticks >= 90 ? (ticks - 88) % stride == 0 : ticks % stride == 0
        return (ticks, runsScan)
    }

    package static func scanTickIsQuiet(
        scanReportedChange: Bool,
        repairAttention: Bool,
        driftForced: Bool,
        externalActivity: Bool,
        spaceSwitchPending: Bool,
        displaySuspended: Bool
    ) -> Bool {
        if scanReportedChange || repairAttention || driftForced { return false }
        if externalActivity { return false }
        if spaceSwitchPending || displaySuspended { return false }
        return true
    }

    package static func externalActivityIsFresh(_ notedAt: CFAbsoluteTime?, now: CFAbsoluteTime) -> Bool {
        guard let notedAt else { return false }
        return now - notedAt < 3.0
    }

    package static func shouldScan(runsScan: Bool, sessionSuspended: Bool) -> Bool {
        runsScan && !sessionSuspended
    }

    package static func shouldObserveTopologyOnReconcileTick(
        runsScan: Bool,
        quiet: Bool,
        quietTicks: Int,
        spaceSwitchPending: Bool,
        displaySuspended: Bool
    ) -> Bool {
        runsScan || !quiet || quietTicks < 4 || spaceSwitchPending || displaySuspended
    }

    package func reconcileScanTick(observedTopology: Bool = false) {
        defer { commit(at: .event) }
        let now = clock()
        let extFresh = Engine.externalActivityIsFresh(lastExternalActivityAt, now: now)
        let spacePending = pendingSpaceSnapshot != nil || spaceChangeConfirmTimer?.isValid == true
        let displaySuspended = !suspendedDisplays.isEmpty
        let quiet = Engine.scanTickIsQuiet(
            scanReportedChange: catalog.lastScanReportedChange,
            repairAttention: repairAttentionRequired,
            driftForced: benchForceDrift,
            externalActivity: extFresh,
            spaceSwitchPending: spacePending,
            displaySuspended: displaySuspended
        )
        if !quiet && reconcileQuietTicks >= 10 {
            Trace.log(
                "scan ladder reset ticks=\(reconcileQuietTicks)"
                    + " change=\(catalog.lastScanReportedChange) repair=\(repairAttentionRequired)"
                    + " ext=\(extFresh) space=\(spacePending) suspended=\(displaySuspended)"
            )
        }
        let step = Engine.scanLadderStep(current: reconcileQuietTicks, quietTick: quiet)
        reconcileQuietTicks = step.ticks
        var topologyFresh = observedTopology
        if spaceTrackingStarted, !topologyFresh, !sessionSuspended,
            Engine.shouldObserveTopologyOnReconcileTick(
                runsScan: step.runsScan,
                quiet: quiet,
                quietTicks: step.ticks,
                spaceSwitchPending: spacePending,
                displaySuspended: displaySuspended
            )
        {
            observeSpaceTopology()
            topologyFresh = true
        }
        guard Engine.shouldScan(runsScan: step.runsScan, sessionSuspended: sessionSuspended) else {
            region.settle(now: clock(), changed: false, locations: nil)
            applier.sweepExpired()
            if lastPersistedFingerprint != currentPersistFingerprint() {
                persistState()
            }
            return
        }
        // A window list query waits for the daemon's pending transactions to
        // commit, and while a glide moves the ring that wait can reach half a
        // second; the next tick scans instead.
        guard !slideInFlight else { return }
        fullReconcileAsync(topologyFresh: topologyFresh)
    }

    func fullReconcileAsync(topologyFresh: Bool = false) {
        guard reconcile.request(topologyFresh: topologyFresh) else { return }
        catalog.refreshAsync { [weak self] applied in
            guard let self else { return }
            let outcome = self.reconcile.scanDidFinish(applied: applied)
            if outcome.body, !Engine.shouldDeferReconcile(
                lastInputActivityAt: self.lastInputActivityAt,
                pendingFrameWrites: self.applier.hasPendingWork
                    || self.displayWork.values.contains { $0.pan.pending }
                    || self.changes.hasActiveDrags
            ), !self.slideInFlight {
                self.fullReconcileBody(topologyFresh: outcome.topologyFresh)
            }
            if outcome.again { self.fullReconcileAsync() }
        }
    }

    package func restampDisplaySpaces(
        sessionUnavailable: Bool? = nil,
        locations: WindowLocations? = nil
    ) {
        let sessionUnavailable = sessionUnavailable ?? platform.sessionIsBlind
        guard !spaceOfDisplay.isEmpty, !sessionUnavailable else { return }
        let hasHibernated = !hibernatedWindowIDs.isEmpty
        let hasSuspended = !suspendedDisplays.isEmpty
        let monitors = store.monitors
        var healed = 0
        for (id, record) in catalog.records {
            guard !record.offScreen else { continue }
            if let owner = locations?[id], spaceOfDisplay[owner.monitor] == record.spaceID {
                continue
            }
            guard !(hasHibernated && hibernatedWindowIDs.contains(id)),
                !parker.isParked(record.frame, monitors: monitors),
                !isOverlayRetreatActive(for: id, locations: locations)
            else { continue }
            if locations == nil,
                let owner = assignment(of: id, in: nil),
                spaceOfDisplay[owner.monitor] == record.spaceID { continue }
            let center = Point(
                x: record.frame.x + record.frame.width / 2,
                y: record.frame.y + record.frame.height / 2
            )
            guard let monitor = store.monitor(at: center, inFrame: true),
                !(hasSuspended && suspendedDisplays.contains(monitor.id)),
                let displaySpace = spaceOfDisplay[monitor.id],
                displaySpace != record.spaceID
            else { continue }
            record.spaceID = displaySpace
            healed += 1
        }
        if healed > 0 {
            spaceLog("restamp healed \(healed) tag(s) to their display's space")
        }
    }

    private func restampDisplaySpacesFast(
        sessionUnavailable: Bool,
        locations: FlatWindowMap<(monitor: MonitorId, index: Int)>
    ) {
        guard !spaceOfDisplay.isEmpty, !sessionUnavailable else { return }
        let hasHibernated = !hibernatedWindowIDs.isEmpty
        let hasSuspended = !suspendedDisplays.isEmpty
        let monitors = store.monitors
        let spaces = spaceOfDisplay
        var healed = 0
        catalog.fastRecords.forEach { id, record in
            guard !record.offScreen else { return }
            if let owner = locations[id], spaces[owner.monitor] == record.spaceID {
                return
            }
            guard !(hasHibernated && hibernatedWindowIDs.contains(id)),
                !parker.isParked(record.frame, monitors: monitors),
                !isOverlayRetreatActive(for: id, locations: nil)
            else { return }
            let center = Point(
                x: record.frame.x + record.frame.width / 2,
                y: record.frame.y + record.frame.height / 2
            )
            guard let monitor = store.monitor(at: center, inFrame: true),
                !(hasSuspended && suspendedDisplays.contains(monitor.id)),
                let displaySpace = spaces[monitor.id],
                displaySpace != record.spaceID
            else { return }
            record.spaceID = displaySpace
            healed += 1
        }
        if healed > 0 {
            spaceLog("restamp healed \(healed) tag(s) to their display's space")
        }
    }

    private func fullReconcileBody(topologyFresh: Bool = false) {
        let t0 = CFAbsoluteTimeGetCurrent()
        defer { commit(at: .event) }
        let sessionUnavailable = platform.sessionIsBlind
        if !catalog.discoveredIDs.isEmpty { mayHaveUnownedSystemPrompt = true }
        if spaceTrackingStarted, !topologyFresh { observeSpaceTopology() }
        let tSpace = CFAbsoluteTimeGetCurrent()
        let rehostedDisplays = graftRelocatedDetachedContexts(
            focusedWindowID: focusedWindowID, sessionUnavailable: sessionUnavailable)
        var touchedMonitors = rehostedDisplays
        touchedMonitors.formUnion(reclaimVisibleSpaceContexts())
        let fastLocations = fastLocationsScratch
        fillFastPlacementSnapshot(into: fastLocations)
        restampDisplaySpacesFast(sessionUnavailable: sessionUnavailable, locations: fastLocations)
        let tPreObserve = CFAbsoluteTimeGetCurrent()
        if lastObservedCatalogVersion != catalog.membershipVersion
            || ports.watch.needsObservationSweep(at: tPreObserve)
        {
            observeKnownApps()
            lastObservedCatalogVersion = catalog.membershipVersion
        }
        let tObserve = CFAbsoluteTimeGetCurrent()

        let monitors = store.monitors
        catalog.fastRecords.forEach { _, record in
            if Engine.fullscreenFlagDisagrees(
                flagged: record.isNativeFullscreen,
                composited: !record.offScreen,
                frame: record.frame,
                monitors: monitors
            ) {
                probeNativeFullscreen(id: record.windowID, fromBackstop: true)
            }
        }

        if !deferred.tilingModeRestores.isEmpty {
            var applied: [WindowId] = []
            for (id, mode) in deferred.tilingModeRestores {
                guard let record = catalog.fastRecords[id] else { continue }
                if mode == .writeFailureFloating, record.isFixedSize, record.classification == .tiled,
                    let location = fastLocations[id],
                    let workspace = workspaceContext(monitorID: location.monitor, index: location.index)?.workspace,
                    workspace.grid.isOn, workspace.floating.removeValue(forKey: id) != nil
                {
                    record.tilingMode = .tiled
                    Model.insert(&workspace.state, id, policy: modelPolicy(on: location.monitor))
                    touchedMonitors.insert(location.monitor)
                } else {
                    record.tilingMode = mode
                }
                applied.append(id)
            }
            for id in applied { deferred.tilingModeRestores[id] = nil }
        }
        if !deferred.floatingRestores.isEmpty {
            deferred.floatingRestores = deferred.floatingRestores.filter { catalog.fastRecords[$0.key] == nil }
        }

        if !region.isRegionVacant {
            settleUsesFreshCatalogScan = catalog.windowServerIDs != nil
            region.settle(now: clock(), changed: true, locations: fastLocations.toDictionary())
            settleUsesFreshCatalogScan = false
        }
        let tRegion = CFAbsoluteTimeGetCurrent()

        raiseReservedRegionAboveSolitaryPin()

        let listedIDs = catalog.windowServerIDs
        let fastRecords = catalog.fastRecords
        func isKnown(_ id: WindowId) -> Bool {
            fastRecords[id] != nil || (listedIDs?.contains(id) == true)
        }
        var driftDetected = false
        let scanQuiet = !benchForceDrift
            && !catalog.lastScanReportedChange && !repairAttentionRequired

        let removalCheck = removalsAllowedFast(
            locations: fastLocations, sessionUnavailable: sessionUnavailable, isKnown: isKnown)
        var gone = Set<WindowId>()
        if removalCheck.allowed {
            if removalCheck.hasMissing || !catalog.recycledIDs.isEmpty {
                let hasSuspended = !suspendedDisplays.isEmpty
                fastLocations.forEach { id, location in
                    if (!hasSuspended || !suspendedDisplays.contains(location.monitor))
                        && (catalog.isRecycled(id) || (!isKnown(id) && platform.windowServerInfo(id, caller: #function) == nil))
                    {
                        gone.insert(id)
                        touchedMonitors.insert(location.monitor)
                    }
                }
            }
            if !sessionUnavailable, !hibernatedWindowIDs.isEmpty {
                for id in hibernatedWindowIDs
                where catalog.isRecycled(id) || catalog.removedIDs.contains(id)
                {
                    gone.insert(id)
                }
            }
            if !deferred.regionHolds.isEmpty {
                for id in deferred.regionHolds where !isKnown(id) || catalog.isRecycled(id) {
                    gone.insert(id)
                }
            }
            if !deferred.adoptions.isEmpty {
                for id in deferred.adoptions where !isKnown(id) || catalog.isRecycled(id) {
                    gone.insert(id)
                }
            }
        } else if !sessionUnavailable, listedIDs != nil {
            // The catalog resets its streak when it confirms a mass disappearance.
            for id in catalog.removedIDs where !isKnown(id) {
                guard let location = fastLocations[id], location.index >= 0,
                    !suspendedDisplays.contains(location.monitor) else { continue }
                gone.insert(id)
                touchedMonitors.insert(location.monitor)
            }
        }
        // A confirmed death can precede placement. Release the watch without tearing down a transferred pin.
        for id in catalog.removedIDs where !gone.contains(id) && !isKnown(id) && fastLocations[id] == nil {
            ports.watch.forget(window: id)
        }
        for id in gone {
            forgetWindow(id)
            if focusedWindowID == id { focusedWindowID = nil }
        }

        pruneForeignWindowsFast(locations: fastLocations)

        touchedMonitors.formUnion(recoverUnassignedWindowsFast(locations: fastLocations))

        for monitorID in touchedMonitors {
            pruneEmptyInactiveWorkspaces(on: monitorID)
        }

        for monitor in store.monitors where !suspendedDisplays.contains(monitor.id) {
            repairInactiveParking(on: monitor, sessionUnavailable: sessionUnavailable)
            let index = store.activeWorkspaceIndex(for: monitor.id)
            guard store.workspaces(for: monitor.id).indices.contains(index) else { continue }
            let touched = touchedMonitors.contains(monitor.id)
            let drift = !touched && hasVisibleDrift(monitor: monitor, workspaceIndex: index)
            driftDetected = driftDetected || drift
            if touched || drift {
                Trace.log("reconcile relayout monitor=\(monitor.id) touched=\(touched) drift=\(drift)")
                relayout(monitor: monitor, animated: false)
            }
        }

        if !scanQuiet, !driftDetected { repairAttentionRequired = false }

        adoptFrontmostFocus()
        refreshCaptureWanted()
        applier.sweepExpired()
        persistState(sessionUnavailable: sessionUnavailable)
        let tEnd = CFAbsoluteTimeGetCurrent()
        if tEnd - t0 > 0.008 {
            Trace.log(
                "reconcile slow total=\(Trace.ms(t0, tEnd))"
                    + " space=\(Trace.ms(t0, tSpace))"
                    + " ctx=\(Trace.ms(tSpace, tPreObserve))"
                    + " observe=\(Trace.ms(tPreObserve, tObserve))"
                    + " region=\(Trace.ms(tObserve, tRegion))"
                    + " tail=\(Trace.ms(tRegion, tEnd))"
            )
        }
    }

    package func anchorFloatingWindow(_ record: WindowRecord, locations: WindowLocations? = nil) {
        guard record.isFloating, assignment(of: record.windowID, in: locations) == nil,
            !isOwned(record.windowID),
            layoutExtension?.expectsNewcomer(record) != true,
            !regionHolds(record.windowID),
            let target = admissionTarget(for: record, locations: locations)
        else { return }
        stampAdmission(record, target: target)
        target.workspace.floating[record.windowID] = record.frame
    }

    package func observeKnownApps() {
        let count = catalog.records.count
        guard count > 0 else { return }
        var firstPid: pid_t = 0
        var singlePid = true
        observeSinglePidScratch.removeAll(keepingCapacity: true)
        if observeSinglePidScratch.capacity < count {
            observeSinglePidScratch.reserveCapacity(count)
        }
        for record in catalog.records.values {
            let pid = record.pid
            if singlePid {
                if firstPid == 0 {
                    firstPid = pid
                    observeSinglePidScratch.append(record.windowID)
                } else if pid == firstPid {
                    observeSinglePidScratch.append(record.windowID)
                } else {
                    singlePid = false
                    if !observeAppsScratch.isEmpty {
                        for idx in observeAppsScratch.indices {
                            observeAppsScratch.values[idx].removeAll(keepingCapacity: true)
                        }
                    }
                    observeAppsScratch[firstPid] = observeSinglePidScratch
                    observeAppsScratch[pid, default: []].append(record.windowID)
                }
            } else {
                observeAppsScratch[pid, default: []].append(record.windowID)
            }
        }
        if singlePid {
            ports.watch.observeApplication(firstPid, windowIDs: observeSinglePidScratch)
            return
        }
        var deadPIDs: [pid_t] = []
        for (pid, ids) in observeAppsScratch {
            if ids.isEmpty {
                deadPIDs.append(pid)
            } else {
                ports.watch.observeApplication(pid, windowIDs: ids)
            }
        }
        for pid in deadPIDs { observeAppsScratch[pid] = nil }
    }

    /// A created window needs its own application's notifications; the others are asked for at
    /// the next reconcile. (Dec 18: a creation asked for every application.)
    func observeApp(of record: WindowRecord) {
        ports.watch.observeApplication(record.pid, windowIDs: [record.windowID])
    }

    /// What the kernel wants pictures of: the windows, the order their cards start in and each
    /// window's own size.
    package struct PictureDemand {
        package var wanted: Set<WindowId>
        package var ordered: [WindowId]
        package var natives: [WindowId: PictureSize]
    }

    /// The demand, read from the store and the catalog.
    func pictureDemand() -> PictureDemand {
        var wanted = Set<WindowId>()
        var ordered: [WindowId] = []
        let monitors: [MonitorInfo]
        if let presented = overviewOpenMonitorID,
            let index = store.monitors.firstIndex(where: { $0.id == presented }), index > 0
        {
            var reordered = store.monitors
            let primary = reordered.remove(at: index)
            reordered.insert(primary, at: 0)
            monitors = reordered
        } else {
            monitors = store.monitors
        }
        for monitor in monitors {
            let activeIndex = store.activeWorkspaceIndex(for: monitor.id)
            for (index, workspace) in store.workspaces(for: monitor.id).enumerated() {
                let ids = workspace.state.columns.flatMap { $0 }
                wanted.formUnion(ids)
                if index == activeIndex { ordered.append(contentsOf: ids) }
            }
        }
        wanted.formUnion(floatingPlacements().keys)
        var natives: [WindowId: PictureSize] = [:]
        natives.reserveCapacity(wanted.count)
        let fastRecords = catalog.fastRecords
        let applied = appliedBoxes
        for id in wanted {
            if let record = fastRecords[id] {
                let targetFrame = applied[id] ?? record.frame
                natives[id] = PictureSize(
                    width: Int(targetFrame.width.rounded()),
                    height: Int(targetFrame.height.rounded())
                )
            }
        }
        return PictureDemand(wanted: wanted, ordered: ordered, natives: natives)
    }

    /// Sends the kernel's whole want of the pictures in one value and keeps it: the windows the
    /// kernel wants are the last want's. The open's want carries the cards, so the machine never
    /// waits for an order the kernel forgot to send.
    func askPictures(_ demand: PictureDemand, slots: [WindowId: PictureSize], stage: PictureStage? = nil) {
        wantedPictures = demand.wanted
        pictures.want(pictureWant(demand, slots: slots, stage: stage))
    }

    /// A relayout while the overview presents asks again; a closed overview asks nothing.
    func refreshCaptureWanted() {
        guard overlay?.isOpen == true else { return }
        askPictures(pictureDemand(), slots: captureSlots())
    }

    func pictureWant(_ demand: PictureDemand, slots: [WindowId: PictureSize], stage: PictureStage? = nil) -> PictureWant {
        var cards: [WindowId: PictureCard] = [:]
        cards.reserveCapacity(demand.wanted.count)
        for id in demand.wanted {
            cards[id] = PictureCard(slot: slots[id], native: demand.natives[id])
        }
        let batch: PictureBatchCapture?
        if case .open = stage {
            batch = activeBatchCapture(wanted: demand.wanted)
        } else {
            batch = nil
        }
        return PictureWant(
            cards: cards, order: demand.ordered, frameIntervalMs: config.captureFrameIntervalMs,
            stage: stage, batchCapture: batch
        )
    }

    /// Computes a single-IPC screen capture rect and per-window crop frames for non-overlapping
    /// visible tiled windows on the presented monitor when no floaters or overlays can occlude them.
    private func activeBatchCapture(wanted: Set<WindowId>) -> PictureBatchCapture? {
        guard let monitorID = overviewOpenMonitorID,
            let monitor = store.monitor(with: monitorID),
            !slideInFlight(on: monitorID),
            pinnedPlacements.values.allSatisfy({ $0.monitor != monitorID }),
            region.isRegionVacant
        else { return nil }
        let activeIndex = store.activeWorkspaceIndex(for: monitorID)
        guard let workspace = workspaceContext(monitorID: monitorID, index: activeIndex)?.workspace,
            workspace.grid.isOn,
            workspace.floating.isEmpty,
            !workspace.overlayRetreat,
            layoutPin(monitor: monitorID, workspaceIndex: activeIndex) == nil
        else { return nil }
        let resolved = resolveTargets(monitor: monitor, workspaceIndex: activeIndex)
        let screen = monitor.frame
        var windows: [WindowId: Box] = [:]
        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity
        for (id, box) in resolved.boxes where wanted.contains(id) && !resolved.parked.contains(id) {
            guard let record = catalog.records[id], !record.offScreen,
                box.width >= 2, box.height >= 2,
                box.x >= screen.x - 1, box.y >= screen.y - 1,
                box.x + box.width <= screen.x + screen.width + 1,
                box.y + box.height <= screen.y + screen.height + 1
            else { continue }
            let actual = record.frame
            guard abs(actual.x - box.x) <= 2, abs(actual.y - box.y) <= 2,
                abs(actual.width - box.width) <= 2, abs(actual.height - box.height) <= 2
            else { continue }
            windows[id] = actual
            minX = min(minX, actual.x)
            minY = min(minY, actual.y)
            maxX = max(maxX, actual.x + actual.width)
            maxY = max(maxY, actual.y + actual.height)
        }
        guard windows.count >= 2, maxX > minX, maxY > minY else { return nil }
        let rect = Box(
            x: max(screen.x, minX.rounded(.down)),
            y: max(screen.y, minY.rounded(.down)),
            width: min(screen.x + screen.width, maxX.rounded(.up)) - max(screen.x, minX.rounded(.down)),
            height: min(screen.y + screen.height, maxY.rounded(.up)) - max(screen.y, minY.rounded(.down))
        )
        guard rect.width >= 2, rect.height >= 2 else { return nil }
        return PictureBatchCapture(captureRect: rect, windows: windows)
    }

    /// The pictures the transition extension already holds of `wanted`: what their cards start from.
    /// The size a seed is asked at: the frame last written, or the one the window was seen at.
    /// A snapshot of another size is the window at an old shape.
    package func pictureSeeds(for wanted: Set<WindowId>) -> [WindowId: CGImage] {
        var seeds: [WindowId: CGImage] = [:]
        guard let transitions = transitionExtension else { return seeds }
        for id in wanted {
            let frame = lastApplied[id] ?? catalog.records[id]?.frame
            guard let frame,
                let image = transitions.snapshot(of: id, size: (frame.width, frame.height))
            else { continue }
            seeds[id] = image
        }
        return seeds
    }

    func closePictures() {
        askPictures(PictureDemand(wanted: [], ordered: [], natives: [:]), slots: [:], stage: .closed)
    }

    /// The pixel box of every card the overview draws, by window; empty where it draws none.
    func captureSlots() -> [WindowId: PictureSize] {
        var sizes: [WindowId: PictureSize] = [:]
        sizes.reserveCapacity(wantedPictures.count)
        let presented = overviewOpenMonitorID
        let presentedMonitor = presented.flatMap { store.monitor(with: $0) }
        let sidebar = presentedMonitor.map { monitor in
            OverviewModel.sidebarLayout(
                panelWidth: monitor.frame.width,
                panelHeight: monitor.frame.height,
                sidebarFraction: OverviewModel.defaultSidebarFraction,
                presented: monitor.id,
                monitors: store.monitors
            )
        }
        for monitor in store.monitors {
            guard let snapshot = overviewWorkspaces(monitorID: monitor.id) else { continue }
            let presenting = monitor.id == presented
            let outputWidth = presenting
                ? (sidebar?.main.width ?? monitor.frame.width)
                : monitor.frame.width
            let drawnScale = presenting
                ? 1.0
                : (sidebar?.slices.first { $0.monitor.id == monitor.id }?.scale ?? 1.0)
            // Every card—including sidebar slices of other monitors—draws into the presented
            // monitor's overlay panel, so its backing pixels follow the presented panel's scale.
            let backingScale = presentedMonitor?.backingScale ?? monitor.backingScale
            let area = tilingArea(for: monitor)
            let contentBounds = snapshot.workspaces.map { workspace in
                Box(x: 0, y: 0, width: workspace.contentWidth, height: area.height)
            }
            let plan = OverviewModel.planContent(
                outputWidth,
                monitor.frame.height,
                contentBounds,
                0,
                config.overviewMaximumScale
            )
            let scale = plan.scale * drawnScale * backingScale
            guard scale > 0 else { continue }
            for workspace in snapshot.workspaces {
                for (id, box) in workspace.tiledBoxes {
                    sizes[id] = Engine.captureSlotPixels(for: box, scale: scale)
                }
                for (id, box) in workspace.floatingBoxes {
                    sizes[id] = Engine.captureSlotPixels(for: box, scale: scale)
                }
            }
        }
        return sizes
    }
}

struct ReconcileCoalescer {
    private var scanning = false
    private var followUp = false
    private var topologyFresh = false

    mutating func request(topologyFresh: Bool) -> Bool {
        self.topologyFresh = self.topologyFresh || topologyFresh
        guard !scanning else {
            followUp = true
            return false
        }
        scanning = true
        return true
    }

    mutating func scanDidFinish(applied: Bool) -> (body: Bool, topologyFresh: Bool, again: Bool) {
        scanning = false
        let again = followUp || !applied
        followUp = false
        let body = !again
        let fresh = topologyFresh
        if body { topologyFresh = false }
        return (body, fresh, again)
    }
}

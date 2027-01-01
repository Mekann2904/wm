import Foundation
import WmCore

extension Engine {
    package enum PanSettle {
        static let isolatedInterval: CFTimeInterval = 0.15
        package static let trailingDelay = InteractionLatencyPolicy.panTrailingDelay
        package static let maxBurstProgress = InteractionLatencyPolicy.panProgressInterval
        static let crossGestureGap: CFTimeInterval = 0.35
    }
}

extension Engine {
    package static func workspaceSlideOffset(workAreaHeight: Double) -> Double {
        max(workAreaHeight, 0)
    }

    package static func workspaceSlideOffsets(
        forward: Bool,
        workAreaHeight: Double
    ) -> (incoming: Double, outgoing: Double) {
        let slide = workspaceSlideOffset(workAreaHeight: workAreaHeight)
        return forward ? (slide, -slide) : (-slide, slide)
    }

    @discardableResult
    package func crossWorkspace(monitorID: MonitorId, direction: Int, wheelGap: CFTimeInterval? = nil) -> Bool {
        let now = clock()
        if let previous = lastCrossWorkspaceAt[monitorID], now - previous < 0.1 {
            return false
        }
        if let wheelGap {
            guard wheelGap >= PanSettle.crossGestureGap else { return false }
            guard !hasActiveTransition(on: monitorID) else { return false }
        }
        guard let adjacent = store.adjacentWorkspace(for: monitorID, direction: direction) else {
            return false
        }
        guard switchWorkspace(monitorID: monitorID, toIndex: adjacent).didApply else { return false }
        lastCrossWorkspaceAt[monitorID] = now
        return true
    }

    private func resolveWorkspace(
        target: WorkspaceTarget,
        monitorID: MonitorId,
        currentWorkspaceID: Int
    ) -> Workspace? {
        let wanted: Int
        switch target {
        case .next:
            guard currentWorkspaceID < Int.max else { return nil }
            wanted = store.adjacentWorkspaceID(beyond: currentWorkspaceID, direction: 1, for: monitorID)
                ?? currentWorkspaceID + 1
        case .previous:
            wanted = store.adjacentWorkspaceID(beyond: currentWorkspaceID, direction: -1, for: monitorID)
                ?? currentWorkspaceID - 1
        case .id(let id):
            wanted = id
        }
        if relativeMoveWouldCreateBeyondEmptyDoor(
            target: target,
            monitorID: monitorID,
            currentWorkspaceID: currentWorkspaceID,
            wanted: wanted
        ) {
            return nil
        }
        return store.ensureWorkspace(id: wanted, for: monitorID)
    }

    private func relativeMoveWouldCreateBeyondEmptyDoor(
        target: WorkspaceTarget,
        monitorID: MonitorId,
        currentWorkspaceID: Int,
        wanted: Int
    ) -> Bool {
        switch target {
        case .next, .previous:
            break
        case .id:
            return false
        }
        guard store.index(ofWorkspace: wanted, for: monitorID) == nil else { return false }
        let list = store.workspaces(for: monitorID)
        guard let sourceIndex = store.index(ofWorkspace: currentWorkspaceID, for: monitorID),
            list.indices.contains(sourceIndex)
        else { return false }
        let source = list[sourceIndex]
        guard source.state.columns.isEmpty, source.floating.isEmpty else { return false }
        if case .next = target {
            return sourceIndex == list.count - 1
        }
        return sourceIndex == 0
    }

    @discardableResult
    public func switchWorkspace(monitorID: MonitorId, toIndex: Int, forceInstant: Bool = false) -> MutationOutcome {
        validateTopologyBeforeMutation()
        guard !suspendedDisplays.contains(monitorID) else { return commit(.refusedSuspended(monitorID)) }
        guard let context = workspaceContext(monitorID: monitorID, index: toIndex),
            toIndex != store.activeWorkspaceIndex(for: monitorID)
        else { return commit(.unchanged) }
        if store.activeWorkspace(for: monitorID)?.overlayRetreat == true {
            layoutExtension?.overlayDismissed()
            store.activeWorkspace(for: monitorID)?.overlayRetreat = false
        }
        transitionExtension?.landCover(on: monitorID)
        let panState = work(on: monitorID).pan
        if panState.pending { flushPanSettle(on: monitorID) }
        noteInput(on: monitorID)
        let focusRequest = issueFocusRequest()
        guard let selection = store.selectWorkspace(id: context.workspace.id, for: monitorID) else {
            return commit(.unchanged)
        }
        changes.cancelFrameReads(on: monitorID)
        let monitor = context.monitor
        let previousIndex = selection.previous
        let targetIndex = selection.next

        guard let transitions = transitionExtension, !transitions.slidesInstant, !forceInstant else {
            park(monitorID: monitorID, workspaceIndex: previousIndex)
            _ = publishBoxes(monitor: monitor, animated: false)
            pruneEmptyInactiveWorkspaces(on: monitorID)
            askOverlay { $0.workspaceChanged(monitorID: monitorID) }
            focusSwitchedWorkspaceAnchor(monitorID: monitorID)
            return commit(.applied)
        }

        transitions.finishGlides(on: monitorID)

        let outgoing = resolveTargetBoxes(monitor: monitor, workspaceIndex: previousIndex)
        let incoming = resolveTargetBoxes(monitor: monitor, workspaceIndex: targetIndex)

        let forward = targetIndex > previousIndex
        let incomingWorkspace = store.workspaces(for: monitorID)[targetIndex]
        let outgoingWorkspace = store.workspaces(for: monitorID)[previousIndex]
        if store.workspaces(for: monitorID).indices.contains(previousIndex) {
            deferred.parks.append((monitorID, store.workspaces(for: monitorID)[previousIndex].id))
        }
        if config.workspaceSwitch == .drain {
            return drainSwitch(
                monitor: monitor, transitions: transitions, incoming: incoming, outgoing: outgoing,
                floating: (incomingWorkspace.floating, outgoingWorkspace.floating),
                workspace: incomingWorkspace, focusRequest: focusRequest
            )
        }
        let offsets = Engine.workspaceSlideOffsets(
            forward: forward,
            workAreaHeight: monitor.workArea.height
        )
        let incomingOffset = offsets.incoming
        let outgoingOffset = offsets.outgoing

        // The cover stacks its pictures in this order, and the last picture is the front one:
        // the leaving tiles, the arriving tiles over them, the leaving floats and the arriving
        // floats over them. Each group is ordered by window, since a switch that stacked the same
        // windows differently each time flickered.
        var entries: [TransitionEntry] = []
        for (id, box) in outgoing.sorted(by: { $0.key < $1.key }) {
            guard let record = catalog.fastRecords[id] else { continue }
            let from = appliedBoxes[id] ?? record.frame
            entries.append(
                TransitionEntry(
                    id: id,
                    from: from,
                    to: Box(
                        x: box.x, y: box.y + outgoingOffset,
                        width: box.width, height: box.height
                    )
                )
            )
        }
        for (id, box) in incoming.sorted(by: { $0.key < $1.key }) {
            guard let record = catalog.fastRecords[id] else { continue }
            let staged = appliedBoxes[id] ?? record.frame
            entries.append(
                TransitionEntry(
                    id: id,
                    from: Box(
                        x: box.x, y: box.y + incomingOffset,
                        width: staged.width, height: staged.height
                    ),
                    to: box
                )
            )
        }
        for (id, _) in outgoingWorkspace.floating.sorted(by: { $0.key < $1.key }) where outgoing[id] == nil {
            guard let record = catalog.fastRecords[id] else { continue }
            let from = appliedBoxes[id] ?? record.frame
            entries.append(
                TransitionEntry(id: id, from: from, to: parkFrame(for: record, monitor: monitor))
            )
        }
        for (id, saved) in incomingWorkspace.floating.sorted(by: { $0.key < $1.key }) where incoming[id] == nil {
            guard let record = catalog.fastRecords[id] else { continue }
            let frame = floatLanding(saved, of: incomingWorkspace, on: monitor)
            let parked = appliedBoxes[id] ?? record.frame
            entries.append(TransitionEntry(id: id, from: parked, to: frame))
        }

        askOverlay { $0.workspaceChanged(monitorID: monitorID) }
        if !entries.isEmpty {
            var realIncoming = incoming
            for (id, saved) in incomingWorkspace.floating where realIncoming[id] == nil {
                realIncoming[id] = floatLanding(saved, of: incomingWorkspace, on: monitor)
            }
            let writeRealFrames = { [weak self] in
                guard let self else { return }
                for (id, frame) in realIncoming { self.applyFrame(id, frame, on: monitorID) }
                self.parkPending(on: monitorID)
            }
            let operation = beginTransition(kind: .cover, on: monitorID) { [weak self] termination in
                guard let self else { return }
                if termination == .expired { writeRealFrames() }
                self.coverEnded(focusMonitor: monitorID, focusRequest: focusRequest)
            }
            if transitions.cover(
                monitor: monitor,
                viewport: region.cover(of: monitor.workArea, on: monitor) ?? monitor.workArea,
                entries: entries,
                operation: operation,
                reveal: {
                    guard operation.isLive else { return }
                    writeRealFrames()
                },
                settled: { [weak self] in self?.transitionSettled(operation, cancelled: false) }
            ) {
                deferred.prunes.insert(monitorID)
                notePublishedBoxes(incoming, for: monitor)
                return commit(.applied)
            }
            transitionRevoked(operation, .cancelled)
        }
        let landing: (() -> Void)? = forward || entries.isEmpty ? nil : { [weak self] in
            guard let self, self.mayLandPublicationFocus(on: monitorID, request: focusRequest) else { return }
            self.focusSwitchedWorkspaceAnchor(monitorID: monitorID)
        }
        let operation = beginTransition(kind: .slide, on: monitorID) { [weak self] _ in
            self?.settleAfterPublication(on: monitorID)
            landing?()
        }
        transitions.slide(entries, operation: operation) { [weak self] cancelled in
            self?.transitionSettled(operation, cancelled: cancelled)
        }
        if entries.isEmpty {
            parkPending(on: monitorID)
            pruneEmptyInactiveWorkspaces(on: monitorID)
            if !forward {
                focusSwitchedWorkspaceAnchor(monitorID: monitorID)
            }
            fullReconcileAsync()
        } else {
            deferred.prunes.insert(monitorID)
        }
        notePublishedBoxes(incoming, for: monitor)
        if forward {
            focusSwitchedWorkspaceAnchor(monitorID: monitorID)
        }
        return commit(.applied)
    }

    func drainSwitch(
        monitor: MonitorInfo,
        transitions: TransitionExtension,
        incoming: [WindowId: Box],
        outgoing: [WindowId: Box],
        floating: (incoming: [WindowId: Box], outgoing: [WindowId: Box]),
        workspace: Workspace,
        focusRequest: FocusRequest?
    ) -> MutationOutcome {
        let monitorID = monitor.id
        askOverlay { $0.workspaceChanged(monitorID: monitorID) }
        var targets = incoming
        var snap = Set(incoming.keys)
        for (id, saved) in floating.incoming where targets[id] == nil && catalog.records[id] != nil {
            targets[id] = floatLanding(saved, of: workspace, on: monitor)
            snap.insert(id)
        }
        for id in Set(outgoing.keys).union(floating.outgoing.keys) {
            guard let record = catalog.records[id] else { continue }
            targets[id] = parkFrame(for: record, monitor: monitor)
        }
        let operation = beginTransition(kind: .glide, on: monitorID) { [weak self] _ in
            guard let self else { return }
            self.settleAfterPublication(on: monitorID)
            if self.mayLandPublicationFocus(on: monitorID, request: focusRequest) {
                self.focusSwitchedWorkspaceAnchor(monitorID: monitorID)
            }
        }
        transitions.publish(
            TransitionPublication(
                operation: operation,
                monitor: monitor,
                targets: targets,
                snap: snap,
                direction: 1,
                area: tilingArea(for: monitor),
                dockOnRight: region.regionReservation.map {
                    $0.monitor == monitor.id && $0.reserves
                } ?? false,
                settled: { [weak self] cancelled in
                    self?.transitionSettled(operation, cancelled: cancelled)
                }
            )
        )
        deferred.prunes.insert(monitorID)
        notePublishedBoxes(incoming, for: monitor)
        return commit(.applied)
    }

    func focusSwitchedWorkspaceAnchor(monitorID: MonitorId) {
        focusWorkspaceAnchor(
            monitorID: monitorID,
            workspaceIndex: store.activeWorkspaceIndex(for: monitorID)
        )
    }

    package func focusWorkspaceAnchor(monitorID: MonitorId, workspaceIndex: Int) {
        guard let context = workspaceContext(monitorID: monitorID, index: workspaceIndex) else { return }
        let anchor = layoutOverridePin(in: context)?.pin.window
            ?? context.workspace.state.focused
            ?? context.workspace.state.displayedPage?.anchorWindow
            ?? visibleAnchor(monitor: context.monitor, workspace: context.workspace)
        guard let anchor else {
            releaseParkedFocus(on: monitorID, workspaceIndex: workspaceIndex)
            return
        }
        _ = requestFocus(anchor)
    }

    private func releaseParkedFocus(on monitorID: MonitorId, workspaceIndex: Int) {
        guard store.activeWorkspaceIndex(for: monitorID) == workspaceIndex,
            let focused = focusedWindowID,
            assignment(of: focused)?.monitor == monitorID,
            !focusReportIsVisible(focused)
        else { return }
        focusArbiter.discardIntent(on: monitorID)
        focusedWindowID = nil
    }

    private func visibleAnchor(monitor: MonitorInfo, workspace: Workspace) -> WindowId? {
        let geometry = layoutGeometry(workspace.state, monitor: monitor)
        let area = tilingArea(for: monitor)
        let floats = workspace.grid.isOn
            ? []
            : workspace.floating.keys.sorted().map { id -> (id: WindowId, frame: Box, pinned: Bool) in
                let frame = workspace.floating[id] ?? Box()
                return (id, Box(x: frame.x - area.x, y: frame.y - area.y,
                                width: frame.width, height: frame.height), false)
            }
        return Engine.raiseOrder(
            columns: workspace.state.columns,
            boxes: geometry.boxes,
            viewport: workspace.state.viewport,
            area: Box(x: 0, y: 0, width: area.width, height: area.height),
            floating: floats,
            focused: nil
        ).first
    }

    @discardableResult
    public func pan(monitorID: MonitorId, direction: Int, steps: Int = 1) -> MutationOutcome {
        validateTopologyBeforeMutation()
        let panStart = clock()
        guard !suspendedDisplays.contains(monitorID) else { return commit(.refusedSuspended(monitorID)) }
        guard let monitor = store.monitor(with: monitorID),
            let workspace = store.activeWorkspace(for: monitorID)
        else { return commit(.unchanged) }
        let panState = work(on: monitorID).pan
        transitionExtension?.landCover(on: monitorID)
        noteInput(on: monitorID)
        panState.focusRequest = issueFocusRequest()
        let activeIndex = store.activeWorkspaceIndex(for: monitorID)
        if let pin = layoutPin(monitor: monitorID, workspaceIndex: activeIndex), pin.releasedByPan {
            releaseLayoutPins(monitor: monitorID, workspaceIndex: activeIndex)
            relayout(monitor: monitor, animated: transitionsAnimate)
            return commit(.applied)
        }
        if store.activeWorkspace(for: monitorID)?.overlayRetreat == true {
            layoutExtension?.overlayDismissed()
            store.activeWorkspace(for: monitorID)?.overlayRetreat = false
            relayout(monitor: monitor, animated: transitionsAnimate)
            return commit(.applied)
        }
        let magnitude = max(1, steps)
        let tilingWidth = tilingArea(for: monitor).width
        let visible = visibleColumns(on: monitorID)
        let policy = LayoutPolicy(visibleColumns: visible)
        let columnFraction = 1.0 / Double(visible)
        let gap = max(config.innerGap, 0)

        var moved = false
        for _ in 0..<magnitude {
            let columns = workspace.state.columns
            if workspace.state.pageGroups.isEmpty, !columns.isEmpty, !catalog.hasSizeConstraints(in: columns) {
                let count = columns.count
                let pageColumns = min(count, visible)
                let gapFraction = tilingWidth > 0 ? gap / tilingWidth : 0
                let fraction = pageColumns <= 1
                    ? 1.0
                    : (1.0 - gapFraction * Double(pageColumns - 1)) / Double(pageColumns)
                let colWidth = tilingWidth * fraction
                let stride = colWidth + gap
                let contentWidth = Double(count) * colWidth + Double(count - 1) * gap
                let maxViewport = Model.clampViewport(.greatestFiniteMagnitude, contentWidth, tilingWidth)
                guard let next = Model.panViewport(
                    workspace.state.viewport, maxViewport, tilingWidth, direction,
                    columnFraction, columnGap: config.innerGap
                ) else {
                    if moved { break }
                    let crossed = crossWorkspace(
                        monitorID: monitorID,
                        direction: direction,
                        wheelGap: panStart - panState.lastFlushAt
                    )
                    // A held key's repeats are the same gesture: the next cross waits again.
                    if crossed { panState.lastFlushAt = panStart }
                    return commit(crossed ? .applied : .unchanged)
                }
                let epsilon = 1e-6
                let minEdge = next + epsilon
                let maxEdge = next + tilingWidth - epsilon
                var firstHit = -1
                var lastHit = -1
                var hitCount = 0
                for c in 0..<count where !columns[c].isEmpty {
                    let cx = Double(c) * stride
                    if cx + colWidth > minEdge && cx < maxEdge {
                        if hitCount == 0 { firstHit = c }
                        lastHit = c
                        hitCount += 1
                    }
                }
                let selectedPage: DisplayedPage?
                let selectedViewport: Double
                if hitCount >= visible {
                    let anchorCol = direction > 0 ? lastHit - visible + 1 : firstHit
                    selectedPage = DisplayedPage(anchorWindow: columns[anchorCol][0], columnCount: visible)
                    selectedViewport = Double(anchorCol) * stride
                } else {
                    selectedPage = nil
                    var anchor: Double?
                    for c in 0..<count where !columns[c].isEmpty {
                        let cx = Double(c) * stride
                        if cx + colWidth > next && cx < next + tilingWidth {
                            anchor = cx
                            break
                        }
                    }
                    selectedViewport = anchor ?? next
                }
                workspace.state.displayedPage = selectedPage
                workspace.state.viewport = Model.clampViewport(selectedViewport, contentWidth, tilingWidth)
                moved = true
                continue
            }
            let geometry = layoutGeometry(workspace.state, monitor: monitor)
            let maxViewport = Model.clampViewport(
                .greatestFiniteMagnitude,
                geometry.contentWidth,
                tilingWidth
            )
            guard
                let next = Model.panViewport(
                    workspace.state.viewport,
                    maxViewport,
                    tilingWidth,
                    direction,
                    columnFraction,
                    columnGap: config.innerGap
                )
            else {
                if moved { break }
                let crossed = crossWorkspace(
                    monitorID: monitorID,
                    direction: direction,
                    wheelGap: panStart - panState.lastFlushAt
                )
                if crossed { panState.lastFlushAt = panStart }
                return commit(crossed ? .applied : .unchanged)
            }
            let selectedPage = Model.pageAtViewport(
                workspace.state,
                policy: policy,
                geometry: geometry,
                viewport: next,
                areaWidth: tilingWidth,
                direction: direction
            )
            setDisplayedPage(selectedPage, on: monitorID, index: activeIndex)
            let targetGeometry = layoutGeometry(workspace.state, monitor: monitor)
            let selectedViewport = selectedPage.flatMap { targetGeometry.boxes[$0.anchorWindow]?.x }
                ?? anchorForViewport(targetGeometry, next, tilingWidth)
            workspace.state.viewport = Model.clampViewport(
                selectedViewport,
                targetGeometry.contentWidth,
                tilingWidth
            )
            moved = true
        }

        let now = clock()
        panState.monitorID = monitorID
        let isolated = now - panState.lastFlushAt > PanSettle.isolatedInterval
        if transitionsAnimate {
            flushPanSettle(on: monitorID, direction: direction)
        } else if isolated || now - panState.burstOriginAt > PanSettle.maxBurstProgress {
            panState.burstOriginAt = now
            flushPanSettle(on: monitorID)
        } else {
            panState.pending = true
            panState.timer?.invalidate()
            let epoch = contextEpoch(on: monitorID)
            panState.timer = Timer.scheduledTimer(
                withTimeInterval: PanSettle.trailingDelay,
                repeats: false
            ) { [weak self] _ in
                guard let self, self.isCurrent(epoch) else { return }
                self.flushPanSettle(on: monitorID)
            }
            RunLoop.main.add(panState.timer!, forMode: .common)
        }
        panState.lastFlushAt = now
        Trace.log(
            "pan model dir=\(direction) steps=\(magnitude) isolated=\(isolated) "
                + "pending=\(panState.pending) elapsed=\(Trace.ms(panStart))"
        )
        return commit(.applied)
    }

    func flushPanSettle(on monitorID: MonitorId, direction: Int = 0) {
        let panState = work(on: monitorID).pan
        panState.timer?.invalidate()
        panState.timer = nil
        let wasPending = panState.pending
        panState.pending = false
        guard let monitor = store.monitor(with: monitorID),
            let workspace = store.activeWorkspace(for: monitorID)
        else { return }
        let index = store.activeWorkspaceIndex(for: monitorID)
        parkPending(on: monitorID)

        let panStart = clock()
        let boxes = publishBoxes(
            monitor: monitor, animated: true, panDirection: direction
        )
        Trace.log(
            "pan applied boxes=\(boxes.count) settled=\(wasPending) "
                + "elapsed=\(Trace.ms(panStart))"
        )
        if wasPending { pruneEmptyInactiveWorkspaces(on: monitorID) }
        if wasPending, !mayLandPublicationFocus(on: monitorID, request: panState.focusRequest) { return }

        if layoutPin(monitor: monitorID, workspaceIndex: index) != nil {
            return
        }
        let pointerTarget = pointerLocation().flatMap { point -> WindowId? in
            if let float = lowestFloatingWindow(at: point, in: workspace, monitorID: monitor.id) {
                return float
            }
            let area = tilingArea(for: monitor)
            var best: WindowId?
            for (id, box) in boxes where box.visibleWithinWidth(of: area) && box.contains(point) {
                if let current = best, id >= current { continue }
                best = id
            }
            return best
        }
        let anchorFallback: () -> WindowId? = { [weak self] in
            guard let self else { return nil }
            let geometry = self.layoutGeometry(workspace.state, monitor: monitor)
            let area = self.tilingArea(for: monitor)
            let visibleOrder = Engine.raiseOrder(
                columns: workspace.state.columns,
                boxes: geometry.boxes,
                viewport: workspace.state.viewport,
                area: Box(x: 0, y: 0, width: area.width, height: area.height),
                floating: [],
                focused: nil
            )
            return Engine.panFocusTarget(
                focused: self.focusedWindowID,
                visibleOrder: visibleOrder,
                pageAnchor: workspace.state.displayedPage?.anchorWindow,
                focusedIsPanel: self.focusedWindowID.map { self.region.regionWindow($0) } ?? false
            )
        }
        if let replacement = pointerTarget ?? anchorFallback(),
            Engine.panFocusHandoffNeeded(replacement: replacement, focused: focusedWindowID)
        {
            _ = requestFocus(replacement)
        }
    }

    private func anchorForViewport(_ geometry: Geometry, _ viewport: Double, _ areaWidth: Double) -> Double {
        var anchor: Double?
        for box in geometry.boxes.values {
            if box.x + box.width > viewport && box.x < viewport + areaWidth {
                if anchor == nil || box.x < anchor! { anchor = box.x }
            }
        }
        return anchor ?? viewport
    }

    @discardableResult
    public func moveWindow(direction: FocusDirection) -> MutationOutcome {
        validateTopologyBeforeMutation()
        alignInputFocusToPointer()
        let moveStart = clock()
        guard let focused = focusedWindowID, let location = tiledAssignment(of: focused),
            store.workspaces(for: location.monitor).indices.contains(location.index)
        else { return commit(.unchanged) }
        if suspendedDisplays.contains(location.monitor) {
            return commit(.refusedSuspended(location.monitor))
        }

        if let pin = layoutPin(monitor: location.monitor, workspaceIndex: location.index)?.window {
            if focused != pin {
                return focusWindow(pin)
            }
            return commit(.unchanged)
        }
        guard let other = neighbor(of: focused, direction: direction, location: location)
        else { return commit(.unchanged) }

        guard let context = workspaceContext(monitorID: location.monitor, index: location.index)
        else { return commit(.unchanged) }
        let workspace = context.workspace
        guard let first = findWindow(focused, in: workspace.state),
            let second = findWindow(other, in: workspace.state)
        else { return commit(.unchanged) }
        workspace.state.columns[first.column][first.slot] = other
        workspace.state.columns[second.column][second.slot] = focused
        if let page = workspace.state.displayedPage,
            page.anchorWindow == focused || page.anchorWindow == other
        {
            let (anchorColumn, partnerColumn) = page.anchorWindow == focused
                ? (first.column, second.column)
                : (second.column, first.column)
            // A trade inside the page keeps the page on its columns: the other window anchors it.
            if partnerColumn > anchorColumn, partnerColumn - anchorColumn < page.columnCount {
                workspace.state.displayedPage?.anchorWindow = page.anchorWindow == focused ? other : focused
            }
        }

        relayout(monitor: context.monitor, animated: transitionsAnimate)
        Trace.log("move \(direction) enqueued elapsed=\(Trace.ms(moveStart))")
        focusWindow(focused)
        return commit(.applied)
    }

    @discardableResult
    public func moveNodeToWorkspace(target: WorkspaceTarget, follow: Bool) -> MutationOutcome {
        validateTopologyBeforeMutation()
        alignInputFocusToPointer()
        guard let focused = focusedWindowID, let location = assignment(of: focused),
            let record = catalog.records[focused],
            let sourceContext = workspaceContext(monitorID: location.monitor, index: location.index)
        else { return commit(.unchanged) }
        if let refusal = publicationRefusal(record, to: location.monitor) { return commit(commandOutcome(refusal)) }
        let sourceLocation = location

        guard let resolved = resolveWorkspace(
            target: target,
            monitorID: sourceLocation.monitor,
            currentWorkspaceID: sourceContext.workspace.id
        ), resolved !== sourceContext.workspace,
            let resolvedIndex = store.index(ofWorkspace: resolved.id, for: sourceLocation.monitor),
            let resolvedDestination = workspaceContext(monitorID: sourceLocation.monitor, index: resolvedIndex)
        else { return commit(.unchanged) }
        var targetWorkspace = resolved
        var targetIndex = resolvedIndex
        var destination = resolvedDestination
        let carried = layoutOverridePin(in: sourceContext)
        let floatingFrame = sourceContext.workspace.floating[focused]
        let frame = floatingFrame ?? lastApplied[focused] ?? record.frame
        let seat = Engine.seat(for: record, in: destination.workspace)
        // Before the removal: its release of a stale pin would drop the entry a carry moves.
        if let carried, carried.pin.window == focused, seat == .column {
            carried.provider.carry(carried.pin, from: sourceContext.workspace, to: destination.workspace, monitor: destination.monitor)
        }
        cancelWindowTransferWork(id: focused, from: sourceLocation.monitor)
        // Settling the live publication may have pruned the empty target: it exists again, here.
        if store.workspace(id: targetWorkspace.id, for: sourceLocation.monitor) == nil,
            let recreated = store.ensureWorkspace(id: targetWorkspace.id, for: sourceLocation.monitor),
            let recreatedIndex = store.index(ofWorkspace: recreated.id, for: sourceLocation.monitor),
            let recreatedDestination = workspaceContext(monitorID: sourceLocation.monitor, index: recreatedIndex)
        {
            targetWorkspace = recreated
            targetIndex = recreatedIndex
            destination = recreatedDestination
        }
        removeWindow(id: focused)
        if seat == .column {
            // A window that floated because its grid was off is a column of a workspace whose
            // grid is on, as a tiled window is.
            record.tilingMode = .tiled
            Model.insert(&destination.workspace.state, focused, nil, policy: modelPolicy(on: destination.monitor.id))
        } else if destination.workspace.grid.isOn {
            // A window that floats for its own reason floats in every workspace.
            destination.workspace.floating[focused] = frame
        } else {
            // The destination decides: its grid is off, so the window joins it as a free window
            // at the frame it had.
            landFree(record, in: destination.workspace, on: destination.monitor, frame: frame)
        }

        if follow {
            destination.workspace.state.focused = focused
            switchWorkspace(monitorID: sourceLocation.monitor, toIndex: targetIndex)
        } else {
            if store.activeWorkspace(for: sourceLocation.monitor)?.id != targetWorkspace.id {
                park(monitorID: sourceLocation.monitor, workspaceIndex: targetIndex)
            }
            if let monitor = store.monitor(with: sourceLocation.monitor) {
                relayout(monitor: monitor, animated: transitionsAnimate)
            }
            focusWorkspaceAnchor(
                monitorID: sourceLocation.monitor,
                workspaceIndex: store.activeWorkspaceIndex(for: sourceLocation.monitor)
            )
        }
        pruneEmptyInactiveWorkspaces(on: sourceLocation.monitor)
        return commit(.applied)
    }

    public enum WorkspaceTarget {
        case next, previous
        case id(Int)
    }

    @discardableResult
    public func switchToWorkspace(
        target: WorkspaceTarget,
        monitorID: MonitorId?,
        forceInstant: Bool = false
    ) -> MutationOutcome {
        validateTopologyBeforeMutation()
        let id: MonitorId
        if let monitorID {
            id = monitorID
        } else {
            id = inputMonitorID()
        }

        guard !suspendedDisplays.contains(id) else { return commit(.refusedSuspended(id)) }
        let currentIndex = store.activeWorkspaceIndex(for: id)
        guard let currentContext = workspaceContext(monitorID: id, index: currentIndex) else { return commit(.unchanged) }
        guard let next = resolveWorkspace(
            target: target,
            monitorID: id,
            currentWorkspaceID: currentContext.workspace.id
        ), let nextIndex = store.index(ofWorkspace: next.id, for: id) else { return commit(.unchanged) }
        return commit(switchWorkspace(monitorID: id, toIndex: nextIndex, forceInstant: forceInstant))
    }

    public enum ColumnTarget {
        case count(Int), next, previous
    }

    @discardableResult
    public func setColumns(_ target: ColumnTarget, monitorID: MonitorId? = nil) -> MutationOutcome {
        let id = monitorID ?? inputMonitorID()
        guard !suspendedDisplays.contains(id) else { return commit(.refusedSuspended(id)) }
        guard let monitor = store.monitor(with: id) else { return commit(.unchanged) }
        let current = visibleColumns(on: id)
        let nextCount: Int
        switch target {
        case .count(let count):
            nextCount = count
        case .next:
            nextCount = current >= 4 ? 2 : current + 1
        case .previous:
            nextCount = current <= 2 ? 4 : current - 1
        }
        setVisibleColumns(nextCount, for: monitor)
        let policy = LayoutPolicy(visibleColumns: max(nextCount, 1))
        let active = store.activeWorkspaceIndex(for: id)
        let workspaces = store.workspaces(for: id)
        for (index, workspace) in workspaces.enumerated() {
            pruneGroupsKeepingThePage(workspace, monitor: monitor, index: index, policy: policy)
            if index == active, workspace.state.focused != nil {
                workspace.state.focused = nil
            }
        }
        if workspaces.count > 1 {
            applier.withCoalescedBatches {
                relayoutInternal(monitor: monitor, animated: transitionsAnimate, refreshCapture: false)
                // The workspaces not shown take the new column count now, not on the switch that shows them.
                // The publication may have pruned an empty one, so the active index is read again.
                parkInactiveWorkspaces(on: monitor)
            }
        } else {
            relayoutInternal(monitor: monitor, animated: transitionsAnimate, refreshCapture: false)
            parkInactiveWorkspaces(on: monitor)
        }
        if overlay?.isOpen == true {
            refreshCaptureWanted()
        }
        return commit(.applied)
    }

}

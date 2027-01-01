import Foundation
import WmCore

extension Engine {
    package var transitionsAnimate: Bool { transitionExtension?.glidesInstant == false }
    package var slidesAnimate: Bool { transitionExtension?.slidesInstant == false }

    /// Whether the kernel holds a live transition operation, on one monitor or on any. The
    /// kernel owns this state: the provider's own answer only says what it is drawing.
    package func hasActiveTransition(on monitor: MonitorId? = nil) -> Bool {
        publicationCoordinator.hasLive(on: monitor)
    }

    /// The live operations, by kind and monitor.
    package func activeTransitions(kind: TransitionKind? = nil, on monitor: MonitorId? = nil) -> [any TransitionOperation] {
        publicationCoordinator.live(on: monitor).filter { kind == nil || $0.kind == kind }.map(\.operation)
    }

    /// When the live operation that expires first is due, on the monotonic clock.
    package func nextTransitionDeadline() -> TimeInterval? {
        publicationCoordinator.nextDeadline()?.expiresAt
    }

    package func hasActiveTransition(forWindow id: WindowId) -> Bool {
        guard let record = catalog.records[id], let monitor = spaceMonitor(for: record)?.id else { return false }
        return hasActiveTransition(on: monitor)
    }

    /// What the provider says it is still drawing: motion or a cover. A visual answer, for
    /// snapshots and the frames on screen; it never decides an operation's end.
    package var slideInFlight: Bool {
        transitionExtension?.inFlight(on: nil) == true || transitionExtension?.coverActive(on: nil) == true
    }

    package func slideInFlight(on monitor: MonitorId) -> Bool {
        transitionExtension?.inFlight(on: monitor) == true || transitionExtension?.coverActive(on: monitor) == true
    }

    package func slideInFlight(forWindow id: WindowId) -> Bool {
        guard let record = catalog.fastRecords[id], let monitor = spaceMonitor(for: record)?.id else { return false }
        return slideInFlight(on: monitor)
    }

    package func inFlightAppliedFrame(_ id: WindowId) -> Box? {
        guard slideInFlight(forWindow: id) else { return nil }
        return appliedBoxes[id]
    }

    package func lastAppliedFrame(_ id: WindowId) -> Box? {
        appliedBoxes[id]
    }

    private func supersedePublication(on monitor: MonitorId) {
        if hasActiveTransition(on: monitor) || slideInFlight(on: monitor) {
            dropTransitions(on: monitor, except: [])
        }
    }

    package func landCover(on monitor: MonitorId) {
        guard transitionExtension?.coverActive(on: monitor) == true else { return }
        Trace.log("cover landed by publication monitor=\(monitor)")
        transitionExtension?.landCover(on: monitor)
    }

    package static func viewportDirection(from old: Double?, to new: Double) -> Int {
        guard let old, abs(new - old) > 0.5 else { return 0 }
        return new > old ? 1 : -1
    }

    /// The frame operations a transition provider gets with its operation. Each is refused
    /// once the kernel ended the operation, and a queued motion frame is refused again when
    /// the write lane is about to write it.
    private var transitionWrites: HeldTransition.Writes {
        HeldTransition.Writes(
            apply: { [weak self] operation, window, frame, forceSize in
                guard let self else { return }
                self.transitionApply(operation, window, frame, forceSize)
            },
            dispatch: { [weak self] operation, window, frame, forceSize in
                guard let self else { return false }
                return self.transitionDispatch(operation, window, frame, forceSize)
            },
            raise: { [weak self] operation, windows in
                guard let self else { return }
                self.transitionRaise(operation, windows)
            }
        )
    }

    private func transitionApply(_ operation: HeldTransition, _ id: WindowId, _ frame: Box, _ forceSize: Bool) {
        guard operation.isLive else {
            Trace.log("transition op=\(operation.id) refused apply window=\(id): not live")
            return
        }
        writeFrame(id, frame, on: operation.monitor, forceSize: forceSize, operation: operation)
    }

    private func transitionDispatch(
        _ operation: HeldTransition, _ id: WindowId, _ frame: Box, _ forceSize: Bool
    ) -> Bool {
        guard operation.isLive else {
            Trace.log("transition op=\(operation.id) refused dispatch window=\(id): not live")
            return false
        }
        return dispatchFrame(id: id, frame: frame, on: operation.monitor, forceSize: forceSize, operation: operation)
    }

    private func transitionRaise(_ operation: HeldTransition, _ windows: [WindowId]) {
        guard operation.isLive else {
            Trace.log("transition op=\(operation.id) refused raise windows=\(windows.count): not live")
            return
        }
        raise(windows)
    }

    /// Registers a transition of `kind` on `monitor`. `onEnd` is the kernel's handling of a
    /// completed, cancelled or expired end; it never runs for a superseded or dropped
    /// operation. A newer operation supersedes the monitor's live one.
    package func beginTransition(
        kind: TransitionKind,
        on monitor: MonitorId,
        onEnd: @escaping (TransitionTermination) -> Void
    ) -> any TransitionOperation {
        let begun = publicationCoordinator.begin(
            kind: kind, on: monitor, now: uptime(), writes: transitionWrites, onEnd: onEnd)
        if let superseded = begun.superseded {
            Trace.log("transition op=\(superseded.operation.id) revoked superseded by=\(begun.registration.operation.id) kind=\(superseded.kind) monitor=\(monitor) age=\(Trace.ms(superseded.startedAt, uptime()))")
        }
        Trace.log("transition op=\(begun.registration.operation.id) begin kind=\(kind) monitor=\(monitor) deadline=\(LayoutPublicationCoordinator.transitionDeadline)")
        armTransitionDeadline()
        return begun.registration.operation
    }

    /// The provider's word that `operation` ended.
    @discardableResult
    package func transitionSettled(_ operation: any TransitionOperation, cancelled: Bool) -> CompletionAction {
        transitionEnded(operation, cancelled ? .cancelled : .completed)
    }

    /// The terminal sequence of a live operation: the registry lets go of it and revokes
    /// its frames, the deadline timer is reclaimed, then the kernel's handling runs by
    /// reason. A second or late call is ignored.
    @discardableResult
    func transitionEnded(_ operation: any TransitionOperation, _ termination: TransitionTermination) -> CompletionAction {
        guard let registration = publicationCoordinator.terminate(operation, termination) else {
            Trace.log("transition op=\(operation.id) ignored \(termination) monitor=\(operation.monitor): not live")
            return .ignore
        }
        traceEnded(registration, "ended \(termination)")
        armTransitionDeadline()
        transitionEndObserver?(registration.kind, termination)
        registration.onEnd(termination)
        return termination == .completed ? .commit : .fallback
    }

    /// Ends a live operation without its handling: an instant publication lands in its
    /// place, the context closes, or the daemon restores every window. False when it was
    /// not live.
    @discardableResult
    package func transitionRevoked(_ operation: any TransitionOperation, _ termination: TransitionTermination) -> Bool {
        guard let registration = publicationCoordinator.terminate(operation, termination) else { return false }
        traceEnded(registration, "revoked \(termination)")
        armTransitionDeadline()
        transitionEndObserver?(registration.kind, termination)
        return true
    }

    /// Ends the monitor's operations without their handling, a cover's deferred prune still
    /// running, and asks the provider to cancel. A settle that comes later is ignored.
    func dropTransitions(on monitor: MonitorId?, except windows: Set<WindowId>) {
        let live = publicationCoordinator.live(on: monitor)
        for registration in live { _ = transitionRevoked(registration.operation, .superseded) }
        for registration in live where registration.kind == .cover {
            if deferred.prunes.remove(registration.operation.monitor) != nil {
                pruneEmptyInactiveWorkspaces(on: registration.operation.monitor)
            }
        }
        transitionExtension?.cancel(on: monitor, except: windows)
    }

    /// Ends every operation past its deadline. The deadline timer calls this; a test moves
    /// the clock and calls it by hand. A provider still drawing an expired transition is
    /// told to stop, after the kernel released it.
    package func expireTransitions() {
        // Taken from a snapshot, so the pass ends however the registry answers.
        let due = publicationCoordinator.live(on: nil).filter { $0.expiresAt <= uptime() }
        let expired = due.compactMap { publicationCoordinator.terminate($0.operation, .expired) }
        guard !expired.isEmpty else { return }
        for registration in expired {
            traceEnded(registration, "ended expired")
            transitionEndObserver?(registration.kind, .expired)
        }
        armTransitionDeadline()
        for registration in expired {
            transitionExtension?.cancel(on: registration.operation.monitor, except: [])
            registration.onEnd(.expired)
        }
    }

    private func traceEnded(_ registration: LayoutPublicationCoordinator.Registration, _ event: String) {
        Trace.log("transition op=\(registration.operation.id) \(event) kind=\(registration.kind) monitor=\(registration.operation.monitor) age=\(Trace.ms(registration.startedAt, uptime()))")
    }

    /// One one-shot timer for the earliest deadline among the live operations, and none
    /// without one.
    func armTransitionDeadline() {
        if let timer = transitionDeadlineTimer {
            deadlines.cancel(timer)
            transitionDeadlineTimer = nil
        }
        guard let next = publicationCoordinator.nextDeadline() else { return }
        transitionDeadlineTimer = deadlines.schedule(max(0, next.expiresAt - uptime())) { [weak self] in
            guard let self else { return }
            transitionDeadlineTimer = nil
            expireTransitions()
        }
    }

    func publishLayout(
        monitor: MonitorInfo,
        animated: Bool,
        snap: Set<WindowId> = [],
        opening: Set<WindowId> = [],
        panDirection: Int = 0
    ) {
        guard !suspendedDisplays.contains(monitor.id) else { return }
        if animated && transitionsAnimate && transitionExtension != nil {
            _ = publishBoxes(
                monitor: monitor, animated: animated, snap: snap,
                opening: opening, panDirection: panDirection
            )
            return
        }
        landCover(on: monitor.id)
        let index = store.activeWorkspaceIndex(for: monitor.id)
        let workspaces = store.workspaces(for: monitor.id)
        let viewportBefore = workspaces.indices.contains(index) ? workspaces[index].state.viewport : 0
        lastPublishedViewport[monitor.id] = viewportBefore
        supersedePublication(on: monitor.id)
        let hadDeferred = !deferred.parks.isEmpty || !deferred.regionClaims.isEmpty || !deferred.adoptions.isEmpty
        if hadDeferred {
            parkPending(on: monitor.id)
            drainPendingAdoptions(on: monitor.id)
            supersedePublication(on: monitor.id)
        }

        let currentWorkspaces = hadDeferred ? store.workspaces(for: monitor.id) : workspaces
        if currentWorkspaces.indices.contains(index) {
            let workspace = currentWorkspaces[index]
            let columns = workspace.state.columns
            if workspace.state.pageGroups.isEmpty, pins.providers.isEmpty, !workspace.overlayRetreat,
                workspace.grid.isOn, !columns.isEmpty, !catalog.hasSizeConstraints(in: columns)
            {
                let visible = visibleColumns(on: monitor.id)
                Model.pruneGroups(&workspace.state, policy: LayoutPolicy(visibleColumns: visible))
                let area = tilingArea(for: monitor)
                #if DEBUG
                layoutWalks += 1
                #endif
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
                if let page = workspace.state.displayedPage {
                    for c in 0..<count {
                        if columns[c].contains(page.anchorWindow) {
                            workspace.state.viewport = Double(c) * (colWidth + gap)
                            break
                        }
                    }
                }
                let viewport = Model.clampViewport(workspace.state.viewport, contentWidth, area.width)
                workspace.state.viewport = viewport

                let monitors = store.monitors
                let corner = ParkCorner.parkingCorner(for: monitor, monitors: monitors)
                let workArea = monitor.workArea
                let regionVacant = region.isRegionVacant
                let pubCtx = makeMonitorPublishContext(for: monitor.id)
                let hasActiveGesture = changes.hasActiveDrags
                let floatingCount = workspace.floating.count
                var totalWindows = 0
                for column in columns { totalWindows += column.count }

                var localBatch: [FrameApplier.BatchWrite] = []
                swap(&localBatch, &batchScratch)
                localBatch.removeAll(keepingCapacity: true)
                if localBatch.capacity < totalWindows + floatingCount {
                    localBatch.reserveCapacity(totalWindows + floatingCount)
                }
                let fastRecords = catalog.fastRecords
                let layoutBoxesLocal = layoutBoxes
                let appliedLocal = appliedBoxes
                let parkerLocal = parker

                let prevOrder = lastLayoutBoxOrder[monitor.id]
                let prevOrderCount = prevOrder?.count ?? -1
                var orderMatched = prevOrderCount == totalWindows
                var newOrder: [WindowId] = []
                if !orderMatched {
                    newOrder.reserveCapacity(totalWindows)
                }
                var orderIdx = 0
                var boxesChanged = false

                let minParkY = Parker.minimumParkY(for: monitors)
                let colWidthAligned = max(1, colWidth.rounded())
                let areaRight = area.x + area.width

                var x = 0.0
                for columnIndex in 0..<count {
                    if columnIndex > 0 { x += gap }
                    let column = columns[columnIndex]
                    let rowCount = column.count
                    if rowCount > 0 {
                        let available = max(0, 1 - rowGapFraction * Double(rowCount - 1))
                        let height = area.height * (available / Double(rowCount))
                        let heightAligned = max(1, height.rounded())
                        let colLeft = (x + area.x - viewport).rounded()
                        let colParked = colLeft + colWidthAligned <= area.x || colLeft >= areaRight
                        let colParkedBox = colParked
                            ? parkerLocal.parkedFrame(
                                windowSize: (colWidthAligned, heightAligned),
                                monitor: monitor,
                                corner: corner
                            )
                            : Box()
                        var y = 0.0
                        for slot in 0..<rowCount {
                            if slot > 0 { y += gap }
                            let id = column[slot]
                            let box: Box
                            if colParked {
                                box = colParkedBox
                            } else {
                                box = Box(
                                    x: colLeft,
                                    y: (y + area.y).rounded(),
                                    width: colWidthAligned,
                                    height: heightAligned
                                )
                            }
                            let parked = colParked
                            if layoutBoxesLocal.updateValue(box, forKey: id) != box {
                                boxesChanged = true
                            }
                            if orderMatched {
                                if prevOrder![orderIdx] != id {
                                    orderMatched = false
                                    newOrder.reserveCapacity(totalWindows)
                                    for j in 0..<orderIdx { newOrder.append(prevOrder![j]) }
                                    newOrder.append(id)
                                }
                            } else {
                                newOrder.append(id)
                            }
                            orderIdx += 1

                            if let record = fastRecords[id],
                                !frameWriteSuppressed(record, context: pubCtx)
                            {
                                if hasActiveGesture && (changes.isDragging(id) || changes.isResizing(id)) {
                                    Trace.log("refused write-during-gesture id=\(id) frame=(\(box.x),\(box.y))")
                                } else {
                                    let frame = record.writableFrame(box)
                                    let previous = appliedLocal.updateValue(frame, forKey: id) ?? record.frame
                                    let wasParked = previous.y >= minParkY
                                        && parkerLocal.isParked(previous, monitors: monitors)
                                    let anchoredRight = !regionVacant && region.regionWindow(id)
                                    let positionFirst = !parked && !anchoredRight
                                        && !wasParked
                                        && FrameApplier.positionBeforeSize(
                                            reference: previous, target: frame, workArea: workArea
                                        )
                                    localBatch.append(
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
                            y += height
                        }
                    }
                    x += colWidth
                }
                if floatingCount > 0 {
                    appendFloatingWrites(
                        workspace: workspace,
                        monitor: monitor,
                        workspaceIndex: index,
                        pubCtx: pubCtx,
                        hasActiveGesture: hasActiveGesture,
                        regionVacant: regionVacant,
                        monitors: monitors,
                        fastRecords: fastRecords,
                        applied: appliedLocal,
                        into: &localBatch
                    )
                }
                applier.enqueueBatch(localBatch)
                localBatch.removeAll(keepingCapacity: true)
                swap(&localBatch, &batchScratch)
                notePublishedColumnOrder(
                    newOrder, orderMatched: orderMatched, boxesChanged: boxesChanged, for: monitor
                )
                if !deferred.prunes.isEmpty && deferred.prunes.remove(monitor.id) != nil {
                    pruneEmptyInactiveWorkspaces(on: monitor.id)
                }
                return
            }
        }
        _ = publishBoxes(
            monitor: monitor, animated: false, snap: snap,
            opening: opening, panDirection: panDirection
        )
    }

    package func publishBoxes(
        monitor: MonitorInfo,
        animated: Bool,
        snap: Set<WindowId> = [],
        opening: Set<WindowId> = [],
        panDirection: Int = 0
    ) -> [WindowId: Box] {
        guard !suspendedDisplays.contains(monitor.id) else { return [:] }
        landCover(on: monitor.id)
        let index = store.activeWorkspaceIndex(for: monitor.id)
        let viewport = store.workspaces(for: monitor.id).indices.contains(index)
            ? store.workspaces(for: monitor.id)[index].state.viewport : 0
        let direction = panDirection != 0 ? panDirection
            : Engine.viewportDirection(from: lastPublishedViewport[monitor.id], to: viewport)
        lastPublishedViewport[monitor.id] = viewport
        guard animated, transitionsAnimate, let transitions = transitionExtension else {
            supersedePublication(on: monitor.id)
            let hadDeferred = !deferred.parks.isEmpty || !deferred.regionClaims.isEmpty || !deferred.adoptions.isEmpty
            if hadDeferred {
                parkPending(on: monitor.id)
                drainPendingAdoptions(on: monitor.id)
                supersedePublication(on: monitor.id)
            }
            let resolved = resolveTargets(monitor: monitor, workspaceIndex: index)
            let boxes = resolved.boxes
            let hasParked = !resolved.parked.isEmpty
            let regionVacant = region.isRegionVacant
            let workArea = monitor.workArea
            let monitors = store.monitors
            let pubCtx = makeMonitorPublishContext(for: monitor.id)
            let hasActiveGesture = changes.hasActiveDrags
            let workspaces = store.workspaces(for: monitor.id)
            let floatingCount = workspaces.indices.contains(index) ? workspaces[index].floating.count : 0
            batchScratch.removeAll(keepingCapacity: true)
            if batchScratch.capacity < boxes.count + floatingCount {
                batchScratch.reserveCapacity(boxes.count + floatingCount)
            }
            for (id, box) in boxes {
                guard let record = catalog.records[id] else { continue }
                if frameWriteSuppressed(record, context: pubCtx) { continue }
                if hasActiveGesture && (changes.isDragging(id) || changes.isResizing(id)) {
                    Trace.log("refused write-during-gesture id=\(id) frame=(\(box.x),\(box.y))")
                    continue
                }
                let frame = record.writableFrame(box)
                let previous = appliedBoxes.updateValue(frame, forKey: id) ?? record.frame
                let parked = hasParked && resolved.parked.contains(id)
                let wasParked = parker.isParked(previous, monitors: monitors)
                let anchoredRight = !regionVacant && region.regionWindow(id)
                let positionFirst = !parked && !anchoredRight
                    && !wasParked
                    && FrameApplier.positionBeforeSize(
                        reference: previous, target: frame, workArea: workArea
                    )
                batchScratch.append(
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
            if floatingCount > 0 {
                appendFloatingWrites(for: monitor, workspaceIndex: index, into: &batchScratch)
            }
            applier.enqueueBatch(batchScratch)
            batchScratch.removeAll(keepingCapacity: true)
            notePublishedBoxes(boxes, for: monitor)
            if deferred.prunes.remove(monitor.id) != nil {
                pruneEmptyInactiveWorkspaces(on: monitor.id)
            }
            return boxes
        }
        let boxes = resolveTargetBoxes(monitor: monitor, workspaceIndex: index)
        let operation = beginTransition(kind: .glide, on: monitor.id) { [weak self] _ in
            self?.settleAfterPublication(on: monitor.id)
        }
        transitions.publish(
            TransitionPublication(
                operation: operation,
                monitor: monitor,
                targets: boxes,
                snap: Set(boxes.keys).intersection(snap),
                opening: Set(boxes.keys).intersection(opening),
                direction: direction,
                area: tilingArea(for: monitor),
                dockOnRight: region.regionReservation.map {
                    $0.monitor == monitor.id && $0.reserves
                } ?? false,
                settled: { [weak self] cancelled in
                    self?.transitionSettled(operation, cancelled: cancelled)
                }
            ))
        applyFloating(for: monitor, workspaceIndex: index)
        notePublishedBoxes(boxes, for: monitor)
        return boxes
    }
}

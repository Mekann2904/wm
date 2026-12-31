import Foundation
import WmCore

extension Engine {
    public enum FocusDirection {
        case left, right, up, down
    }

    package func acknowledgeFocusReport(
        _ id: WindowId,
        acknowledgeWorkspace: Bool,
        reveal: Bool
    ) {
        validateTopologyBeforeMutation()
        if let record = catalog.records[id], !canPublish(record) {
            Trace.log("focus report discarded foreign id=\(id) tag=\(record.spaceID.map(String.init) ?? "nil") active=\(activeSpaceID.map(String.init) ?? "nil")")
            if let monitor = spaceMonitor(for: record)?.id { focusArbiter.discardIntent(on: monitor) }
            focusController.cancelPendingFocus(windowIDs: [id])
            return
        }
        let selected = focusArbiter.consumeSelection(for: id)
        if !selected && !focusReportIsVisible(id) {
            focusArbiter.restoreVisibleFocus()
            return
        }
        if focusArbiter.absorbCloseFallout(id) { return }
        if focusArbiter.absorbActivationEcho(id) {
            return
        }
        focusArbiter.settleOrClear(reported: id, pid: catalog.records[id]?.pid)
        if focusedWindowID != id, let record = catalog.records[id], let monitor = spaceMonitor(for: record)?.id {
            noteInput(on: monitor)
        }
        focusedWindowID = id
        if let record = catalog.records[id], record.isTiled { raiseFloatersAboveTiled(after: record) }
        guard let location = assignment(of: id),
            store.workspaces(for: location.monitor).indices.contains(location.index)
        else { return }
        if selected && interpretExternalSelection(id, location: location) {
            return
        }
        guard acknowledgeWorkspace else { return }
        store.workspaces(for: location.monitor)[location.index].state.focused = id
        if reveal {
            revealFocused(monitorID: location.monitor)
        }
    }

    private static let ownPID: pid_t = getpid()

    @discardableResult
    public func focusWindow(at point: Point) -> WindowId? {
        defer { commit(at: .command) }
        func bail(_ why: String) -> WindowId? {
            if Trace.quickEnabled(), followMouseBails.shouldLog(why, at: clock()) {
                Trace.log("follow-mouse bail \(why) point=(\(Int(point.x)),\(Int(point.y)))")
            }
            return nil
        }
        guard let monitor = store.monitor(at: point) else { return bail("no-monitor") }
        guard !overviewOpen(on: monitor.id) else { return bail("overview") }
        guard !hasActiveTransition(on: monitor.id) else { return bail("slide") }
        // The region's hover selection is not follow-mouse over a window: it keeps working
        // while the grid is off, as a click does.
        if !region.isRegionVacant && region.regionContains(point) {
            if let id = region.regionReservation?.selected,
                id != focusedWindowID,
                catalog.records[id] != nil
            {
                guard !Engine.followMouseBlocked(
                    point: point, target: id, surfaces: platform.onScreenSurfacesFrontToBack(), ownPID: Int(Self.ownPID)
                ) else { return nil }
                _ = requestFocus(id)
            }
            return nil
        }
        guard let active = store.activeWorkspaceWithIndex(for: monitor.id) else { return nil }
        let activeWorkspace = active.workspace
        let index = active.index
        guard activeWorkspace.grid.isOn else { return bail("grid-off") }
        if let overlayFrame = layoutExtension?.interactionFrame(), overlayFrame.contains(point) {
            return nil
        }
        if let pin = layoutPin(monitor: monitor.id, workspaceIndex: index) {
            return bail(pin.solitary ? "zen-or-retreat" : "maximized")
        }
        if activeWorkspace.overlayRetreat {
            return bail("zen-or-retreat")
        }
        let key = followMouseKey(for: monitor)
        // A float can move into a cached empty hit without changing the tiled layout.
        let floating = lowestFloatingWindow(at: point, in: activeWorkspace, monitorID: monitor.id)
        if floating == nil, followMouseProbe?.point == point, followMouseProbe?.key == key { return nil }
        let boxes = followMouseBoxes(
            key: key, monitor: monitor, columns: activeWorkspace.state.columns)
        let target = floating ?? Engine.window(at: point, boxes: boxes)
        let record = target.flatMap { catalog.records[$0] }
        // Who is frontmost only decides whether the window that already holds the focus
        // takes it back, so a fresh target never pays for the Launch Services read.
        let frontPid: pid_t?
        if let target, target == focusedWindowID {
            frontPid = platform.frontmostPID
        } else {
            frontPid = nil
        }
        guard let target, let record,
            EngineFocusSupport.hoverNeedsFocus(
                target: target,
                targetPid: record.pid,
                focused: focusedWindowID,
                frontmostPid: frontPid,
                ownPid: Self.ownPID
            )
        else {
            // A tiled hit needs a fresh frontmost-app check even at the same point.
            followMouseProbe = target == nil ? (point, key) : nil
            return bail(boxes.isEmpty ? "no-boxes" : "no-target")
        }
        // When a focus/activation for `target` is already in flight or just issued, skip
        // duplicate follow-mouse focus until RunningBoard activation settles.
        if target == focusedWindowID, focusController.isFocusPendingOrRecent(for: target) {
            return bail("focus-in-flight")
        }
        if followMouseBlocked(point: point, target: target, key: key) { return bail("popup-blocked") }
        Trace.log("follow-mouse focus id=\(target) point=(\(Int(point.x)),\(Int(point.y)))")
        followMouseBails.reset()
        let knownLocation: (monitor: MonitorId, index: Int)? =
            pinnedPlacements[target] != nil ? (monitor.id, -1) : (monitor.id, index)
        guard requestFocus(target, knownLocation: knownLocation, knownRecord: record).didApply else {
            return bail("rejected-focus")
        }
        return focusedWindowID
    }

    // The pointer poll and every mouseMoved event ask whether the window under the pointer takes
    // focus; most of the time the answer is a bail for the same reason as a moment ago. One line
    // per reason per second keeps a day of trace in the log instead of a morning.
    struct FollowMouseBails {
        static let interval: CFAbsoluteTime = 1
        private var logged: [String: CFAbsoluteTime] = [:]

        mutating func shouldLog(_ why: String, at now: CFAbsoluteTime) -> Bool {
            if let last = logged[why], now - last < Self.interval { return false }
            logged[why] = now
            return true
        }

        mutating func reset() { logged = [:] }
    }

    package enum EngineFocusSupport {
        package struct FollowMouseKey: Equatable {
            var monitor: MonitorId
            var layoutGeneration: UInt
            var frameEvidence: UInt
            var workspaceRouting: Int
            var regionVacant: Bool
            var region: AnyHashable?

            package static func == (lhs: Self, rhs: Self) -> Bool {
                lhs.monitor == rhs.monitor
                    && lhs.layoutGeneration == rhs.layoutGeneration
                    && lhs.frameEvidence == rhs.frameEvidence
                    && lhs.workspaceRouting == rhs.workspaceRouting
                    && lhs.regionVacant == rhs.regionVacant
                    && (lhs.regionVacant || lhs.region == rhs.region)
            }
        }

        static func hoverNeedsFocus(
            target: WindowId,
            targetPid: pid_t,
            focused: WindowId?,
            frontmostPid: pid_t?,
            ownPid: pid_t
        ) -> Bool {
            if target != focused { return true }
            guard let frontmostPid, frontmostPid != ownPid else { return false }
            return targetPid != frontmostPid
        }

        /// The workspace members' boxes that show within the tiling area, lowest id first.
        package static func followMouseBoxes(
            columns: [[WindowId]],
            layoutBoxes: [WindowId: Box],
            tilingArea: Box
        ) -> [(id: WindowId, box: Box)] {
            var result: [(id: WindowId, box: Box)] = []
            result.reserveCapacity(layoutBoxes.count)
            for column in columns {
                for id in column {
                    if let box = layoutBoxes[id], box.visibleWithinWidth(of: tilingArea) {
                        result.append((id: id, box: box))
                    }
                }
            }
            result.sort { $0.id < $1.id }
            return result
        }
    }

    func followMouseKey(for monitor: MonitorInfo) -> EngineFocusSupport.FollowMouseKey {
        let vacant = region.isRegionVacant
        return EngineFocusSupport.FollowMouseKey(
            monitor: monitor.id,
            layoutGeneration: layoutGeneration,
            frameEvidence: frameEvidenceVersion,
            workspaceRouting: store.workspaceRouting(),
            regionVacant: vacant,
            region: vacant ? nil : region.regionFocusKey
        )
    }

    private func followMouseBoxes(
        key: EngineFocusSupport.FollowMouseKey,
        monitor: MonitorInfo,
        columns: [[WindowId]]
    ) -> [(id: WindowId, box: Box)] {
        if let memo = followMouseMemo, memo.key == key {
            return memo.boxes
        }
        let boxes = EngineFocusSupport.followMouseBoxes(
            columns: columns, layoutBoxes: lastLayoutBoxes, tilingArea: tilingArea(for: monitor))
        followMouseMemo = (key, boxes)
        return boxes
    }

    func lowestFloatingWindow(
        at point: Point,
        in workspace: Workspace,
        monitorID: MonitorId
    ) -> WindowId? {
        var best: WindowId?
        let hasPinned = !pinnedPlacements.isEmpty
        if !workspace.floating.isEmpty {
            for id in workspace.floating.keys {
                if hasPinned && pinnedPlacements[id] != nil { continue }
                if let current = best, id >= current { continue }
                if let record = catalog.records[id], record.frame.contains(point) {
                    best = id
                }
            }
        }
        if hasPinned {
            for (id, placement) in pinnedPlacements where placement.monitor == monitorID {
                if let current = best, id >= current { continue }
                if let record = catalog.records[id], record.frame.contains(point) {
                    best = id
                }
            }
        }
        return best
    }

    func alignInputFocusToPointer() {
        guard let point = pointerLocation(),
            let monitor = store.monitor(at: point, inFrame: true),
            !suspendedDisplays.contains(monitor.id)
        else { return }
        if let focused = focusedWindowID, assignment(of: focused)?.monitor == monitor.id { return }
        let index = store.activeWorkspaceIndex(for: monitor.id)
        guard let workspace = workspaceContext(monitorID: monitor.id, index: index)?.workspace else { return }
        let anchor = workspace.state.focused
            ?? workspace.state.displayedPage?.anchorWindow
            ?? workspace.state.columns.first?.first
        guard let anchor, catalog.records[anchor] != nil,
            assignment(of: anchor)?.monitor == monitor.id
        else { return }
        focusedWindowID = anchor
    }

    @discardableResult
    public func focus(direction: FocusDirection) -> MutationOutcome {
        // The pointer's display anchors the chord. A chord that then changes nothing must not
        // leave the focus model on that display's window: the platform never focused it.
        let before = focusedWindowID
        let outcome = focusAligned(direction: direction)
        if case .unchanged = outcome, let before, focusedWindowID != before { focusedWindowID = before }
        return commit(outcome)
    }

    private func focusAligned(direction: FocusDirection) -> MutationOutcome {
        if store.monitors.contains(where: { monitor in
            store.workspaces(for: monitor.id).contains { $0.overlayRetreat }
        }) {
            return .unchanged
        }
        alignInputFocusToPointer()
        guard let focused = focusedWindowID,
            let location = tiledAssignment(of: focused),
            store.workspaces(for: location.monitor).indices.contains(location.index)
        else {
            return focusFirstAvailable()
        }
        if suspendedDisplays.contains(location.monitor) {
            return .refusedSuspended(location.monitor)
        }

        if let pin = layoutPin(monitor: location.monitor, workspaceIndex: location.index)?.window {
            guard pin != focused else { return .unchanged }
            return focusWindow(pin)
        }

        if let next = neighbor(of: focused, direction: direction, location: location) {
            return focusWindow(next)
        }

        if direction == .left || direction == .right {
            return crossWorkspace(
                monitorID: location.monitor,
                direction: direction == .right ? 1 : -1
            ) ? .applied : .unchanged
        }
        return .unchanged
    }

    public func focusedMonitorID() -> MonitorId {
        if let focused = focusedWindowID,
            let location = tiledAssignment(of: focused) ?? floatingAssignment(of: focused)
        {
            return location.monitor
        }
        return store.monitors.first?.id ?? 0
    }

    package func inputMonitorID() -> MonitorId {
        if let point = pointerLocation(),
            let monitor = store.monitor(at: point, inFrame: true),
            !suspendedDisplays.contains(monitor.id)
        {
            return monitor.id
        }
        return focusedMonitorID()
    }

    func findWindow(_ id: WindowId, in state: WorkspaceState) -> (column: Int, slot: Int)? {
        for (columnIndex, column) in state.columns.enumerated() {
            if let slot = column.firstIndex(of: id) {
                return (columnIndex, slot)
            }
        }
        return nil
    }

    func neighbor(
        of id: WindowId,
        direction: FocusDirection,
        location: (monitor: MonitorId, index: Int)
    ) -> WindowId? {
        guard let context = workspaceContext(monitorID: location.monitor, index: location.index) else {
            return nil
        }
        let state = context.workspace.state
        guard let position = findWindow(id, in: state) else { return nil }

        switch direction {
        case .up:
            return position.slot > 0 ? state.columns[position.column][position.slot - 1] : nil
        case .down:
            return position.slot + 1 < state.columns[position.column].count
                ? state.columns[position.column][position.slot + 1] : nil
        case .left, .right:
            let candidateColumn = position.column + (direction == .left ? -1 : 1)
            guard state.columns.indices.contains(candidateColumn) else { return nil }
            let geometry = layoutGeometry(state, monitor: context.monitor)
            guard let source = geometry.boxes[id] else {
                return state.columns[candidateColumn].first
            }
            let sourceCenter = source.y + source.height / 2
            return state.columns[candidateColumn].min { left, right in
                guard let leftBox = geometry.boxes[left] else { return false }
                guard let rightBox = geometry.boxes[right] else { return true }
                return abs(leftBox.y + leftBox.height / 2 - sourceCenter)
                    < abs(rightBox.y + rightBox.height / 2 - sourceCenter)
            }
        }
    }

    @discardableResult
    package func requestFocus(
        _ id: WindowId,
        knownLocation: (monitor: MonitorId, index: Int)? = nil,
        knownRecord: WindowRecord? = nil
    ) -> MutationOutcome {
        validateTopologyBeforeMutation()
        let requestedLocation = knownLocation ?? assignment(of: id)
        let target: WindowId
        if !pins.providers.isEmpty, let location = requestedLocation,
            let pinned = layoutPin(monitor: location.monitor, workspaceIndex: location.index)?.window
        {
            target = pinned
        } else {
            target = id
        }
        guard let record = (target == id ? (knownRecord ?? catalog.records[target]) : catalog.records[target]),
            !((activeSpaceID != nil || !spaceOfDisplay.isEmpty) && record.spaceID == nil && record.offScreen)
        else { return .unchanged }
        let location = target == id ? requestedLocation : assignment(of: target)
        if let refusal = publicationRefusal(record, to: location?.monitor) { return commandOutcome(refusal) }
        if !region.isRegionVacant, region.regionWindow(target), let monitor = region.regionReservation?.monitor,
            let refusal = windowRefusal(record, on: monitor) { return commandOutcome(refusal) }
        let monitorID = location?.monitor ?? spaceMonitor(for: record)?.id
        if let monitorID { noteInput(on: monitorID) }
        let previousFocused = focusedWindowID
        focusedWindowID = target
        if let location, let context = workspaceContext(monitorID: location.monitor, index: location.index) {
            context.workspace.state.focused = target
        }
        focusArbiter.focus(record, location: location, monitorID: monitorID, previousFocused: previousFocused)
        return .applied
    }

    @discardableResult
    public func focusWindow(_ id: WindowId) -> MutationOutcome {
        focusArbiter.cancelClose()
        if let requested = assignment(of: id),
            let context = workspaceContext(monitorID: requested.monitor, index: requested.index),
            !suspendedDisplays.contains(requested.monitor),
            context.workspace.id != store.activeWorkspace(for: requested.monitor)?.id
        {
            switchToWorkspace(
                target: .id(context.workspace.id),
                monitorID: requested.monitor
            )
        }
        let outcome = requestFocus(id)
        guard outcome.didApply, let target = focusedWindowID else { return commit(outcome) }
        if let location = assignment(of: target), location.index >= 0 {
            revealFocused(monitorID: location.monitor)
        }
        return commit(.applied)
    }

    private func focusFirstAvailable() -> MutationOutcome {
        var ordered = store.monitors
        if let pointer = store.monitor(with: inputMonitorID()) {
            ordered = [pointer] + store.monitors.filter { $0.id != pointer.id }
        }
        for monitor in ordered {
            if let workspace = store.activeWorkspace(for: monitor.id),
                let id = layoutPin(monitor: monitor.id, workspaceIndex: store.activeWorkspaceIndex(for: monitor.id))?.window
                    ?? workspace.state.focused
                    ?? workspace.state.displayedPage?.anchorWindow
                    ?? workspace.state.columns.first?.first
            {
                return focusWindow(id)
            }
        }
        return .unchanged
    }

    package func ringHoverTarget(at point: Point?) -> WindowId? {
        guard let point else { return nil }
        if !region.isRegionVacant, let id = region.regionHoverTarget(at: point) { return id }
        guard let monitor = store.monitor(at: point) else { return nil }
        let index = store.activeWorkspaceIndex(for: monitor.id)
        guard let workspace = workspaceContext(monitorID: monitor.id, index: index)?.workspace else { return nil }
        if let pin = layoutPin(monitor: monitor.id, workspaceIndex: index)?.window { return pin }
        if workspace.overlayRetreat { return nil }
        let boxes = followMouseBoxes(
            key: followMouseKey(for: monitor), monitor: monitor, columns: workspace.state.columns)
        guard let id = lowestFloatingWindow(at: point, in: workspace, monitorID: monitor.id)
            ?? Engine.window(at: point, boxes: boxes)
        else { return nil }
        if let box = lastLayoutBoxes[id], parker.isParked(box, monitors: store.monitors) {
            return nil
        }
        return id
    }

    package static func followMouseBlocked(
        point: Point,
        target: WindowId,
        surfaces: [ScreenSurface],
        ownPID: Int
    ) -> Bool {
        followMouseBlocker(point: point, target: target, surfaces: surfaces, ownPID: ownPID) != nil
    }

    /// The surface in front of the target that covers the point, if any.
    package static func followMouseBlocker(
        point: Point,
        target: WindowId,
        surfaces: [ScreenSurface],
        ownPID: Int
    ) -> ScreenSurface? {
        for surface in surfaces {
            if surface.id == target { return nil }
            if surface.pid == ownPID { continue }
            if surface.layer < 0 { continue }
            guard surface.frame.contains(point) else { continue }
            return surface
        }
        return nil
    }

    /// Whether a popup covers the target under the pointer. A pointer moving inside the popup
    /// asks the window server about it once per tick, since the query is a round trip on the main
    /// thread for every mouse-moved event otherwise; a popup gone is noticed within the tick.
    func followMouseBlocked(point: Point, target: WindowId, key: EngineFocusSupport.FollowMouseKey) -> Bool {
        if let memo = followMouseBlocker, memo.target == target, memo.key == key, memo.surface.frame.contains(point),
            clock() - memo.at < Engine.followMouseBlockerTTL
        {
            return true
        }
        guard let blocker = Engine.followMouseBlocker(
            point: point, target: target, surfaces: platform.onScreenSurfacesFrontToBack(), ownPID: Int(Self.ownPID)
        ) else { return false }
        followMouseBlocker = (key, target, blocker, clock())
        return true
    }

    private static func window(at point: Point, boxes: [(id: WindowId, box: Box)]) -> WindowId? {
        for entry in boxes where entry.box.contains(point) {
            return entry.id
        }
        return nil
    }

    /// The viewport the page starts at, and the width of the layout the page was taken from:
    /// every caller clamped the first by the second, and laid the workspace out again for it.
    /// (Dec 18)
    package func selectPage(
        _ page: DisplayedPage?,
        workspace: Workspace,
        monitor: MonitorInfo
    ) -> (anchor: Double, contentWidth: Double)? {
        if let index = store.index(ofWorkspace: workspace.id, for: monitor.id) {
            setDisplayedPage(page, on: monitor.id, index: index)
        }
        guard let page = workspace.state.displayedPage else { return nil }
        let geometry = layoutGeometry(workspace.state, monitor: monitor)
        guard let anchor = geometry.boxes[page.anchorWindow]?.x else { return nil }
        return (anchor, geometry.contentWidth)
    }

    func selectFocusedPage(monitor: MonitorInfo, workspaceIndex: Int) {
        guard let context = workspaceContext(monitorID: monitor.id, index: workspaceIndex) else { return }
        let workspace = context.workspace
        guard let focused = focusedWindowID,
            let location = tiledAssignment(of: focused),
            location.monitor == monitor.id, location.index == workspaceIndex
        else { return }
        guard focused != workspace.state.focused else { return }
        workspace.state.focused = focused
        if isLayoutPin(focused) { return }
        guard let position = findWindow(focused, in: workspace.state) else { return }
        let columns = workspace.state.columns
        if workspace.state.pageGroups.isEmpty, !columns.isEmpty, !catalog.hasSizeConstraints(in: columns) {
            let area = tilingArea(for: monitor)
            let tilingWidth = area.width
            let count = columns.count
            let visible = visibleColumns(on: monitor.id)
            let policy = LayoutPolicy(visibleColumns: visible)
            let pageColumns = min(count, visible)
            let gap = max(config.innerGap, 0)
            let gapFraction = tilingWidth > 0 ? gap / tilingWidth : 0
            let fraction = pageColumns <= 1
                ? 1.0
                : (1.0 - gapFraction * Double(pageColumns - 1)) / Double(pageColumns)
            let colWidth = tilingWidth * fraction
            let stride = colWidth + gap
            let contentWidth = Double(count) * colWidth + Double(count - 1) * gap
            let focusedX = Double(position.column) * stride
            let leftOfPage = focusedX < workspace.state.viewport
            let rightOfPage = focusedX + colWidth > workspace.state.viewport + tilingWidth
            let page: DisplayedPage?
            if leftOfPage || rightOfPage {
                page = Model.pageForColumn(
                    workspace.state,
                    policy: policy,
                    column: position.column,
                    direction: rightOfPage ? 1 : -1
                )
            } else {
                let epsilon = 1e-6
                let minEdge = workspace.state.viewport + epsilon
                let maxEdge = workspace.state.viewport + tilingWidth - epsilon
                var firstHit = -1
                var hitCount = 0
                for c in 0..<count where !columns[c].isEmpty {
                    let cx = Double(c) * stride
                    if cx + colWidth > minEdge && cx < maxEdge {
                        if hitCount == 0 { firstHit = c }
                        hitCount += 1
                    }
                }
                if hitCount >= visible {
                    page = DisplayedPage(anchorWindow: columns[firstHit][0], columnCount: visible)
                } else {
                    page = nil
                }
            }
            if page == nil, workspace.state.displayedPage != nil { return }
            workspace.state.displayedPage = page
            Model.normalizeDisplayedPage(&workspace.state, policy: policy)
            if let validPage = workspace.state.displayedPage {
                for c in 0..<count {
                    if columns[c].contains(validPage.anchorWindow) {
                        workspace.state.viewport = Model.clampViewport(Double(c) * stride, contentWidth, tilingWidth)
                        break
                    }
                }
            }
            return
        }
        let geometry = layoutGeometry(workspace.state, monitor: monitor)
        guard let focusedBox = geometry.boxes[focused] else { return }
        let tilingWidth = tilingArea(for: monitor).width
        let leftOfPage = focusedBox.x < workspace.state.viewport
        let rightOfPage = focusedBox.x + focusedBox.width
            > workspace.state.viewport + tilingWidth
        let page = (leftOfPage || rightOfPage)
            ? Model.pageForColumn(
                workspace.state,
                policy: modelPolicy(on: monitor.id),
                column: position.column,
                direction: rightOfPage ? 1 : -1
            )
            : Model.pageAtViewport(
                workspace.state,
                policy: modelPolicy(on: monitor.id),
                geometry: geometry,
                viewport: workspace.state.viewport,
                areaWidth: tilingWidth,
                direction: 0
            )
        if page == nil, workspace.state.displayedPage != nil { return }
        if let selected = selectPage(page, workspace: workspace, monitor: monitor) {
            workspace.state.viewport = Model.clampViewport(selected.anchor, selected.contentWidth, tilingWidth)
        }
    }

    func revealFocused(monitorID: MonitorId) {
        guard !hasActiveTransition(on: monitorID) else {
            deferred.reveals.insert(monitorID)
            return
        }
        let index = store.activeWorkspaceIndex(for: monitorID)
        guard let monitor = store.monitor(with: monitorID),
            let workspace = store.activeWorkspace(for: monitorID),
            let focused = focusedWindowID,
            let position = findWindow(focused, in: workspace.state)
        else { return }
        if isLayoutPin(focused) { return }
        let geometry = layoutGeometry(workspace.state, monitor: monitor)
        guard let focusedBox = geometry.boxes[focused] else { return }
        let tilingWidth = tilingArea(for: monitor).width
        let leftOfPage = focusedBox.x < workspace.state.viewport
        let rightOfPage = focusedBox.x + focusedBox.width
            > workspace.state.viewport + tilingWidth
        guard leftOfPage || rightOfPage else { return }
        let page = Model.pageForColumn(
            workspace.state,
            policy: modelPolicy(on: monitorID),
            column: position.column,
            direction: rightOfPage ? 1 : -1
        )
        guard let selected = selectPage(page, workspace: workspace, monitor: monitor) else { return }
        let target = Model.clampViewport(selected.anchor, selected.contentWidth, tilingWidth)
        guard abs(target - workspace.state.viewport) > 0.5 else { return }
        store.workspaces(for: monitorID)[index].state.viewport = target
        relayout(monitor: monitor, animated: transitionsAnimate)
    }

    package static func panFocusTarget(
        focused: WindowId?,
        visibleOrder: [WindowId],
        pageAnchor: WindowId?,
        focusedIsPanel: Bool = false
    ) -> WindowId? {
        func anchorOrFirst() -> WindowId? {
            if let pageAnchor, visibleOrder.contains(pageAnchor) { return pageAnchor }
            return visibleOrder.first
        }
        guard let focused else { return anchorOrFirst() }
        if focusedIsPanel { return nil }
        guard !visibleOrder.contains(focused) else { return nil }
        return anchorOrFirst()
    }

    package static func panFocusHandoffNeeded(replacement: WindowId, focused: WindowId?) -> Bool {
        replacement != focused
    }
}

extension Engine {
    func closeSuccessors(on monitorID: MonitorId, excluding id: WindowId) -> [WindowId] {
        guard let monitor = store.monitor(with: monitorID),
            let workspace = store.activeWorkspace(for: monitorID) else { return [] }
        let boxes = resolveTargetBoxes(monitor: monitor, workspaceIndex: store.activeWorkspaceIndex(for: monitorID))
        let candidates = [workspace.state.focused].compactMap { $0 }
            + workspace.floating.keys.sorted() + workspace.state.columns.flatMap { $0 }
        return candidates.filter { candidate in
            guard candidate != id, let record = catalog.records[candidate], canPublish(record, to: monitorID),
                let frame = workspace.floating[candidate] ?? boxes[candidate] else { return false }
            return Engine.selectionIsVisible(frame, area: tilingArea(for: monitor), monitors: store.monitors, parker: parker)
        }
    }

    /// Who is frontmost is AppKit's to say, and AppKit answers on the main thread: the command
    /// arrives on the socket's queue, so every read of it happens on the main thread. (Dec 18)
    ///
    /// When the closed window is the application's last remaining window across both the kernel
    /// catalog (all workspaces/displays) and the application's own AX window list — or when the
    /// frontmost regular application already has zero windows — terminate the application gracefully
    /// instead of leaving a windowless process behind. Keep-alive processes (such as Finder) and
    /// applications whose AX window list cannot be read fall back to pressing the close button.
    public func closeFocusedWindow() {
        let ports = self.ports
        DispatchQueue.main.async { [weak self] in
            guard let self, let pid = platform.frontmostPID, pid != Self.ownPID else { return }
            ports.writer.lane(for: pid).async { [weak self] in
                let focusedID = ports.platform.focusedWindowID(ofApplication: pid)
                let appWindowIDs = ports.platform.applicationWindowIDs(ofApplication: pid)
                DispatchQueue.main.async {
                    guard let self, self.platform.frontmostPID == pid else { return }
                    if let id = focusedID {
                        let hasOtherCatalogWindows = self.catalog.records.values.contains {
                            $0.pid == pid && $0.windowID != id
                        }
                        let isLastWindow: Bool = {
                            guard !hasOtherCatalogWindows, let appWindowIDs else { return false }
                            return appWindowIDs.subtracting([id]).isEmpty
                        }()
                        let shouldTerminate =
                            isLastWindow && self.platform.canTerminateOnLastWindowClose(pid: pid)

                        self.focusArbiter.beginClose(id)
                        self.commit(at: .command)
                        guard self.platform.frontmostPID == pid else {
                            self.focusArbiter.cancelClose(id)
                            return
                        }
                        ports.writer.lane(for: pid).async { [weak self] in
                            if shouldTerminate, ports.writer.terminate(pid: pid) {
                                return
                            }
                            guard ports.writer.pressClose(windowID: id, of: pid) else {
                                DispatchQueue.main.async { self?.focusArbiter.cancelClose(id) }
                                return
                            }
                        }
                    } else {
                        let hasCatalogWindows = self.catalog.records.values.contains { $0.pid == pid }
                        guard !hasCatalogWindows,
                            let appWindowIDs, appWindowIDs.isEmpty,
                            self.platform.canTerminateOnLastWindowClose(pid: pid)
                        else { return }
                        ports.writer.lane(for: pid).async {
                            _ = ports.writer.terminate(pid: pid)
                        }
                    }
                }
            }
        }
    }
}

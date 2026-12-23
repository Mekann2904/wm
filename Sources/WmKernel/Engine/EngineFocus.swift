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

    @discardableResult
    public func focusWindow(at point: Point) -> WindowId? {
        defer { commit(at: .command) }
        func bail(_ why: String) -> WindowId? {
            if followMouseBails.shouldLog(why, at: clock()) {
                Trace.log("follow-mouse bail \(why) point=(\(Int(point.x)),\(Int(point.y)))")
            }
            return nil
        }
        guard let monitor = store.monitor(at: point) else { return bail("no-monitor") }
        guard !overviewOpen(on: monitor.id) else { return bail("overview") }
        guard !hasActiveTransition(on: monitor.id) else { return bail("slide") }
        // The region's hover selection is not follow-mouse over a window: it keeps working
        // while the grid is off, as a click does.
        if region.regionContains(point) {
            if let id = region.regionReservation?.selected,
                id != focusedWindowID,
                catalog.records[id] != nil
            {
                guard !Engine.followMouseBlocked(
                    point: point, target: id, surfaces: platform.onScreenSurfacesFrontToBack(), ownPID: Int(getpid())
                ) else { return nil }
                _ = requestFocus(id)
            }
            return nil
        }
        guard store.activeWorkspace(for: monitor.id)?.grid.isOn == true else { return bail("grid-off") }
        if let overlayFrame = layoutExtension?.interactionFrame(), overlayFrame.contains(point) {
            return nil
        }
        let index = store.activeWorkspaceIndex(for: monitor.id)
        guard store.workspaces(for: monitor.id).indices.contains(index) else { return nil }
        if let pin = layoutPin(monitor: monitor.id, workspaceIndex: index) {
            return bail(pin.solitary ? "zen-or-retreat" : "maximized")
        }
        if store.workspaces(for: monitor.id)[index].overlayRetreat {
            return bail("zen-or-retreat")
        }
        let key = followMouseKey(for: monitor)
        if followMouseProbe?.point == point, followMouseProbe?.key == key { return nil }
        let context = followMouseContext(
            key: key, monitor: monitor, index: index,
            columns: store.workspaces(for: monitor.id)[index].state.columns)
        let target = Engine.window(at: point, context: context)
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
                ownPid: getpid()
            )
        else {
            followMouseProbe = (point, key)
            return bail(context.boxes.isEmpty ? "no-boxes" : "no-target")
        }
        if followMouseBlocked(point: point, target: target, key: key) { return bail("popup-blocked") }
        Trace.log("follow-mouse focus id=\(target) point=(\(Int(point.x)),\(Int(point.y)))")
        followMouseBails.reset()
        guard requestFocus(target).didApply else { return bail("rejected-focus") }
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
            var region: AnyHashable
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

        package struct FollowMouseContext {
            let floating: [(id: WindowId, frame: Box)]
            package let boxes: [(id: WindowId, box: Box)]

            init(floating: [(id: WindowId, frame: Box)], boxes: [(id: WindowId, box: Box)]) {
                // The first containing float wins, so overlapping floats resolve in a fixed order.
                self.floating = floating.sorted { $0.id < $1.id }
                self.boxes = boxes
            }
        }

        package static func followMouseContext(
            columns: [[WindowId]],
            layoutBoxes: [WindowId: Box],
            tilingArea: Box,
            floating: [(id: WindowId, frame: Box)]
        ) -> FollowMouseContext {
            FollowMouseContext(
                floating: floating,
                boxes: followMouseBoxes(columns: columns, layoutBoxes: layoutBoxes, tilingArea: tilingArea)
            )
        }

        /// The workspace members' boxes that show within the tiling area, lowest id first.
        package static func followMouseBoxes(
            columns: [[WindowId]],
            layoutBoxes: [WindowId: Box],
            tilingArea: Box
        ) -> [(id: WindowId, box: Box)] {
            let members = Set(columns.flatMap { $0 })
            return layoutBoxes
                .filter { members.contains($0.key) && $0.value.visibleWithinWidth(of: tilingArea) }
                .map { (id: $0.key, box: $0.value) }
                .sorted { $0.id < $1.id }
        }
    }

    func followMouseKey(for monitor: MonitorInfo) -> EngineFocusSupport.FollowMouseKey {
        EngineFocusSupport.FollowMouseKey(
            monitor: monitor.id,
            layoutGeneration: layoutGeneration,
            frameEvidence: frameEvidenceVersion,
            workspaceRouting: store.workspaceRouting(),
            region: region.regionFocusKey
        )
    }

    /// The context a pointer event picks its target from. The layout boxes are memoised under
    /// the probe key; the floating frames are read on every event, because a float moves with
    /// no layout change and no frame-evidence bump.
    func followMouseContext(
        key: EngineFocusSupport.FollowMouseKey,
        monitor: MonitorInfo,
        index: Int,
        columns: [[WindowId]]
    ) -> EngineFocusSupport.FollowMouseContext {
        let boxes: [(id: WindowId, box: Box)]
        if let memo = followMouseMemo, memo.key == key {
            boxes = memo.boxes
        } else {
            boxes = EngineFocusSupport.followMouseBoxes(
                columns: columns, layoutBoxes: lastLayoutBoxes, tilingArea: tilingArea(for: monitor))
            followMouseMemo = (key, boxes)
        }
        let context = EngineFocusSupport.FollowMouseContext(
            floating: activeFloating(in: monitor, index: index), boxes: boxes)
        return context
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
    package func requestFocus(_ id: WindowId) -> MutationOutcome {
        validateTopologyBeforeMutation()
        let requestedLocation = assignment(of: id)
        let target = requestedLocation.flatMap { location in
            layoutPin(monitor: location.monitor, workspaceIndex: location.index)?.window
        } ?? id
        guard let record = catalog.records[target],
            !((activeSpaceID != nil || !spaceOfDisplay.isEmpty) && record.spaceID == nil && record.offScreen)
        else { return .unchanged }
        if let refusal = publicationRefusal(record) { return commandOutcome(refusal) }
        let location = assignment(of: target)
        if let location, let refusal = windowRefusal(record, on: location.monitor) {
            return commandOutcome(refusal)
        }
        if region.regionWindow(target), let monitor = region.regionReservation?.monitor,
            let refusal = windowRefusal(record, on: monitor) { return commandOutcome(refusal) }
        if let monitor = spaceMonitor(for: record)?.id { noteInput(on: monitor) }
        focusedWindowID = target
        if let location, let context = workspaceContext(monitorID: location.monitor, index: location.index) {
            context.workspace.state.focused = target
        }
        focusArbiter.focus(record)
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
        if let id = region.regionHoverTarget(at: point) { return id }
        guard let monitor = store.monitor(at: point) else { return nil }
        let index = store.activeWorkspaceIndex(for: monitor.id)
        guard let workspace = workspaceContext(monitorID: monitor.id, index: index)?.workspace else { return nil }
        if let pin = layoutPin(monitor: monitor.id, workspaceIndex: index)?.window { return pin }
        if workspace.overlayRetreat { return nil }
        let context = followMouseContext(
            key: followMouseKey(for: monitor), monitor: monitor, index: index,
            columns: workspace.state.columns)
        guard let id = Engine.window(at: point, context: context) else { return nil }
        if let box = lastLayoutBoxes[id], parker.isParked(box, monitors: store.monitors) {
            return nil
        }
        return id
    }

    func activeFloating(in monitor: MonitorInfo, index: Int) -> [(id: WindowId, frame: Box)] {
        floatingPlacements()
            .filter { $0.value.monitor == monitor.id && ($0.value.index == index || $0.value.index == -1) }
            .compactMap { entry in
                guard let record = catalog.records[entry.key] else { return nil }
                return (id: entry.key, frame: record.frame)
            }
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
        if let memo = followMouseBlocker, memo.key == key, memo.surface.frame.contains(point),
            clock() - memo.at < Engine.followMouseBlockerTTL
        {
            return true
        }
        guard let blocker = Engine.followMouseBlocker(
            point: point, target: target, surfaces: platform.onScreenSurfacesFrontToBack(), ownPID: Int(getpid())
        ) else { return false }
        followMouseBlocker = (key, blocker, clock())
        return true
    }

    package static func window(
        at point: Point,
        floating: [(id: WindowId, frame: Box)],
        boxes: [WindowId: Box]
    ) -> WindowId? {
        floating.lazy.filter { $0.frame.contains(point) }.map(\.id).min()
            ?? boxes.lazy.filter { $0.value.contains(point) }.map(\.key).min()
    }

    package static func window(at point: Point, context: EngineFocusSupport.FollowMouseContext) -> WindowId? {
        for entry in context.floating where entry.frame.contains(point) {
            return entry.id
        }
        for entry in context.boxes where entry.box.contains(point) {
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
    public func closeFocusedWindow() {
        let ports = self.ports
        DispatchQueue.main.async { [weak self] in
            guard let self, let pid = platform.frontmostPID, pid != getpid() else { return }
            ports.writer.lane(for: pid).async {
                guard let id = ports.platform.focusedWindowID(ofApplication: pid) else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.platform.frontmostPID == pid else { return }
                    self.focusArbiter.beginClose(id)
                    self.commit(at: .command)
                    guard self.platform.frontmostPID == pid else {
                        self.focusArbiter.cancelClose(id)
                        return
                    }
                    ports.writer.lane(for: pid).async {
                        guard ports.writer.pressClose(windowID: id, of: pid) else {
                            DispatchQueue.main.async { [weak self] in self?.focusArbiter.cancelClose(id) }
                            return
                        }
                    }
                }
            }
        }
    }
}

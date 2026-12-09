import AppKit
import ApplicationServices
import Foundation

extension Engine {
    public enum FocusDirection {
        case left, right, up, down
    }

    func acknowledgeFocusReport(
        _ id: WindowId,
        acknowledgeWorkspace: Bool,
        reveal: Bool
    ) {
        validateTopologyBeforeMutation()
        if let record = catalog.records[id], !canPublish(record) {
            Trace.log("focus report discarded foreign id=\(id) tag=\(record.spaceID.map(String.init) ?? "nil") active=\(activeSpaceID.map(String.init) ?? "nil")")
            if let monitor = spaceMonitor(for: record)?.id { focusArbiter.discardIntent(on: monitor) }
            FocusController.cancelPendingFocus(windowIDs: [id])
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
        focusWindow(at: point, surfaces: AXKernel.onScreenSurfacesFrontToBack)
    }

    @discardableResult
    func focusWindow(
        at point: Point,
        surfaces: () -> [AXKernel.ScreenSurface],
        frontmostPid: (() -> pid_t?)? = nil
    ) -> WindowId? {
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
        // The side panel's hover selection is not follow-mouse over a window: it keeps working
        // while the grid is off, as a click does.
        if panelContains(point) {
            if let id = panelSelectedWindow(),
                id != focusedWindowID,
                catalog.records[id] != nil
            {
                guard !Engine.followMouseBlocked(
                    point: point, target: id, surfaces: surfaces(), ownPID: Int(getpid())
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
        let key = EngineFocusSupport.FollowMouseKey(
            monitor: monitor.id,
            layoutGeneration: layoutGeneration,
            frameEvidence: frameEvidenceVersion,
            workspaceRouting: {
                var fold = 0
                for monitor in store.monitors {
                    fold = fold * 1_024 + store.activeWorkspaceIndex(for: monitor.id) + 1
                }
                return fold
            }(),
            panelOpen: panel?.open ?? false,
            panelSelected: panelSelectedWindow(),
            panelMaximized: panelMaximized,
            panelLaunchPending: panelLaunchPending,
            panelRecoveryInFlight: panelContentSince != nil
        )
        if followMouseProbe?.point == point, followMouseProbe?.key == key { return nil }
        let context: EngineFocusSupport.FollowMouseContext
        if let memo = followMouseMemo, memo.key == key {
            context = memo.context
        } else {
            context = EngineFocusSupport.followMouseContext(
                columns: store.workspaces(for: monitor.id)[index].state.columns,
                layoutBoxes: lastLayoutBoxes,
                tilingArea: tilingArea(for: monitor),
                floating: activeFloating(in: monitor, index: index)
            )
            followMouseMemo = (key, context)
        }
        let target = Engine.window(at: point, context: context)
        let record = target.flatMap { catalog.records[$0] }
        // Who is frontmost only decides whether the window that already holds the focus
        // takes it back, so a fresh target never pays for the Launch Services read.
        let frontPid: pid_t?
        if let target, target == focusedWindowID {
            if let frontmostPid {
                frontPid = frontmostPid()
            } else {
                frontPid = currentFrontmostPid()
            }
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
        if Engine.followMouseBlocked(
            point: point,
            target: target,
            surfaces: surfaces(),
            ownPID: Int(getpid())
        ) {
            return bail("popup-blocked")
        }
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

    enum EngineFocusSupport {
        struct FollowMouseKey: Equatable {
            var monitor: MonitorId
            var layoutGeneration: UInt
            var frameEvidence: UInt
            var workspaceRouting: Int
            var panelOpen: Bool
            var panelSelected: WindowId?
            var panelMaximized: Bool
            var panelLaunchPending: Bool
            var panelRecoveryInFlight: Bool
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

        struct FollowMouseContext {
            let floating: [(id: WindowId, frame: Box)]
            let boxes: [(id: WindowId, box: Box)]
        }

        static func followMouseContext(
            columns: [[WindowId]],
            layoutBoxes: [WindowId: Box],
            tilingArea: Box,
            floating: [(id: WindowId, frame: Box)]
        ) -> FollowMouseContext {
            let members = Set(columns.flatMap { $0 })
            let boxes = layoutBoxes
                .filter { members.contains($0.key) && $0.value.visibleWithinWidth(of: tilingArea) }
                .map { (id: $0.key, box: $0.value) }
                .sorted { $0.id < $1.id }
            return FollowMouseContext(floating: floating.sorted { $0.id < $1.id }, boxes: boxes)
        }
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

    func inputMonitorID() -> MonitorId {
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
    func requestFocus(_ id: WindowId) -> MutationOutcome {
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
        if isPanelWindow(target), let monitor = panelMonitor(),
            let refusal = windowRefusal(record, on: monitor.id) { return commandOutcome(refusal) }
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

    func ringHoverTarget(at point: Point?) -> WindowId? {
        guard let point else { return nil }
        if panelContains(point), let id = panelSelectedWindow() { return id }
        guard let monitor = store.monitor(at: point) else { return nil }
        let index = store.activeWorkspaceIndex(for: monitor.id)
        guard let workspace = workspaceContext(monitorID: monitor.id, index: index)?.workspace else { return nil }
        if let pin = layoutPin(monitor: monitor.id, workspaceIndex: index)?.window { return pin }
        if workspace.overlayRetreat { return nil }
        let members = Set(workspace.state.columns.flatMap { $0 })
        let visibleBoxes = lastLayoutBoxes.filter { id, box in
            members.contains(id) && box.visibleWithinWidth(of: tilingArea(for: monitor))
        }
        guard
            let id = Engine.window(
                at: point,
                floating: activeFloating(in: monitor, index: index),
                boxes: visibleBoxes
            )
        else { return nil }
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

    func panelContains(_ point: Point) -> Bool {
        guard let state = panel, state.open,
            let id = state.windows[state.selected],
            let record = catalog.records[id],
            let monitor = panelMonitor()
        else { return false }
        return panelShownFrame(for: monitor).contains(point)
            || record.frame.contains(point)
    }

    func pointerOverShownPanel() -> Bool {
        guard let point = pointerLocation() else { return false }
        return panelContains(point)
    }

    static func followMouseBlocked(
        point: Point,
        target: WindowId,
        surfaces: [AXKernel.ScreenSurface],
        ownPID: Int
    ) -> Bool {
        for surface in surfaces {
            if surface.id == target { return false }
            if surface.pid == ownPID { continue }
            if surface.layer < 0 { continue }
            guard surface.frame.contains(point) else { continue }
            return true
        }
        return false
    }

    static func window(
        at point: Point,
        floating: [(id: WindowId, frame: Box)],
        boxes: [WindowId: Box]
    ) -> WindowId? {
        for entry in floating.sorted(by: { $0.id < $1.id }) where entry.frame.contains(point) {
            return entry.id
        }
        for id in boxes.keys.sorted() where boxes[id]!.contains(point) {
            return id
        }
        return nil
    }

    static func window(at point: Point, context: EngineFocusSupport.FollowMouseContext) -> WindowId? {
        for entry in context.floating where entry.frame.contains(point) {
            return entry.id
        }
        for entry in context.boxes where entry.box.contains(point) {
            return entry.id
        }
        return nil
    }

    func selectPage(
        _ page: DisplayedPage?,
        workspace: Workspace,
        monitor: MonitorInfo
    ) -> Double? {
        if let index = store.index(ofWorkspace: workspace.id, for: monitor.id) {
            setDisplayedPage(page, on: monitor.id, index: index)
        }
        guard let page = workspace.state.displayedPage else { return nil }
        let geometry = layoutGeometry(workspace.state, monitor: monitor)
        return geometry.boxes[page.anchorWindow]?.x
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
        if let target = selectPage(page, workspace: workspace, monitor: monitor) {
            let selectedGeometry = layoutGeometry(workspace.state, monitor: monitor)
            workspace.state.viewport = Model.clampViewport(
                target,
                selectedGeometry.contentWidth,
                tilingWidth
            )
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
        guard let pageTarget = selectPage(page, workspace: workspace, monitor: monitor) else { return }
        let selectedGeometry = layoutGeometry(workspace.state, monitor: monitor)
        let target = Model.clampViewport(
            pageTarget,
            selectedGeometry.contentWidth,
            tilingWidth
        )
        guard abs(target - workspace.state.viewport) > 0.5 else { return }
        store.workspaces(for: monitorID)[index].state.viewport = target
        relayout(monitor: monitor, animated: transitionsAnimate)
    }

    static func panFocusTarget(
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

    static func panFocusHandoffNeeded(replacement: WindowId, focused: WindowId?) -> Bool {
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

    public func closeFocusedWindow() {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != getpid() else { return }
        let lane = AXKernel.lane(for: pid)
        lane.async { [weak self] in
            let app = AXUIElementCreateApplication(pid)
            AXKernel.applyMessagingTimeout(app)
            guard let window = AXKernel.elementValue(app, kAXFocusedWindowAttribute as String),
                let id = AXKernel.windowIDIfWindow(window),
                let button = AXKernel.elementValue(window, kAXCloseButtonAttribute as String)
            else { return }
            DispatchQueue.main.async {
                guard let self, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                self.focusArbiter.beginClose(id)
                self.commit(at: .command)
                lane.async { [weak self] in
                    guard FocusController.focusedWindow(of: app) == id,
                        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                        AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
                    else {
                        DispatchQueue.main.async { self?.focusArbiter.cancelClose(id) }
                        return
                    }
                }
            }
        }
    }
}

import Foundation

extension Engine {
    public enum GridTarget {
        case toggle
        case on
        case off

        /// The three words `wm grid` takes. Nil for anything else.
        public static func parse(_ arguments: [String]) -> GridTarget? {
            switch arguments.first {
            case nil, "toggle": return .toggle
            case "on": return .on
            case "off": return .off
            default: return nil
            }
        }
    }

    /// How a window joins a workspace. A window that floats for its own reason (its class, a user
    /// choice, a write failure) floats in every workspace. Otherwise the workspace decides: a
    /// column when its grid is on, a float at the frame it arrived with when its grid is off.
    enum Seat: Equatable {
        case column
        case floating
    }

    static func seat(for record: WindowRecord, in workspace: Workspace) -> Seat {
        if record.classification == .floatingTracked { return .floating }
        if record.tilingMode == .userFloating || record.tilingMode == .writeFailureFloating {
            return .floating
        }
        return workspace.grid.isOn ? .column : .floating
    }

    /// The step a column the page parked comes on screen by: the nearest one this far in from the
    /// edge it was parked toward, each column further away one more step toward the centre.
    static let fanStep: Double = 32

    /// How much of a free window off the grid stays on the display, so it can be dragged back.
    static let floatingDragStrip: Double = 24

    /// Where every member of a layout sits once its grid turns off. A window of a column the page
    /// shows keeps the frame it was written at. A window of a column the page parks comes on screen
    /// from the edge its column was parked toward, keeping the size and the vertical place its
    /// column gives it. Pure.
    static func gridOffLanding(
        columns: [[WindowId]],
        onPage: [WindowId: Box],
        offPage: [WindowId: Box],
        area: Box
    ) -> [WindowId: Box] {
        let centre = area.x + area.width / 2
        var landing: [WindowId: Box] = [:]
        var parked: [(boxes: [(id: WindowId, box: Box)], leftward: Bool)] = []
        for column in columns {
            for id in column {
                if let kept = onPage[id] { landing[id] = kept }
            }
            let boxes = column.compactMap { id in offPage[id].map { (id: id, box: $0) } }
            guard let nearest = boxes.first else { continue }
            parked.append((boxes, nearest.box.x + nearest.box.width / 2 < centre))
        }
        // A column is ranked by how near the page it is, not by where it sits in column
        // order: the ones before the page are numbered from it outward, so the last of them
        // is the nearest.
        let leftwardCount = parked.filter { $0.leftward }.count
        var fromLeft = 0
        var fromRight = 0
        for column in parked {
            let rank: Int
            if column.leftward {
                fromLeft += 1
                rank = leftwardCount - fromLeft + 1
            } else {
                fromRight += 1
                rank = fromRight
            }
            let step = fanStep * Double(rank)
            for entry in column.boxes {
                let x = column.leftward
                    ? area.x + step
                    : area.x + area.width - entry.box.width - step
                landing[entry.id] = Box(
                    x: x, y: entry.box.y, width: entry.box.width, height: entry.box.height
                ).clamped(into: area)
            }
        }
        return landing
    }

    /// `wm grid`. Turns the grid of the active workspace on a display off or on.
    @discardableResult
    public func setGrid(_ target: GridTarget, monitorID: MonitorId?) -> MutationOutcome {
        validateTopologyBeforeMutation()
        let id = monitorID ?? inputMonitorID()
        guard !suspendedDisplays.contains(id) else { return commit(.refusedSuspended(id)) }
        guard let monitor = store.monitor(with: id),
            let workspace = store.activeWorkspace(for: id)
        else { return commit(.unchanged) }
        let turningOff: Bool
        switch target {
        case .toggle: turningOff = workspace.grid.isOn
        case .on: turningOff = false
        case .off: turningOff = true
        }
        let alreadyTurned = turningOff ? !workspace.grid.isOn : workspace.grid.isOn
        guard !alreadyTurned else { return commit(.unchanged) }
        guard !gestureInFlight(in: workspace) else { return commit(.unchanged) }
        transitionExtension?.landCover(on: id)
        let panState = work(on: id).pan
        if panState.pending { flushPanSettle(on: id) }
        guard !slideInFlight(on: id) else { return commit(.unchanged) }
        if workspace.overlayRetreat {
            layoutExtension?.overlayDismissed()
            workspace.overlayRetreat = false
        }
        noteInput(on: id)
        if turningOff {
            turnGridOff(monitor: monitor, workspace: workspace)
        } else {
            turnGridOn(monitor: monitor, workspace: workspace)
        }
        return commit(.applied)
    }

    func gestureInFlight(in workspace: Workspace) -> Bool {
        let members = workspace.state.columns.flatMap { $0 }
            + Array(workspace.floating.keys)
            + (workspace.grid.kept?.columns.flatMap { $0 } ?? [])
        return members.contains { changes.isDragging($0) || changes.isResizing($0) }
    }

    func turnGridOff(monitor: MonitorInfo, workspace: Workspace) {
        guard workspace.grid.isOn,
            let index = store.index(ofWorkspace: workspace.id, for: monitor.id)
        else { return }
        releaseLayoutPins(monitor: monitor.id, workspaceIndex: index)
        let area = tilingArea(for: monitor)
        let resolved = resolveTargets(monitor: monitor, workspaceIndex: index)
        let geometry = layoutGeometry(workspace.state, monitor: monitor)
        let columns = workspace.state.columns
        let members = columns.flatMap { $0 }
        var onPage: [WindowId: Box] = [:]
        var offPage: [WindowId: Box] = [:]
        for id in members {
            guard let box = resolved.boxes[id] else { continue }
            if resolved.parked.contains(id), let columnBox = geometry.boxes[id] {
                offPage[id] = Engine.alignBoxPreservingSize(
                    Box(
                        x: columnBox.x + area.x - workspace.state.viewport,
                        y: columnBox.y + area.y,
                        width: columnBox.width,
                        height: columnBox.height
                    )
                )
            } else {
                onPage[id] = box
            }
        }
        let landing = Engine.gridOffLanding(
            columns: columns, onPage: onPage, offPage: offPage, area: area)
        for id in members {
            guard let record = catalog.records[id] else {
                // The file restored this window as a column and its record has not arrived. The
                // reason waits in both tables: one floats the late record, the other places the
                // window in the file this workspace saves before it does.
                deferred.tilingModeRestores[id] = .gridOffFloating
                deferred.floatingRestores[id] = .gridOffFloating
                continue
            }
            record.tilingMode = .gridOffFloating
        }
        var floated = WorkspaceState()
        floated.focused = workspace.state.focused
        workspace.grid = .off(kept: workspace.state)
        workspace.state = floated
        for (id, box) in landing {
            workspace.floating[id] = box
        }
        relayout(monitor: monitor, animated: false)
        raiseLanded(members.filter { offPage[$0] != nil }, landing: landing, area: area)
    }

    /// The order to raise the windows a landing brought on screen, back to front: the column
    /// nearest the page last, so it is on top, each column further away below it. How far a
    /// frame sits from the edge of the tiling area it landed against is how near the page its
    /// column is, on either side. Pure.
    static func landedRaiseOrder(_ landing: [WindowId: Box], area: Box) -> [WindowId] {
        let centre = area.x + area.width / 2
        func inset(_ box: Box) -> Double {
            box.x + box.width / 2 < centre
                ? box.x - area.x
                : area.x + area.width - box.x - box.width
        }
        return landing.sorted { left, right in
            let leftInset = inset(left.value)
            let rightInset = inset(right.value)
            return leftInset == rightInset ? left.key < right.key : leftInset > rightInset
        }.map(\.key)
    }

    /// Raises the windows that came on screen back to front, so the nearest column is on top.
    private func raiseLanded(_ ids: [WindowId], landing: [WindowId: Box], area: Box) {
        let cameOnScreen = Set(ids)
        raise(
            Engine.landedRaiseOrder(
                landing.filter { cameOnScreen.contains($0.key) }, area: area)
        )
    }

    func turnGridOn(monitor: MonitorInfo, workspace: Workspace) {
        guard case .off(let kept) = workspace.grid else { return }
        let policy = modelPolicy(on: monitor.id)
        let floats = workspace.floating
        let keptIds = kept.columns.flatMap { $0 }
        let keptSet = Set(keptIds)
        let returning = keptIds.filter { floats[$0] != nil }
        let newcomers = floats.keys
            .filter { id in
                guard !keptSet.contains(id) else { return false }
                let reason = deferred.tilingModeRestores[id] ?? catalog.records[id]?.tilingMode
                return reason == .gridOffFloating
            }
            .sorted { left, right in
                let leftBox = floats[left] ?? Box()
                let rightBox = floats[right] ?? Box()
                if abs(leftBox.x - rightBox.x) > 0.5 { return leftBox.x < rightBox.x }
                if abs(leftBox.y - rightBox.y) > 0.5 { return leftBox.y < rightBox.y }
                return left < right
            }
        var restored = kept
        _ = Model.reconcile(&restored, returning + newcomers, policy: policy)
        let columns = Set(restored.columns.flatMap { $0 })
        let candidate: WindowId?
        if newcomers.isEmpty {
            candidate = focusedWindowID.flatMap { returning.contains($0) ? $0 : nil } ?? kept.focused
        } else {
            candidate = workspace.state.focused.flatMap { newcomers.contains($0) ? $0 : nil }
                ?? newcomers.first
        }
        // The focus can be on a free window the toggle never made a column. The returned layout
        // then focuses its first column, as every other repair of a layout does.
        restored.focused = candidate.flatMap { columns.contains($0) ? $0 : nil }
            ?? restored.columns.first?.first
        for id in returning + newcomers {
            // A column of the returned layout is no longer a restored float, so no record that
            // arrives late may be floated by the file that named it one.
            catalog.records[id]?.tilingMode = .tiled
            deferred.tilingModeRestores[id] = nil
            deferred.floatingRestores[id] = nil
            workspace.floating[id] = nil
        }
        workspace.state = restored
        workspace.grid = .on
        if !newcomers.isEmpty, let shown = restored.focused,
            let column = restored.columns.firstIndex(where: { $0.contains(shown) }),
            let page = Model.pageForColumn(restored, policy: policy, column: column, direction: 1),
            let target = selectPage(page, workspace: workspace, monitor: monitor)
        {
            let geometry = layoutGeometry(workspace.state, monitor: monitor)
            workspace.state.viewport = Model.clampViewport(
                target, geometry.contentWidth, tilingArea(for: monitor).width)
        }
        if !newcomers.isEmpty, let shown = restored.focused, focusedWindowID != shown {
            _ = requestFocus(shown)
        }
        relayout(monitor: monitor, animated: false)
    }

    /// The one way a window joins a workspace whose grid is off: the frame is stored, the record
    /// says why it floats, and the frame is written when the workspace shows.
    func acceptFloatingArrival(
        _ record: WindowRecord,
        to monitor: MonitorInfo,
        workspace: Workspace,
        frame: Box
    ) {
        let landed = landFree(record, in: workspace, on: monitor, frame: frame)
        applyFrame(record.windowID, landed, on: monitor.id)
    }

    /// A window that joins `workspace` as a free window: it keeps the reason it floated, unless
    /// it was a column until now, and it sits where `floatLanding` lets it. Nothing is written:
    /// an arrival into a workspace that is not showing waits for the publication of it.
    @discardableResult
    func landFree(
        _ record: WindowRecord,
        in workspace: Workspace,
        on monitor: MonitorInfo,
        frame: Box
    ) -> Box {
        record.tilingMode = Engine.floatingMode(for: record)
        let landed = floatLanding(frame, of: workspace, on: monitor)
        workspace.floating[record.windowID] = landed
        return landed
    }

    /// The reason a window floats after it becomes a free window: its own, if it already had one
    /// (its class, a user's choice, a write failure), else the grid it landed in. Pure.
    static func floatingMode(for record: WindowRecord) -> TilingMode {
        record.classification == .tiled && record.tilingMode == .tiled
            ? .gridOffFloating : record.tilingMode
    }

    /// The frame a window arrives with, moved from the display it was observed on to `monitor`.
    func arrivedFrame(_ record: WindowRecord, on monitor: MonitorInfo) -> Box {
        let origin = observedWindowMonitor(record)?.frame ?? monitor.frame
        return Box(
            x: record.frame.x + monitor.frame.x - origin.x,
            y: record.frame.y + monitor.frame.y - origin.y,
            width: record.frame.width,
            height: record.frame.height
        )
    }

    /// Where a floating window of `workspace` may sit on `monitor`.
    func floatLanding(_ frame: Box, of workspace: Workspace, on monitor: MonitorInfo) -> Box {
        guard !workspace.grid.isOn else { return frame.clamped(into: tilingArea(for: monitor)) }
        return frame.hangingInside(monitor.frame, strip: Engine.floatingDragStrip)
    }

    /// An app that moves or resizes its own float off the grid is the user moving it: the observed
    /// frame is what the window keeps, so it is stored and nothing is written back.
    func saveFloatingFrame(_ record: WindowRecord) {
        let id = record.windowID
        guard let location = floatingAssignments[id], location.index >= 0,
            let context = workspaceContext(monitorID: location.monitor, index: location.index),
            case .off = context.workspace.grid
        else { return }
        context.workspace.floating[id] = record.frame
        lastApplied[id] = record.frame
    }
}

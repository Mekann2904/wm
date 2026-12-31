import Foundation
import WmCore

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
    package enum Seat: Equatable {
        case column
        case floating
    }

    package static func seat(for record: WindowRecord, in workspace: Workspace) -> Seat {
        if record.classification == .floatingTracked { return .floating }
        if record.tilingMode == .userFloating || record.tilingMode == .writeFailureFloating {
            return .floating
        }
        return workspace.grid.isOn ? .column : .floating
    }

    /// How far one window of a cascade sits right and down from the one before it.
    package static let cascadeStep: Double = 32

    /// The share of the tiling area each window of a cascade takes.
    package static let cascadeFraction: Double = 0.6

    /// How much of a free window off the grid stays on the display, so it can be dragged back.
    package static let floatingDragStrip: Double = 24

    /// The order a cascade stacks the members in, back to front: column order, each column top to
    /// bottom, with the focused window last so it is on top and fully visible. Pure.
    package static func cascadeOrder(members: [[WindowId]], focused: WindowId?) -> [WindowId] {
        var order = members.flatMap { $0 }
        if let focused, let index = order.firstIndex(of: focused) {
            order.remove(at: index)
            order.append(focused)
        }
        return order
    }

    /// Where every member of a layout sits once its grid turns off: one size for all of them,
    /// stacked from the top-left toward the bottom-right so every title bar stays visible, and
    /// centred in the tiling area. A stack too wide or too tall for the area closes its step to
    /// the largest whole number of points that fits. Pure.
    package static func gridOffCascade(
        members: [[WindowId]],
        focused: WindowId?,
        area: Box
    ) -> [WindowId: Box] {
        let order = cascadeOrder(members: members, focused: focused)
        guard !order.isEmpty else { return [:] }
        let width = (area.width * cascadeFraction).rounded()
        let height = (area.height * cascadeFraction).rounded()
        let gaps = Double(order.count - 1)
        let widthStep = gaps > 0 ? ((area.width - width) / gaps).rounded(.down) : 0
        let heightStep = gaps > 0 ? ((area.height - height) / gaps).rounded(.down) : 0
        let step = max(0, min(cascadeStep, min(widthStep, heightStep)))
        let originX = area.x + (area.width - width - step * gaps) / 2
        let originY = area.y + (area.height - height - step * gaps) / 2
        var landing: [WindowId: Box] = [:]
        for (slot, id) in order.enumerated() {
            let offset = step * Double(slot)
            landing[id] = alignBoxPreservingSize(
                Box(x: originX + offset, y: originY + offset, width: width, height: height)
            ).clamped(into: area)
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
        guard !hasActiveTransition(on: id) else { return commit(.unchanged) }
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
        let members = workspace.state.columns
        let order = Engine.cascadeOrder(members: members, focused: workspace.state.focused)
        let landing = Engine.gridOffCascade(
            members: members, focused: workspace.state.focused, area: tilingArea(for: monitor))
        for id in order {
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
            workspace.floating[id] = catalog.records[id]?.fittingTile(box) ?? box
        }
        relayout(monitor: monitor, animated: false)
        raiseInOrder(order)
    }

    func turnGridOn(monitor: MonitorInfo, workspace: Workspace) {
        guard case .off(let kept) = workspace.grid,
            let index = store.index(ofWorkspace: workspace.id, for: monitor.id)
        else { return }
        // A pinned free window is a returning window: the pin ends before the columns come back,
        // so the returned layout publishes whole and the free frame waits for the next toggle.
        releaseLayoutPins(monitor: monitor.id, workspaceIndex: index)
        let policy = modelPolicy(on: monitor.id)
        let floats = workspace.floating
        let keptIds = kept.columns.flatMap { $0 }
        let keptSet = Set(keptIds)
        let returning = keptIds.filter { floats[$0] != nil }
        let newcomers = floats.keys
            .filter { id in
                guard !keptSet.contains(id) else { return false }
                guard let record = catalog.records[id] else {
                    return deferred.tilingModeRestores[id] == .gridOffFloating
                }
                // A class float is a column in no workspace, whatever reason the file stamped on it.
                guard record.classification == .tiled else { return false }
                return (deferred.tilingModeRestores[id] ?? record.tilingMode) == .gridOffFloating
            }
            .sorted { left, right in
                let leftBox = floats[left] ?? Box()
                let rightBox = floats[right] ?? Box()
                if leftBox.x != rightBox.x { return leftBox.x < rightBox.x }
                if leftBox.y != rightBox.y { return leftBox.y < rightBox.y }
                return left < right
            }
        for id in floats.keys where !keptSet.contains(id) && !newcomers.contains(id) {
            // It stays a float by its own reason, not by a grid that is on.
            guard let record = catalog.records[id], record.classification != .tiled else { continue }
            record.tilingMode = .userFloating
            deferred.tilingModeRestores[id] = nil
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
            let selected = selectPage(page, workspace: workspace, monitor: monitor)
        {
            workspace.state.viewport = Model.clampViewport(
                selected.anchor, selected.contentWidth, tilingArea(for: monitor).width)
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
    /// frame is what the window keeps, so it is stored and nothing is written back. A pin wrote
    /// the frame the app moved, so a window a pin settles keeps the free frame it returns to.
    package func saveFloatingFrame(_ record: WindowRecord) {
        let id = record.windowID
        guard let location = floatingAssignment(of: id), location.index >= 0,
            let context = workspaceContext(monitorID: location.monitor, index: location.index),
            case .off = context.workspace.grid
        else { return }
        // A pin settles its own free windows: the pinned one takes the provider's frame and a
        // solitary pin parks the rest. The app moved a frame the engine wrote, not the free frame
        // the workspace keeps, and the reconcile writes the pin's frame back on the window.
        let pin = layoutPin(monitor: location.monitor, workspaceIndex: location.index)
        guard pin?.window != id, pin?.solitary != true else { return }
        context.workspace.floating[id] = record.frame
        appliedBoxes[id] = record.frame
        noteDecoration(.changed)
    }
}

import Foundation

extension Engine {
    func maximizedWindow(monitorID: MonitorId, workspaceIndex: Int) -> WindowId? {
        guard let context = workspaceContext(monitorID: monitorID, index: workspaceIndex) else {
            return nil
        }
        guard let id = context.workspace.maximized else { return nil }
        if (catalog.records[id] == nil && catalog.windowServerIDs?.contains(id) == false)
            || !context.workspace.state.columns.contains(where: { $0.contains(id) })
        {
            context.workspace.maximized = nil
            return nil
        }
        return id
    }

    func maximizedContentBox(monitor: MonitorInfo, viewport: Double) -> Box {
        let area = tilingArea(for: monitor)
        return Box(x: viewport, y: 0, width: area.width, height: area.height)
    }

    public func toggleMaximize() {
        defer { commit(at: .command) }
        alignInputFocusToPointer()
        if focusedWindowID.map({ isPanelWindow($0) }) == true {
            togglePanelMaximize()
            return
        }
        if zenWindow(
            monitorID: focusedMonitorID(),
            workspaceIndex: store.activeWorkspaceIndex(for: focusedMonitorID())
        ) != nil {
            toggleZenMaximize()
            return
        }
        guard let focused = focusedWindowID,
            let location = assignments[focused],
            let context = workspaceContext(monitorID: location.monitor, index: location.index)
        else { return }
        setMaximize(on: context.workspace.maximized != focused, context: context, focused: focused)
    }

    public func setMaximize(on: Bool) {
        defer { commit(at: .command) }
        alignInputFocusToPointer()
        if focusedWindowID.map({ isPanelWindow($0) }) == true {
            if on != panelMaximized { togglePanelMaximize() }
            return
        }
        if zenWindow(
            monitorID: focusedMonitorID(),
            workspaceIndex: store.activeWorkspaceIndex(for: focusedMonitorID())
        ) != nil {
            setZenMaximize(on: on)
            return
        }
        guard let focused = focusedWindowID,
            let location = assignments[focused],
            let context = workspaceContext(monitorID: location.monitor, index: location.index)
        else { return }
        setMaximize(on: on, context: context, focused: focused)
    }

    private func setMaximize(
        on: Bool,
        context: (monitor: MonitorInfo, workspace: Workspace),
        focused: WindowId
    ) {
        let workspace = context.workspace
        if on {
            guard workspace.maximized != focused else { return }
            workspace.maximized = focused
        } else {
            guard workspace.maximized != nil else { return }
            workspace.maximized = nil
        }
        noteInput(on: context.monitor.id)
        relayout(monitor: context.monitor, animated: transitionsAnimate)
        if on {
            _ = requestFocus(focused)
        }
        Trace.log("maximize id=\(focused) on=\(on)")
    }
}

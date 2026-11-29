import Foundation

extension Engine {
    public func toggleMaximize() {
        defer { commit(at: .command) }
        alignInputFocusToPointer()
        if focusedWindowID.map({ isPanelWindow($0) }) == true {
            togglePanelMaximize()
            return
        }
        guard let focused = focusedWindowID,
            let location = assignments[focused],
            let context = workspaceContext(monitorID: location.monitor, index: location.index)
        else { return }
        if let pin = layoutOverridePin(in: context)?.pin, pin.solitary || pin.window == focused {
            _ = setLayoutPinFill(.toggle, monitor: location.monitor, workspaceIndex: location.index)
            noteInput(on: context.monitor.id)
            relayout(monitor: context.monitor, animated: transitionsAnimate)
            return
        }
        setMaximize(on: context.workspace.maximized != focused, context: context, focused: focused)
    }

    public func setMaximize(on: Bool) {
        defer { commit(at: .command) }
        alignInputFocusToPointer()
        if focusedWindowID.map({ isPanelWindow($0) }) == true {
            if on != panelMaximized { togglePanelMaximize() }
            return
        }
        guard let focused = focusedWindowID,
            let location = assignments[focused],
            let context = workspaceContext(monitorID: location.monitor, index: location.index)
        else { return }
        if let pin = layoutOverridePin(in: context)?.pin, pin.solitary {
            _ = setLayoutPinFill(on ? .on : .off, monitor: location.monitor, workspaceIndex: location.index)
            noteInput(on: context.monitor.id)
            relayout(monitor: context.monitor, animated: transitionsAnimate)
            return
        }
        setMaximize(on: on, context: context, focused: focused)
    }

    func setMaximize(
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

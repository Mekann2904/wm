import ApplicationServices
import Foundation

extension Engine {
    static func zenTargetBox(area: Box, widthFraction: Double) -> Box {
        let width = max(1, (area.width * widthFraction).rounded())
        return Box(
            x: (area.x + (area.width - width) / 2).rounded(),
            y: area.y.rounded(),
            width: width,
            height: max(1, area.height.rounded())
        )
    }

    public func zenArea(for monitor: MonitorInfo) -> Box {
        monitor.workArea.insetBy(max(config.outerGap, 0))
    }

    func raisePanelAboveZen() {
        guard let monitor = panelMonitor(),
            let state = panel,
            state.open,
            let id = state.windows[state.selected],
            let record = catalog.records[id],
            let pin = layoutPin(monitor: monitor.id, workspaceIndex: store.activeWorkspaceIndex(for: monitor.id)),
            pin.solitary
        else { return }
        AXKernel.lane(for: record.pid).async {
            AXUIElementPerformAction(record.element, kAXRaiseAction as CFString)
        }
    }

    @discardableResult
    public func setZen(on: Bool) -> Bool {
        defer { commit(at: .command) }
        guard let focused = focusedWindowID,
            let location = assignments[focused],
            let context = workspaceContext(monitorID: location.monitor, index: location.index)
        else { return on ? false : clearZenAnywhere() }
        if on {
            guard context.workspace.zen != focused else { return true }
            context.workspace.zen = focused
            context.workspace.zenMaximized = false
            releaseLayoutPins(monitor: context.monitor.id, workspaceIndex: location.index, except: zenPinsEntry)
            if panel?.open == true {
                _ = setPanel(.off)
            }
        } else {
            guard context.workspace.zen != nil else { return clearZenAnywhere() }
            context.workspace.zen = nil
            context.workspace.zenMaximized = false
        }
        noteInput(on: context.monitor.id)
        relayout(monitor: context.monitor, animated: transitionsAnimate)
        Trace.log("zen id=\(String(describing: context.workspace.zen)) on=\(on)")
        return true
    }

    var zenPinsEntry: any LayoutOverride {
        pins.providers.first { $0 is WorkspaceZenPins }!
    }

    /// Asks the provider of the workspace's pin to take `id` as a click selected
    /// it there; false when the workspace has no pin or the provider did not act.
    @discardableResult
    func layoutPinSelected(_ id: WindowId, monitor: MonitorId, workspaceIndex: Int) -> Bool {
        guard let context = workspaceContext(monitorID: monitor, index: workspaceIndex),
            let effective = layoutOverridePin(in: context)
        else { return false }
        return effective.provider.selected(
            id, pin: effective.pin, in: context.workspace, monitor: context.monitor)
    }

    func interpretExternalSelection(_ id: WindowId, location: (monitor: MonitorId, index: Int)) -> Bool {
        let workspaces = store.workspaces(for: location.monitor)
        guard workspaces.indices.contains(location.index) else { return false }
        let activeIndex = store.activeWorkspaceIndex(for: location.monitor)
        guard workspaces.indices.contains(activeIndex) else { return false }

        func swapIntoPin() {
            guard layoutPinSelected(id, monitor: location.monitor, workspaceIndex: location.index),
                let monitor = store.monitor(with: location.monitor)
            else { return }
            noteInput(on: monitor.id)
            relayout(monitor: monitor, animated: transitionsAnimate)
        }
        if location.index != activeIndex {
            workspaces[location.index].state.focused = id
            switchWorkspace(monitorID: location.monitor, toIndex: location.index)
            swapIntoPin()
            return true
        }
        if let monitor = store.monitor(with: location.monitor),
            layoutOverridePin(in: (monitor, workspaces[location.index]))?.pin.solitary == true
        {
            workspaces[location.index].state.focused = id
            swapIntoPin()
            return true
        }
        if !focusReportIsVisible(id) {
            revealFocused(monitorID: location.monitor)
            return true
        }
        return false
    }

    static func selectionIsVisible(
        _ frame: Box,
        area: Box,
        monitors: [MonitorInfo],
        parker: Parker
    ) -> Bool {
        if parker.isParked(frame, monitors: monitors) { return false }
        let left = max(frame.x, area.x)
        let top = max(frame.y, area.y)
        let right = min(frame.x + frame.width, area.x + area.width)
        let bottom = min(frame.y + frame.height, area.y + area.height)
        return right - left >= 24 && bottom - top >= 24
    }

    public func toggleZen() {
        defer { commit(at: .command) }
        var monitorID: MonitorId?
        var workspaceIndex: Int?
        if let focused = focusedWindowID, let location = assignments[focused] {
            monitorID = location.monitor
            workspaceIndex = location.index
        } else {
            let monitor = focusedMonitorID()
            monitorID = monitor
            workspaceIndex = store.activeWorkspaceIndex(for: monitor)
        }
        guard let monitor = monitorID, let index = workspaceIndex,
            store.workspaces(for: monitor).indices.contains(index)
        else { return }
        if let pin = layoutPin(monitor: monitor, workspaceIndex: index), pin.solitary {
            exitZen(monitorID: monitor, workspaceIndex: index)
            noteInput(on: monitor)
            if let info = store.monitor(with: monitor) {
                relayout(monitor: info, animated: transitionsAnimate)
            }
        } else {
            _ = setZen(on: true)
        }
    }

    private func clearZenAnywhere() -> Bool {
        var cleared = false
        for monitor in store.monitors {
            let activeIndex = store.activeWorkspaceIndex(for: monitor.id)
            let workspaces = store.workspaces(for: monitor.id)
            var republishActive = false
            for index in workspaces.indices {
                guard workspaces[index].zen != nil else { continue }
                workspaces[index].zen = nil
                workspaces[index].zenMaximized = false
                if index == activeIndex { republishActive = true }
                cleared = true
            }
            if republishActive {
                relayout(monitor: monitor, animated: transitionsAnimate)
            }
        }
        return cleared
    }

    func exitZen(monitorID: MonitorId, workspaceIndex: Int) {
        guard let context = workspaceContext(monitorID: monitorID, index: workspaceIndex),
            let effective = layoutOverridePin(in: context), effective.pin.solitary
        else { return }
        effective.provider.release(effective.pin, in: context.workspace, monitor: context.monitor)
    }

    public func setZenMaximize(on: Bool) {
        defer { commit(at: .command) }
        let monitorID = focusedMonitorID()
        let index = store.activeWorkspaceIndex(for: monitorID)
        guard let context = workspaceContext(monitorID: monitorID, index: index),
            let pin = layoutOverridePin(in: context)?.pin, pin.solitary,
            context.workspace.zenMaximized != on
        else { return }
        _ = setLayoutPinFill(on ? .on : .off, monitor: monitorID, workspaceIndex: index)
        noteInput(on: monitorID)
        relayout(monitor: context.monitor, animated: transitionsAnimate)
        Trace.log("zen maximize on=\(on)")
    }

    public func toggleZenMaximize() {
        let monitorID = focusedMonitorID()
        let index = store.activeWorkspaceIndex(for: monitorID)
        let maximized = workspaceContext(monitorID: monitorID, index: index)?
            .workspace.zenMaximized ?? false
        setZenMaximize(on: !maximized)
    }

    @discardableResult
    public func swapZenTarget(_ id: WindowId, startIfAbsent: Bool = false) -> Bool {
        defer { commit(at: .command) }
        guard let location = assignments[id],
            let context = workspaceContext(monitorID: location.monitor, index: location.index),
            layoutOverridePin(in: context)?.pin.solitary == true || startIfAbsent
        else { return false }
        guard context.workspace.zen != id else { return true }
        let enteringZen = context.workspace.zen == nil
        if enteringZen, panel?.open == true {
            _ = setPanel(.off)
        }
        context.workspace.zen = id
        releaseLayoutPins(monitor: context.monitor.id, workspaceIndex: location.index, except: zenPinsEntry)
        context.workspace.zenMaximized = false
        noteInput(on: context.monitor.id)
        if focusedWindowID != id {
            focusWindow(id)
        }
        relayout(monitor: context.monitor, animated: transitionsAnimate)
        Trace.log("zen target id=\(id) startIfAbsent=\(startIfAbsent)")
        return true
    }
}

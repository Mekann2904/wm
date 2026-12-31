import Foundation
import WmCore

extension Engine {
    /// A dock the build reserves at a monitor's edge shows above a solitary
    /// pin on the same monitor: the pin covers the columns, not the dock.
    package func raiseReservedRegionAboveSolitaryPin() {
        guard !pins.providers.isEmpty,
            let reservation = region.regionReservation,
            let monitor = store.monitor(with: reservation.monitor),
            let id = reservation.shown,
            let record = catalog.records[id],
            let pin = layoutPin(monitor: monitor.id, workspaceIndex: store.activeWorkspaceIndex(for: monitor.id)),
            pin.solitary
        else { return }
        let writer = ports.writer
        writer.lane(for: record.pid).async {
            _ = writer.raise(record)
        }
    }

    /// Ends every solitary pin on every workspace of every monitor and
    /// relayouts the monitors whose active workspace held one; true when
    /// something ended. No input is noted: a plugin asked on the user's behalf.
    @discardableResult
    package func releaseSolitaryPins() -> Bool {
        var ended = false
        for monitor in store.monitors {
            let activeIndex = store.activeWorkspaceIndex(for: monitor.id)
            let workspaces = store.workspaces(for: monitor.id)
            var republishActive = false
            for index in workspaces.indices {
                guard let context = workspaceContext(monitorID: monitor.id, index: index),
                    let effective = layoutOverridePin(in: context), effective.pin.solitary
                else { continue }
                effective.provider.release(effective.pin, in: context.workspace, monitor: context.monitor)
                ended = true
                if index == activeIndex { republishActive = true }
            }
            if republishActive {
                relayout(monitor: monitor, animated: transitionsAnimate)
            }
        }
        return ended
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

    /// `id` was selected into the active workspace's solitary pin (an overview
    /// click): the provider takes it, the monitor relayouts and `id` is focused.
    @discardableResult
    func selectIntoSolitaryPin(_ id: WindowId, monitor: MonitorId, workspaceIndex: Int) -> Bool {
        guard layoutPinSelected(id, monitor: monitor, workspaceIndex: workspaceIndex),
            let info = store.monitor(with: monitor)
        else { return false }
        noteInput(on: monitor)
        relayout(monitor: info, animated: transitionsAnimate)
        if focusedWindowID != id {
            focusWindow(id)
        }
        return true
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
            // The switch focused the pin's former target before the swap moved the pin: the
            // selection takes the keyboard, as selectIntoSolitaryPin gives it.
            if focusedWindowID != id { focusWindow(id) }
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

    package static func selectionIsVisible(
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
}

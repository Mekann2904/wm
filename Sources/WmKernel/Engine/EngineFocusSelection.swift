import AppKit
import Foundation
import WmCore

extension Engine {
    package func focusReportIsVisible(_ id: WindowId) -> Bool {
        guard let location = assignment(of: id) else { return true }
        if location.index == -1 { return true }
        guard location.index == store.activeWorkspaceIndex(for: location.monitor),
            let context = workspaceContext(monitorID: location.monitor, index: location.index) else { return false }
        let workspace = context.workspace
        let pin = layoutPin(monitor: location.monitor, workspaceIndex: location.index)
        if workspace.floating[id] != nil {
            // A solitary pin parks the other free windows of a workspace whose grid is off, as it
            // parks the other columns, so only the pinned one is a visible window.
            if !workspace.grid.isOn, let pin, pin.solitary { return pin.window == id }
            return true
        }
        if let pin { return pin.window == id }
        if workspace.overlayRetreat { return false }
        let area = tilingArea(for: context.monitor)
        guard let box = layoutGeometry(workspace.state, monitor: context.monitor).boxes[id] else { return false }
        return box.x + box.width > workspace.state.viewport + 1
            && box.x < workspace.state.viewport + area.width - 1
    }

    package func notePointerSelection(at point: Point, systemPicker: Bool,
                              surfaces: () -> [AXKernel.ScreenSurface] = AXKernel.onScreenSurfacesFrontToBack,
                              isSystemPickerPID: (Int) -> Bool = {
                                  NSRunningApplication(processIdentifier: pid_t($0))?.bundleIdentifier == "com.apple.dock"
                              }) {
        let selection: FocusArbiter.Selection?
        if systemPicker {
            selection = .systemPicker
        } else if let surface = surfaces().first(where: {
            $0.pid != Int(getpid()) && $0.layer >= 0 && $0.frame.contains(point)
        }) {
            if isSystemPickerPID(surface.pid) {
                selection = .systemPicker
            } else if catalog.records[surface.id] != nil {
                selection = .window(surface.id)
            } else if surface.layer > 0 {
                selection = .application(pid_t(surface.pid))
            } else {
                selection = nil
            }
        } else {
            selection = nil
        }
        focusArbiter.noteUserInteraction(
            selection: selection, on: store.monitor(at: point, inFrame: true)?.id)
    }

    package func acceptFocusObservation(_ id: WindowId, request: FocusRequest, reveal: Bool) {
        defer { commit(at: .event) }
        guard focusRequestIsCurrent(request, on: focusScope(of: id)) else { return }
        acknowledgeFocusReport(id, acknowledgeWorkspace: true, reveal: reveal)
    }
}

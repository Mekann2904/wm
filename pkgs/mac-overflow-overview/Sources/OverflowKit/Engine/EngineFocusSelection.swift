import AppKit
import Foundation

extension Engine {
    func focusReportIsVisible(_ id: WindowId) -> Bool {
        guard let location = assignment(of: id) else { return true }
        if location.index == -1 { return true }
        guard location.index == store.activeWorkspaceIndex(for: location.monitor),
            let context = workspaceContext(monitorID: location.monitor, index: location.index) else { return false }
        let workspace = context.workspace
        if workspace.floating[id] != nil { return true }
        if let zen = workspace.zen { return zen == id }
        if let maximized = workspace.maximized { return maximized == id }
        if workspace.overlayRetreat { return false }
        let area = tilingArea(for: context.monitor)
        guard let box = layoutGeometry(workspace.state, monitor: context.monitor).boxes[id] else { return false }
        return box.x + box.width > workspace.state.viewport + 1
            && box.x < workspace.state.viewport + area.width - 1
    }

    func notePointerSelection(at point: Point, systemPicker: Bool,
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

    func acceptFocusObservation(_ id: WindowId, request: FocusRequest, reveal: Bool) {
        defer { commit(at: .event) }
        guard focusRequestIsCurrent(request, on: focusScope(of: id)) else { return }
        acknowledgeFocusReport(id, acknowledgeWorkspace: true, reveal: reveal)
    }
}

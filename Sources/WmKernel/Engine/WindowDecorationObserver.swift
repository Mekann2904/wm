import Foundation
import WmCore

package final class WindowDecorationObserver: WindowDecorationObservation {
    private unowned let engine: Engine
    private let platform: any PlatformPort
    private var attached: Bool
    private var handler: ((WindowDecorationEvent) -> Void)?

    package init(engine: Engine, platform: any PlatformPort, attached: Bool = true) {
        self.engine = engine
        self.platform = platform
        self.attached = attached
        if attached { engine.decorationPorts.append(self) }
    }

    package var snapshot: WindowDecorationSnapshot {
        engine.decorationSnapshot()
    }

    package func facts(for id: WindowId?) -> WindowDecorationFacts {
        engine.decorationFacts(for: id)
    }

    package func hoverTarget(at point: Point?) -> WindowId? {
        engine.ringHoverTarget(at: point)
    }

    /// Asks the application. A window list query would first make the window
    /// server commit the daemon's pending transactions, and every thread of
    /// the daemon that touches the window server waits behind it meanwhile,
    /// the glide's own commits included.
    package func windowFrame(_ id: WindowId) -> Box? {
        guard let record = engine.catalog.record(for: id) else { return nil }
        return platform.reportedFrame(of: record)
    }

    package func isParked(_ frame: Box) -> Bool {
        engine.parker.isParked(frame, monitors: engine.store.monitors)
    }

    package func interactionFrame() -> Box? {
        engine.layoutExtension?.interactionFrame()
    }

    package func observe(_ handler: @escaping (WindowDecorationEvent) -> Void) {
        guard attached else { return }
        self.handler = handler
    }

    /// Leaves the engine's ports and forgets its handler; no event reaches the plugin after.
    func detach() {
        attached = false
        engine.decorationPorts.removeAll { $0 === self }
        handler = nil
    }

    fileprivate func send(_ event: WindowDecorationEvent) {
        handler?(event)
    }
}

extension Engine {
    package func noteDecoration(_ event: WindowDecorationEvent) {
        for port in decorationPorts { port.send(event) }
    }

    package func decorationSnapshot() -> WindowDecorationSnapshot {
        let status = region.regionStatus
        return WindowDecorationSnapshot(
            monitors: store.monitors,
            focusedWindowID: focusedWindowID,
            pointer: decorationPointer(),
            overlayOpen: overlay?.isOpen ?? false,
            panelOpen: status?.open ?? false,
            panelSelectedWindow: status?.selected,
            panelMaximized: status?.maximized ?? false,
            layoutGeneration: layoutGeneration,
            layoutBoxes: lastLayoutBoxes,
            workspaceRouting: store.workspaceRouting(),
            writesInFlight: applier.hasPendingWork,
            slideInFlight: slideInFlight,
            slideProxyActive: transitionExtension?.coverActive(on: nil) == true,
            dragActive: changes.hasActiveDrags,
            draggingWindow: changes.armedWindow,
            lastInputActivityAt: lastInputActivityAt
        )
    }

    /// Asked at the ticker's rate for the hovered and the focused window: the placement is
    /// resolved once here, where the facts used to ask each of their pieces for it anew. (Dec 18)
    package func decorationFacts(for id: WindowId?) -> WindowDecorationFacts {
        let record = id.flatMap { catalog.fastRecords[$0] }
        let location = id.flatMap { assignment(of: $0) }
        // The placement names the display; only a window without one is asked where it shows.
        let monitor = location?.monitor ?? record.flatMap { spaceMonitor(for: $0)?.id }
        let slide = monitor.map { slideInFlight(on: $0) } ?? false
        return WindowDecorationFacts(
            isManaged: record != nil,
            overviewOpen: monitor.map { overviewOpen(on: $0) } ?? (overlay?.isOpen ?? false),
            solitary: location.flatMap { layoutPin(monitor: $0.monitor, workspaceIndex: $0.index) }
                .map { $0.window == id && $0.solitary } ?? false,
            focusedIsForeign: id.map { isForeignFocus($0) } ?? false,
            overlayRetreated: location.flatMap { workspaceContext(monitorID: $0.monitor, index: $0.index) }?
                .workspace.overlayRetreat ?? false,
            cornerRadius: cornerRadius(for: id),
            layoutBox: id.flatMap { layoutBoxes[$0] },
            lastAppliedFrame: id.flatMap { appliedBoxes[$0] },
            inFlightAppliedFrame: slide ? id.flatMap { appliedBoxes[$0] } : nil,
            slideInFlight: slide
        )
    }
}

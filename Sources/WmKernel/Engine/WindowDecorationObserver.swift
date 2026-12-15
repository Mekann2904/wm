import Foundation
import WmCore

package final class WindowDecorationObserver: WindowDecorationObservation {
    private unowned let engine: Engine
    private let platform: any PlatformPort
    private var handler: ((WindowDecorationEvent) -> Void)?

    package init(engine: Engine, platform: any PlatformPort) {
        self.engine = engine
        self.platform = platform
        engine.decorationPorts.append(self)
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
        guard let record = engine.catalog.records[id] else { return nil }
        return platform.reportedFrame(of: record)
    }

    package func isParked(_ frame: Box) -> Bool {
        engine.parker.isParked(frame, monitors: engine.store.monitors)
    }

    package func interactionFrame() -> Box? {
        engine.layoutExtension?.interactionFrame()
    }

    package func observe(_ handler: @escaping (WindowDecorationEvent) -> Void) {
        self.handler = handler
    }

    /// Leaves the engine's ports and forgets its handler; no event reaches the plugin after.
    func detach() {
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
            workspaceRouting: decorationWorkspaceRouting(),
            writesInFlight: applier.hasPendingWork,
            slideInFlight: slideInFlight,
            slideProxyActive: transitionExtension?.coverActive(on: nil) == true,
            dragActive: changes.hasActiveDrags,
            draggingWindow: changes.armedWindow,
            lastInputActivityAt: lastInputActivityAt
        )
    }

    package func decorationFacts(for id: WindowId?) -> WindowDecorationFacts {
        let record = id.flatMap { catalog.records[$0] }
        let overviewOpenOnTarget: Bool
        if let record, let monitor = spaceMonitor(for: record)?.id {
            overviewOpenOnTarget = overviewOpen(on: monitor)
        } else {
            overviewOpenOnTarget = overlay?.isOpen ?? false
        }
        return WindowDecorationFacts(
            isManaged: record != nil,
            overviewOpen: overviewOpenOnTarget,
            solitary: id.map { solitaryLayoutPin($0) } ?? false,
            focusedIsForeign: id.map { isForeignFocus($0) } ?? false,
            overlayRetreated: id.map { isOverlayRetreatActive(for: $0) } ?? false,
            cornerRadius: cornerRadius(for: id),
            layoutBox: id.flatMap { lastLayoutBoxes[$0] },
            lastAppliedFrame: id.flatMap { lastAppliedFrame($0) },
            inFlightAppliedFrame: id.flatMap { inFlightAppliedFrame($0) },
            slideInFlight: id.map { slideInFlight(forWindow: $0) } ?? false
        )
    }

    private func decorationWorkspaceRouting() -> Int {
        var fold = 0
        for monitor in store.monitors {
            fold = fold * 1_024 + store.activeWorkspaceIndex(for: monitor.id) + 1
        }
        return fold
    }
}

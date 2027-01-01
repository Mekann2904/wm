import AppKit
import CoreGraphics
import Foundation

import WmCore


extension OverviewCoordinator {
    @discardableResult
    func updatePlacementPreview(id: WindowId, at point: Point, monitorID: MonitorId) -> Bool {
        let previous = placementPreview
        placementPreview = planPlacementPreview(id: id, at: point, monitorID: monitorID)
        if let placementPreview {
            let sameAsPrevious = previous.map { prev in
                prev.destinationMonitor == placementPreview.destinationMonitor
                    && prev.destinationWorkspaceIndex == placementPreview.destinationWorkspaceIndex
                    && Int(prev.previewBox.x) == Int(placementPreview.previewBox.x)
                    && Int(prev.previewBox.y) == Int(placementPreview.previewBox.y)
                    && Int(prev.previewBox.width) == Int(placementPreview.previewBox.width)
                    && Int(prev.previewBox.height) == Int(placementPreview.previewBox.height)
            } ?? false
            if !sameAsPrevious {
                Trace.log(
                    "preview plan id=\(id) dest=\(placementPreview.destinationMonitor):\(placementPreview.destinationWorkspaceIndex) "
                        + "\(Int(placementPreview.previewBox.x))x\(Int(placementPreview.previewBox.y)) "
                        + "\(Int(placementPreview.previewBox.width))x\(Int(placementPreview.previewBox.height))"
                )
                return true
            }
            return false
        } else if previous != nil {
            Trace.log("preview plan cleared id=\(id)")
            return true
        }
        return false
    }

    func clearPlacementPreview() {
        placementPreview = nil
    }

    private func planPlacementPreview(
        id: WindowId,
        at point: Point,
        monitorID: MonitorId
    ) -> PlacementPreview? {
        guard host.records[id] != nil, let origin = host.assignment(of: id) else { return nil }
        guard let slot = resolveSlot(at: point, monitorID: monitorID) else { return nil }
        let ownerID = slot.owner
        guard let owner = monitor(with: ownerID),
            let destination = plans[ownerID]?.workspaces.first(where: { $0.address == slot.address })
        else { return nil }
        let destinationIndex = destination.workspaceIndex
        let contentPoint = slot.contentPoint
        let tiled = (host.records[id]?.isTiled ?? false)

        var sourceState = WorkspaceState()
        var sourceGeometry: Geometry?
        if tiled, let originState = source.workspaceState(monitor: origin.monitor, index: origin.index) {
            sourceState = Model.planRemoval(
                originState,
                id,
                policy: source.modelPolicy(on: origin.monitor)
            )
            if let originMonitor = monitor(with: origin.monitor) {
                sourceGeometry = source.layoutGeometry(sourceState, monitor: originMonitor)
            }
        }

        if !tiled {
            guard let previewBox = source.floatingDropContentBox(
                of: id, monitor: owner, contentPoint: contentPoint, contentWidth: destination.contentWidth
            ) else { return nil }
            return PlacementPreview(
                draggedID: id,
                tiledDrag: false,
                sourceMonitor: origin.monitor,
                sourceWorkspaceIndex: origin.index,
                sourceState: sourceState,
                sourceGeometry: nil,
                destinationMonitor: ownerID,
                destinationWorkspaceIndex: destinationIndex,
                destinationState: WorkspaceState(),
                destinationGeometry: nil,
                previewBox: previewBox
            )
        }

        guard let plannedState = source.planOverviewDrop(
            id: id,
            into: slot.address,
            contentPoint: contentPoint
        ) else { return nil }
        let geometry = source.layoutGeometry(plannedState, monitor: owner)
        guard let previewBox = geometry.boxes[id] else { return nil }

        return PlacementPreview(
            draggedID: id,
            tiledDrag: true,
            sourceMonitor: origin.monitor,
            sourceWorkspaceIndex: origin.index,
            sourceState: sourceState,
            sourceGeometry: sourceGeometry,
            destinationMonitor: ownerID,
            destinationWorkspaceIndex: destinationIndex,
            destinationState: plannedState,
            destinationGeometry: geometry,
            previewBox: previewBox
        )
    }

    static func presentedMonitor(trigger: MonitorId?, available: [MonitorId]) -> MonitorId? {
        if let trigger, available.contains(trigger) { return trigger }
        return available.first
    }

    static func activePreviewDecision(
        pointerOnMonitor: Bool,
        hovered: WindowId?,
        monitorActiveFocused: WindowId?,
        globalFocused: WindowId?
    ) -> WindowId? {
        pointerOnMonitor ? (hovered ?? monitorActiveFocused) : monitorActiveFocused
    }

    func activePreviewID(for monitorID: MonitorId) -> WindowId? {
        activePreviewID(for: monitorID, pointer: host.pointerLocation())
    }

    func activePreviewID(for monitorID: MonitorId, pointer: Point?) -> WindowId? {
        let monitorActiveFocused = source.activeWorkspace(on: monitorID)?.state.focused
        guard let monitor = monitor(with: monitorID),
            let pointer,
            monitor.frame.contains(pointer)
        else {
            return Self.activePreviewDecision(
                pointerOnMonitor: false,
                hovered: nil,
                monitorActiveFocused: monitorActiveFocused,
                globalFocused: host.focusedWindowID
            )
        }
        let local = Point(x: pointer.x - monitor.frame.x, y: pointer.y - monitor.frame.y)
        var hovered: WindowId?
        var hoveredOwner: MonitorId?
        if let slot = resolveSlot(at: local, monitorID: monitorID),
            let plan = plans[slot.owner],
            let workspace = plan.workspaces.first(where: { $0.address == slot.address })
        {
            hoveredOwner = slot.owner
            hovered = windowInWorkspace(at: slot.contentPoint, workspace: workspace)
        }
        let fallback = hoveredOwner.flatMap { source.activeWorkspace(on: $0)?.state.focused }
            ?? monitorActiveFocused
        return Self.activePreviewDecision(
            pointerOnMonitor: true,
            hovered: hovered,
            monitorActiveFocused: fallback,
            globalFocused: host.focusedWindowID
        )
    }

    func resolveSlot(
        at point: Point,
        monitorID: MonitorId
    ) -> (owner: MonitorId, address: WorkspaceAddress, contentPoint: Point)? {
        if monitorID == openMonitorID {
            for slice in sidebarLayout.slices where slice.frame.contains(point) {
                guard let local = OverviewModel.sidebarPointToLocal(point, slice: slice),
                    let hit = hitTest(monitorID: slice.monitor.id, point: local),
                    let plan = plans[slice.monitor.id],
                    plan.workspaces.indices.contains(hit.workspaceIndex)
                else { return nil }
                let workspace = plan.workspaces[hit.workspaceIndex]
                return (slice.monitor.id, workspace.address, hit.contentPoint)
            }
        }
        guard let hit = hitTest(monitorID: monitorID, point: point),
            let plan = plans[monitorID],
            plan.workspaces.indices.contains(hit.workspaceIndex)
        else { return nil }
        let workspace = plan.workspaces[hit.workspaceIndex]
        return (monitorID, workspace.address, hit.contentPoint)
    }

    func hitTest(monitorID: MonitorId, point: Point) -> (workspaceIndex: Int, contentPoint: Point)? {
        guard
            let monitorPlan = plans[monitorID],
            let currentPlan = currentPlan(for: monitorID)
        else { return nil }

        for (index, card) in currentPlan.workspaceCards.enumerated() {
            guard monitorPlan.workspaces.indices.contains(index) else { continue }
            let workspace = monitorPlan.workspaces[index]
            if card.contains(point) {
                if let content = OverviewModel.unmapContentPoint(
                    card,
                    source.tilingArea(for: monitorPlan.monitor).height,
                    workspace.contentWidth,
                    point
                ) {
                    return (index, content)
                }
                return (index, Point())
            }
        }
        return nil
    }

    func windowInWorkspace(at content: Point, workspace: OverviewWorkspace) -> WindowId? {
        for (id, box) in workspace.floatingBoxes where isSelectableFloating(id) {
            if box.contains(content) { return id }
        }
        if let pinned = workspace.pinned,
            let box = workspace.tiledBoxes[pinned],
            box.contains(content)
        {
            return pinned
        }
        for (id, box) in workspace.tiledBoxes where box.contains(content) {
            return id
        }
        return nil
    }

    func window(at point: Point, monitorID: MonitorId) -> WindowId? {
        guard let slot = resolveSlot(at: point, monitorID: monitorID),
            let plan = plans[slot.owner],
            let workspace = plan.workspaces.first(where: { $0.address == slot.address })
        else { return nil }
        return windowInWorkspace(at: slot.contentPoint, workspace: workspace)
    }

    func drop(id: WindowId, at point: Point, monitorID: MonitorId) {
        Trace.log("overview drop begin id=\(id) point=(\(Int(point.x)),\(Int(point.y)))")
        clearPlacementPreview()
        guard let slot = resolveSlot(at: point, monitorID: monitorID) else { return }
        source.overviewDrop(id: id, into: slot.address, contentPoint: slot.contentPoint)
        rebuildPlans()
        lastPlansSignature = plansSignature()
        lastRefreshFingerprint = currentRefreshFingerprint()
        redrawAll()
        Trace.log("overview drop end id=\(id)")
    }
}

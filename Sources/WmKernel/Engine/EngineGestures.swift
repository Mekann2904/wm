import Foundation
import WmCore

extension Engine {
    package func dragPreview(id: WindowId, at address: WorkspaceAddress) {
        let monitorID = address.monitor
        guard let record = catalog.records[id], record.isTiled,
            let workspaceIndex = store.index(ofWorkspace: address.workspaceID, for: monitorID),
            let context = workspaceContext(monitorID: monitorID, index: workspaceIndex)
        else { return }
        guard !hasActiveTransition(on: monitorID) else {
            // The pointer may hold still through the transition: the last slot is no longer shown.
            clearDropTarget()
            return
        }
        if isLayoutPin(id) { return }
        let monitor = context.monitor
        let workspace = context.workspace
        let lifted = !engineHasWindow(id, in: workspace.state)
        guard !lifted else {
            updateDropIndicator(id: id, monitor: monitor)
            return
        }
        workspace.state = Model.planRemoval(workspace.state, id, policy: modelPolicy(on: monitorID))

        let resolved = resolveTargets(monitor: monitor, workspaceIndex: workspaceIndex, pinViewport: true)
        for (wid, box) in resolved.boxes where wid != id {
            if catalog.records[wid] != nil {
                applyFrame(wid, box, on: monitor.id)
            }
        }
        updateDropIndicator(id: id, monitor: monitor, preview: (workspaceIndex, resolved))
    }


    package func applyUserResize(id: WindowId, live: Bool) {
        guard let record = catalog.records[id] else { return }
        guard record.isTiled else {
            if !live { saveFloatingFrame(record) }
            return
        }
        guard let location = tiledAssignment(of: id)
        else { return }
        guard let context = workspaceContext(monitorID: location.monitor, index: location.index)
        else { return }
        let monitor = context.monitor
        func snapBack() {
            if !live { relayout(monitor: monitor, animated: false) }
        }
        if isLayoutPin(id) {
            snapBack()
            return
        }
        let workspace = context.workspace
        guard let cell = findWindow(id, in: workspace.state),
            let expected = resolveTargetBoxes(monitor: monitor, workspaceIndex: location.index)[id]
        else {
            snapBack()
            return
        }
        let actual = record.frame
        func dominantEdge(_ a: (index: Int, delta: Double), _ b: (index: Int, delta: Double)) -> (index: Int, delta: Double)? {
            let winner = abs(a.delta) >= abs(b.delta) ? a : b
            return abs(winner.delta) >= 1 ? winner : nil
        }
        let horizontal = dominantEdge(
            (0, actual.x - expected.x),
            (1, actual.x + actual.width - (expected.x + expected.width))
        )
        let vertical = dominantEdge(
            (2, actual.y - expected.y),
            (3, actual.y + actual.height - (expected.y + expected.height))
        )
        guard horizontal != nil || vertical != nil else {
            if live { Trace.log("resize live-skip reason=subpixel edges=\(actual.x-expected.x),\(actual.y-expected.y),\(actual.x+actual.width-(expected.x+expected.width)),\(actual.y+actual.height-(expected.y+expected.height))") }
            snapBack()
            return
        }

        let area = tilingArea(for: monitor)
        let regionRoute = horizontal?.index == 1
            && region.regionReservation.map { $0.reserves && $0.monitor == monitor.id } == true
            && abs(expected.x + expected.width - (area.x + area.width)) < 2

        var splitApplied = false
        if vertical != nil || (horizontal != nil && !regionRoute) {
            let before = layoutGeometry(workspace.state, monitor: monitor)
            let ungrouped = workspace.state.pageGroups
            let nextGroup = workspace.state.nextGroupId
            defer {
                // A drag on an outer edge changes no split: the group it minted is not the user's.
                if !splitApplied && !live { workspace.state.pageGroups = ungrouped; workspace.state.nextGroupId = nextGroup }
            }
            guard let groupID = Model.groupVisiblePage(
                &workspace.state,
                policy: modelPolicy(on: monitor.id),
                geometry: before,
                viewport: workspace.state.viewport,
                areaWidth: area.width
            ), let group = workspace.state.pageGroups.first(where: { $0.id == groupID })
            else {
                if regionRoute, let horizontal {
                    region.boundaryResized(on: monitor, delta: horizontal.delta, live: live)
                    return
                }
                snapBack()
                return
            }
            let localColumn = cell.column - group.firstColumn
            if let horizontal, !regionRoute {
                splitApplied = Model.resizeGroupBoundary(
                    &workspace.state,
                    group: groupID,
                    horizontal: true,
                    localColumn: localColumn,
                    boundary: horizontal.index == 0 ? localColumn - 1 : localColumn,
                    deltaPixels: horizontal.delta,
                    area: area,
                    gap: config.innerGap,
                    snap: !live
                ) || splitApplied
            }
            if let vertical {
                splitApplied = Model.resizeGroupBoundary(
                    &workspace.state,
                    group: groupID,
                    horizontal: false,
                    localColumn: localColumn,
                    boundary: vertical.index == 2 ? cell.slot - 1 : cell.slot,
                    deltaPixels: vertical.delta,
                    area: area,
                    gap: config.innerGap,
                    snap: !live
                ) || splitApplied
            }
            if splitApplied, let anchor = workspace.state.columns[group.firstColumn].first {
                setDisplayedPage(
                    DisplayedPage(anchorWindow: anchor, columnCount: group.columnShares.count),
                    on: location.monitor,
                    index: location.index
                )
            }
        }

        if regionRoute, let horizontal {
            region.boundaryResized(on: monitor, delta: horizontal.delta, live: live)
            return
        }
        if live {
            guard splitApplied else {
                Trace.log("resize live-skip reason=no-split horizontal=\(horizontal.map(\.delta) ?? 0) vertical=\(vertical.map(\.delta) ?? 0) regionRoute=\(regionRoute)")
                return
            }
            let previewBoxes = resolveTargetBoxes(
                monitor: monitor,
                workspaceIndex: location.index,
                pinViewport: true
            )
            for (wid, box) in previewBoxes where wid != id {
                if catalog.records[wid] != nil {
                    _ = dispatchFrame(id: wid, frame: box, on: monitor.id)
                }
            }
        } else {
            relayout(monitor: monitor, animated: false)
        }
    }

    package func dropJudgingPoint(id _: WindowId) -> Point? {
        pointerLocation()
    }

    /// `preview`, when given, is the workspace the drag preview just resolved on `monitor`: the
    /// indicator judges against it instead of laying the same workspace out again (Dec 18).
    private func updateDropIndicator(
        id: WindowId,
        monitor: MonitorInfo,
        preview: (workspaceIndex: Int, resolved: ResolvedTargets)? = nil
    ) {
        guard let point = dropJudgingPoint(id: id) else {
            clearDropTarget()
            return
        }
        guard let record = catalog.records[id],
            let destination = store.monitor(at: point),
            let target = userPlacementTarget(for: record, to: destination, from: monitor.id) else {
            clearDropTarget()
            return
        }
        // The target's display is named apart from the parameter (Dec 19): a `monitor` of the same
        // name shadowed the display the preview was resolved on, and a preview of another display's
        // workspace of the same index was judged for this one.
        let targetMonitor = target.monitor
        let workspace = target.workspace
        let context = dropPlanContext(
            monitor: targetMonitor,
            workspaceIndex: target.workspaceIndex,
            pinViewport: true,
            resolved: preview.flatMap {
                $0.workspaceIndex == target.workspaceIndex && target.monitor.id == monitor.id ? $0.resolved : nil
            }
        )
        guard let planned = Model.planMove(
            workspace.state,
            id,
            context.targets,
            context.contentPoint(point),
            dropArea: context.dropArea,
            policy: modelPolicy(on: targetMonitor.id)
        ) else {
            Trace.log("indicator id=\(id) judged=(\(point.x),\(point.y)) → invalid (hidden)")
            clearDropTarget()
            return
        }
        let geometry = layoutGeometry(planned, monitor: targetMonitor)
        guard let slot = geometry.boxes[id] else {
            clearDropTarget()
            return
        }
        let viewport = focusedWindowID == id
            ? Engine.projectedDropViewport(
                planned: planned,
                draggedId: id,
                draggedSlot: slot,
                boxes: geometry.boxes,
                contentWidth: geometry.contentWidth,
                currentViewport: context.viewport,
                areaWidth: tilingArea(for: targetMonitor).width,
                policy: modelPolicy(on: targetMonitor.id)
            )
            : context.viewport
        let area = tilingArea(for: targetMonitor)
        let screenSlot = Box(
            x: slot.x + area.x - viewport,
            y: slot.y + area.y,
            width: slot.width,
            height: slot.height
        )
        Trace.log(
            "indicator id=\(id) judged=(\(point.x),\(point.y)) slot=(\(screenSlot.x),\(screenSlot.y),\(screenSlot.width)x\(screenSlot.height)) viewport=\(viewport)"
        )
        reportDropTarget(DropTarget(window: id, monitor: targetMonitor.id, slot: screenSlot))
    }

    package static func projectedDropViewport(
        planned: WorkspaceState,
        draggedId: WindowId,
        draggedSlot: Box,
        boxes: [WindowId: Box],
        contentWidth: Double,
        currentViewport: Double,
        areaWidth: Double,
        policy: LayoutPolicy
    ) -> Double {
        let leftOfPage = draggedSlot.x < currentViewport
        let rightOfPage = draggedSlot.x + draggedSlot.width > currentViewport + areaWidth
        guard leftOfPage || rightOfPage,
            let column = planned.columns.firstIndex(where: { $0.contains(draggedId) })
        else { return currentViewport }
        let page = Model.pageForColumn(
            planned,
            policy: policy,
            column: column,
            direction: rightOfPage ? 1 : -1
        )
        guard let page, let anchorX = boxes[page.anchorWindow]?.x else { return currentViewport }
        return Model.clampViewport(anchorX, contentWidth, areaWidth)
    }

    private func engineHasWindow(_ id: WindowId, in state: WorkspaceState) -> Bool {
        state.columns.contains { $0.contains(id) }
    }
}

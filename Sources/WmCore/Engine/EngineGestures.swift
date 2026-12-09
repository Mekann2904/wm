import Foundation

extension Engine {
    func dragPreview(id: WindowId, at address: WorkspaceAddress) {
        let monitorID = address.monitor
        guard let record = catalog.records[id], record.isTiled,
            let workspaceIndex = store.index(ofWorkspace: address.workspaceID, for: monitorID),
            let context = workspaceContext(monitorID: monitorID, index: workspaceIndex)
        else { return }
        guard !hasActiveTransition(on: monitorID) else { return }
        if isLayoutPin(id) { return }
        let monitor = context.monitor
        let workspace = context.workspace
        let lifted = !engineHasWindow(id, in: workspace.state)
        if !lifted {
            workspace.state = Model.planRemoval(workspace.state, id, policy: modelPolicy(on: monitorID))
        }

        let previewBoxes = resolveTargetBoxes(monitor: monitor, workspaceIndex: workspaceIndex, pinViewport: true)
        for (wid, box) in previewBoxes where wid != id {
            if catalog.records[wid] != nil {
                applyFrame(wid, box, on: monitor.id)
            }
        }
        updateDropIndicator(id: id, monitor: monitor)
    }


    func applyUserResize(id: WindowId, live: Bool) {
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
        let panelRoute = horizontal?.index == 1
            && panelReservesWidth(on: monitor)
            && abs(expected.x + expected.width - (area.x + area.width)) < 2

        var splitApplied = false
        if vertical != nil || (horizontal != nil && !panelRoute) {
            let before = layoutGeometry(workspace.state, monitor: monitor)
            guard let groupID = Model.groupVisiblePage(
                &workspace.state,
                policy: modelPolicy(on: monitor.id),
                geometry: before,
                viewport: workspace.state.viewport,
                areaWidth: area.width
            ), let group = workspace.state.pageGroups.first(where: { $0.id == groupID })
            else {
                if panelRoute, let horizontal {
                    if live {
                        previewPanelBoundaryResize(delta: horizontal.delta, monitor: monitor)
                    } else {
                        applyPanelBoundaryResize(delta: horizontal.delta, monitor: monitor)
                    }
                    return
                }
                snapBack()
                return
            }
            let localColumn = cell.column - group.firstColumn
            if let horizontal, !panelRoute {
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

        if panelRoute, let horizontal {
            if live {
                previewPanelBoundaryResize(delta: horizontal.delta, monitor: monitor)
            } else {
                applyPanelBoundaryResize(delta: horizontal.delta, monitor: monitor)
            }
            return
        }
        if live {
            guard splitApplied else {
                Trace.log("resize live-skip reason=no-split horizontal=\(horizontal.map(\.delta) ?? 0) vertical=\(vertical.map(\.delta) ?? 0) panelRoute=\(panelRoute)")
                return
            }
            let previewBoxes = resolveTargetBoxes(
                monitor: monitor,
                workspaceIndex: location.index,
                pinViewport: true
            )
            for (wid, box) in previewBoxes where wid != id {
                if catalog.records[wid] != nil {
                    applyFrame(wid, box, on: monitor.id)
                }
            }
        } else {
            relayout(monitor: monitor, animated: false)
        }
    }

    func dropJudgingPoint(id _: WindowId) -> Point? {
        pointerLocation()
    }

    private func updateDropIndicator(
        id: WindowId,
        monitor: MonitorInfo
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
        let monitor = target.monitor
        let workspace = target.workspace
        let context = dropPlanContext(
            monitor: monitor,
            workspaceIndex: target.workspaceIndex,
            pinViewport: true
        )
        guard let planned = Model.planMove(
            workspace.state,
            id,
            context.targets,
            context.contentPoint(point),
            dropArea: context.dropArea,
            policy: modelPolicy(on: monitor.id)
        ) else {
            Trace.log("indicator id=\(id) judged=(\(point.x),\(point.y)) → invalid (hidden)")
            clearDropTarget()
            return
        }
        let geometry = layoutGeometry(planned, monitor: monitor)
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
                areaWidth: tilingArea(for: monitor).width,
                policy: modelPolicy(on: monitor.id)
            )
            : context.viewport
        let area = tilingArea(for: monitor)
        let screenSlot = Box(
            x: slot.x + area.x - viewport,
            y: slot.y + area.y,
            width: slot.width,
            height: slot.height
        )
        Trace.log(
            "indicator id=\(id) judged=(\(point.x),\(point.y)) slot=(\(screenSlot.x),\(screenSlot.y),\(screenSlot.width)x\(screenSlot.height)) viewport=\(viewport)"
        )
        reportDropTarget(DropTarget(window: id, monitor: monitor.id, slot: screenSlot))
    }

    static func projectedDropViewport(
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

import Foundation
import WmCore

extension Engine {
    package func demoteToFloating(_ record: WindowRecord) {
        guard record.classification == .tiled,
            record.tilingMode == .tiled,
            let location = tiledAssignment(of: record.windowID),
            moveToFloating(record, at: location, frame: record.frame, mode: .writeFailureFloating)
        else { return }

        FileHandle.standardError.write(
            Data("[wm] demoted window \(record.windowID) (\(record.ownerName)) to floating after repeated AX write failures\n".utf8)
        )
        if let monitor = store.monitor(with: location.monitor) {
            relayout(monitor: monitor, animated: false)
            if store.activeWorkspaceIndex(for: monitor.id) != location.index {
                applyFrame(record.windowID, parkFrame(for: record, monitor: monitor), on: monitor.id)
            }
        }
        raiseFloatersAboveTiled(after: record)
    }

    public func detachOwnedWindow(_ record: WindowRecord) {
        let tiled = tiledAssignment(of: record.windowID)
        let floating = floatingAssignment(of: record.windowID)
        guard tiled != nil || floating != nil
        else {
            record.tilingMode = .userFloating
            return
        }
        let monitorID = (tiled ?? floating)?.monitor
        // A drag of it that is armed would roll it back into a workspace on cancel or refusal.
        changes.windowRemoved(record.windowID)
        applier.invalidate(record.windowID)
        focusController.cancelPendingFocus(windowIDs: [record.windowID])
        removeWindow(id: record.windowID)
        record.tilingMode = .userFloating
        FileHandle.standardError.write(
            Data("[wm] a plugin claimed window \(record.windowID) (\(record.ownerName)); the window left the workspace model\n".utf8)
        )
        if let monitorID, let monitor = store.monitor(with: monitorID) {
            relayout(monitor: monitor, animated: false)
        }
    }

    /// Asks whether a window that failed too many writes is minimized, and demotes it when it is not.
    /// The answer is weighed when it lands: only the record asked about, still assigned on the context
    /// the ask was made in, still at the limit. A window that left the model is not asked at all.
    func demoteUnlessMinimized(_ record: WindowRecord) {
        let id = record.windowID
        guard let location = assignment(of: id) else { return }
        let epoch = contextEpoch(on: location.monitor)
        let notices = minimizedNotices[id, default: 0]
        platform.isMinimized(record) { [weak self] minimized in
            guard let self,
                let live = self.catalog.records[id], live === record,
                let location = self.assignment(of: id), self.contextEpoch(on: location.monitor) == epoch,
                self.minimizedNotices[id, default: 0] == notices,
                live.writeFailures >= FrameApplier.FailurePolicy.consecutiveFailureLimit
            else { return }
            if minimized {
                live.writeFailures = 0
                live.offScreen = true
                Trace.log("demotion skipped (minimized) id=\(id)")
            } else {
                self.demoteToFloating(live)
            }
        }
    }

    package typealias WindowLocations = WmCore.WindowLocations

    package func tiledAssignment(of id: WindowId) -> (monitor: MonitorId, index: Int)? {
        store.tiledLocation(of: id)
    }

    package func floatingAssignment(of id: WindowId) -> (monitor: MonitorId, index: Int)? {
        if let placement = pinnedPlacements[id] { return (placement.monitor, -1) }
        return store.floatingLocation(of: id)
    }

    package func tiledPlacements() -> WindowLocations {
        var result: WindowLocations = [:]
        result.reserveCapacity(catalog.records.count)
        for monitor in store.monitors {
            let monitorID = monitor.id
            for (index, workspace) in store.workspaces(for: monitorID).enumerated() {
                for column in workspace.state.columns {
                    for id in column { result[id] = (monitorID, index) }
                }
            }
        }
        return result
    }

    package func floatingPlacements() -> WindowLocations {
        #if DEBUG
        placementWalks += 1
        #endif
        var result: WindowLocations = [:]
        if !pinnedPlacements.isEmpty { result.reserveCapacity(pinnedPlacements.count + 4) }
        for monitor in store.monitors {
            let monitorID = monitor.id
            for (index, workspace) in store.workspaces(for: monitorID).enumerated() {
                for id in workspace.floating.keys { result[id] = (monitorID, index) }
            }
        }
        for (id, placement) in pinnedPlacements { result[id] = (placement.monitor, -1) }
        return result
    }

    func fillFastPlacementSnapshot(into map: FlatWindowMap<(monitor: MonitorId, index: Int)>) {
        map.removeAll(keepingCapacity: true)
        if pinnedPlacements.isEmpty {
            for monitor in store.monitors {
                let monitorID = monitor.id
                let workspaces = store.workspaces(for: monitorID)
                for index in 0..<workspaces.count {
                    let workspace = workspaces[index]
                    if !workspace.floating.isEmpty {
                        for id in workspace.floating.keys {
                            map.updateValue((monitorID, index), forKey: id)
                        }
                    }
                    for column in workspace.state.columns {
                        for id in column {
                            map.updateValue((monitorID, index), forKey: id)
                        }
                    }
                }
            }
            return
        }
        for monitor in store.monitors {
            let monitorID = monitor.id
            let workspaces = store.workspaces(for: monitorID)
            for index in 0..<workspaces.count {
                let floating = workspaces[index].floating
                if !floating.isEmpty {
                    for id in floating.keys {
                        map.updateValue((monitorID, index), forKey: id)
                    }
                }
            }
        }
        for (id, placement) in pinnedPlacements {
            map.updateValue((placement.monitor, -1), forKey: id)
        }
        for monitor in store.monitors {
            let monitorID = monitor.id
            let workspaces = store.workspaces(for: monitorID)
            for index in 0..<workspaces.count {
                for column in workspaces[index].state.columns {
                    for id in column {
                        map.updateValue((monitorID, index), forKey: id)
                    }
                }
            }
        }
    }

    func placementSnapshot() -> WindowLocations {
        var result: WindowLocations = [:]
        result.reserveCapacity(catalog.records.count)
        if pinnedPlacements.isEmpty {
            for monitor in store.monitors {
                let monitorID = monitor.id
                let workspaces = store.workspaces(for: monitorID)
                for index in 0..<workspaces.count {
                    let workspace = workspaces[index]
                    if !workspace.floating.isEmpty {
                        for id in workspace.floating.keys { result[id] = (monitorID, index) }
                    }
                    for column in workspace.state.columns {
                        for id in column { result[id] = (monitorID, index) }
                    }
                }
            }
            return result
        }
        for monitor in store.monitors {
            let monitorID = monitor.id
            let workspaces = store.workspaces(for: monitorID)
            for index in 0..<workspaces.count {
                let floating = workspaces[index].floating
                if !floating.isEmpty {
                    for id in floating.keys { result[id] = (monitorID, index) }
                }
            }
        }
        for (id, placement) in pinnedPlacements { result[id] = (placement.monitor, -1) }
        for monitor in store.monitors {
            let monitorID = monitor.id
            let workspaces = store.workspaces(for: monitorID)
            for index in 0..<workspaces.count {
                for column in workspaces[index].state.columns {
                    for id in column { result[id] = (monitorID, index) }
                }
            }
        }
        return result
    }

    public func assignment(of id: WindowId) -> (monitor: MonitorId, index: Int)? {
        assignment(of: id, in: nil)
    }

    package func assignment(of id: WindowId, in locations: WindowLocations?) -> (monitor: MonitorId, index: Int)? {
        if let locations { return locations[id] }
        #if DEBUG
        assignmentWalks += 1
        #endif
        if let location = store.location(of: id) { return location }
        return pinnedPlacements[id].map { ($0.monitor, -1) }
    }

    @discardableResult
    private func moveToFloating(
        _ record: WindowRecord,
        at location: (monitor: MonitorId, index: Int),
        frame: Box,
        mode: TilingMode
    ) -> Bool {
        guard mode != .tiled,
            let assigned = tiledAssignment(of: record.windowID),
            assigned.monitor == location.monitor,
            assigned.index == location.index,
            let context = workspaceContext(monitorID: location.monitor, index: location.index)
        else { return false }

        removeWindow(id: record.windowID)
        record.tilingMode = mode
        context.workspace.floating[record.windowID] = frame
        return true
    }

    func insertWindow(
        _ id: WindowId,
        at point: Point?,
        preferring preferred: MonitorInfo? = nil,
        arrival: Arrival = .fromItsFrame
    ) {
        guard let destination = Engine.insertionDestination(
            point: point,
            preferred: preferred,
            monitors: store.monitors
        ) else { return }
        guard destination.planByPointer,
            let point,
            let workspace = store.activeWorkspace(for: destination.monitor.id)
        else {
            applyInsertion(nil, for: id, monitor: destination.monitor, arrival: arrival)
            return
        }
        let context = dropPlanContext(
            monitor: destination.monitor,
            workspaceIndex: store.activeWorkspaceIndex(for: destination.monitor.id)
        )
        let planned = Model.planInsertion(
            workspace.state, context.targets, context.contentPoint(point), dropArea: context.dropArea
        )
        applyInsertion(planned, for: id, monitor: destination.monitor, arrival: arrival)
    }

    package static func insertionDestination(
        point: Point?,
        preferred: MonitorInfo?,
        monitors: [MonitorInfo]
    ) -> (monitor: MonitorInfo, planByPointer: Bool)? {
        if let preferred {
            let pointerOnHint = point.map { preferred.frame.contains($0) } ?? false
            return (preferred, pointerOnHint)
        }
        guard let monitor = point.flatMap({ pointer in
            monitors.first { $0.workArea.contains(pointer) }
                ?? monitors.first { $0.frame.contains(pointer) }
        }) ?? monitors.first else { return nil }
        return (monitor, point != nil)
    }

    package func applyInsertion(
        _ insertion: Insertion?,
        for id: WindowId,
        monitor: MonitorInfo,
        workspaceIndex: Int? = nil,
        keeping anchor: WindowId? = nil,
        arrival: Arrival = .fromItsFrame
    ) {
        let index = workspaceIndex ?? store.activeWorkspaceIndex(for: monitor.id)
        guard let context = workspaceContext(monitorID: monitor.id, index: index) else { return }
        let workspace = context.workspace
        guard workspace.grid.isOn else {
            guard let record = catalog.records[id] else { return }
            acceptFloatingArrival(
                record, to: monitor, workspace: workspace, frame: arrivedFrame(record, on: monitor))
            return
        }
        insertTile(insertion, for: id, in: workspace, on: monitor, keeping: anchor)
        relayout(
            monitor: monitor,
            animated: transitionsAnimate,
            snap: arrival == .atOnce ? [id] : [],
            opening: arrival == .fromItsOpening ? [id] : []
        )
    }

    func insertTile(
        _ insertion: Insertion?, for id: WindowId, in workspace: Workspace,
        on monitor: MonitorInfo, keeping anchor: WindowId?
    ) {
        let policy = modelPolicy(on: monitor.id)
        let columnsBefore = workspace.state.columns.count
        Model.insert(&workspace.state, id, insertion, policy: policy)
        guard workspace.state.columns.count > columnsBefore,
            let position = findWindow(id, in: workspace.state) else { return }

        let opensThePage: Bool
        if let anchor, let original = findWindow(anchor, in: workspace.state),
            abs(original.column - position.column) == 1 {
            opensThePage = position.column < original.column
        } else {
            let geometry = layoutGeometry(workspace.state, monitor: monitor)
            opensThePage = geometry.boxes[id].map { $0.x <= workspace.state.viewport } ?? false
        }
        let page = Model.pageForColumn(
            workspace.state, policy: policy, column: position.column, direction: opensThePage ? -1 : 1
        )
        if let selected = selectPage(page, workspace: workspace, monitor: monitor) {
            workspace.state.viewport = Model.clampViewport(
                selected.anchor, selected.contentWidth, tilingArea(for: monitor).width)
        }
    }
}

/// How the relayout that takes a window into a layout moves it.
package enum Arrival {
    /// From the frame it has: a window moved from another column, workspace or display.
    case fromItsFrame
    /// A new window placed at its target before the rest glide, because where its app
    /// opened it is not on the display it lands on.
    case atOnce
    /// A new window gliding in from where its app opened it, with its neighbours.
    case fromItsOpening
}

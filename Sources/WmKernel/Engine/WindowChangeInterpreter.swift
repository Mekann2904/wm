import Foundation
import WmCore

package final class WindowChangeInterpreter {
    private unowned var engine: Engine!

    private var dragArmed: Set<WindowId> = []
    private struct DragOrigin {
        let monitor: MonitorId
        var workspaceID: Int
        var slot: SlotAddress
        var wasFloating: Bool
        var floatingBox: Box?
        /// The page split and the pinned page as they were before the preview lifted the
        /// window; the preview's model edits dissolve a group the lifted window belonged to.
        var pageGroups: [PageGroup] = []
        var displayedPage: DisplayedPage?
    }
    private var dragOriginState: [WindowId: DragOrigin] = [:]
    private struct ResizeOrigin {
        let monitor: MonitorId
        let index: Int
        let workspace: Workspace?
        let state: WorkspaceState?
        var restoreRegion: (() -> Void)?
    }
    private var resizeOriginState: [WindowId: ResizeOrigin] = [:]
    private var lastPreviewAt: [WindowId: CFTimeInterval] = [:]
    private var resizeArmed: Set<WindowId> = []
    private var reassertTimers: [WindowId: Timer] = [:]
    private var dragPollTimer: Timer?

    private final class FrameRead {
        let monitor: MonitorId?
        var trailingResize: Bool?

        init(monitor: MonitorId?) {
            self.monitor = monitor
        }
    }

    private let frameQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "wm.frame-observation"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 4
        return queue
    }()
    private var releaseDeadline: CFAbsoluteTime?
    private var frameReads: [WindowId: FrameRead] = [:]

    package var hasActiveDrags: Bool {
        !dragArmed.isEmpty || !resizeArmed.isEmpty
    }

    /// The window the pointer is moving. A resize counts, because it moves the
    /// frame the ring wraps without moving the window. `mayArmDrag` holds at
    /// most one of the two sets non-empty, so the order between them is a
    /// formality.
    var armedWindow: WindowId? {
        dragArmed.first ?? resizeArmed.first
    }

    package func isDragging(_ id: WindowId) -> Bool {
        !dragArmed.isEmpty && dragArmed.contains(id)
    }

    func isResizing(_ id: WindowId) -> Bool {
        !resizeArmed.isEmpty && resizeArmed.contains(id)
    }

    package static func shouldScheduleReassert(
        id: WindowId,
        isTiled: Bool,
        assigned: Bool,
        windowAge: CFTimeInterval,
        dragging: Bool
    ) -> Bool {
        isTiled && assigned && !dragging
            && windowAge >= Engine.DragGate.minimumAge
    }

    private func scheduleReassertIfEligible(_ id: WindowId) {
        guard let record = engine.catalog.records[id],
            WindowChangeInterpreter.shouldScheduleReassert(
                id: id,
                isTiled: record.isTiled,
                assigned: engine.tiledAssignment(of: id) != nil,
                windowAge: engine.clock() - record.createdAt,
                dragging: engine.changes.isDragging(id)
            )
        else { return }
        let epoch = engine.assignment(of: id).map { engine.contextEpoch(on: $0.monitor) }
        reassertTimers[id]?.invalidate()
        let timer = Timer(
            timeInterval: InteractionLatencyPolicy.externalReassertDelay,
            repeats: false
        ) { [weak self] _ in
            guard let self else { return }
            self.reassertTimers[id] = nil
            guard epoch.map({ self.engine.isCurrent($0) }) ?? true else { return }
            self.engine.reassertExternalDrift(id)
        }
        reassertTimers[id] = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func cancelReassert(_ id: WindowId) {
        reassertTimers[id]?.invalidate()
        reassertTimers[id] = nil
    }

    init() {}

    func attach(engine: Engine) {
        self.engine = engine
    }

    func interpret(id: WindowId, resized: Bool, retryIfStale: Bool = true) {
        guard let record = engine.catalog.records[id], engine.belongsToActiveSpace(record),
            !engine.slideInFlight(forWindow: id) else { return }
        // A fixed-size window cannot have been resized, so a move while the button is down is
        // a drag: lift it and preview from the notification itself, without waiting for the
        // frame observation to return (that query can take hundreds of milliseconds).
        if !resized, record.isFixedSize, mouseButtonDown,
            engine.clock() - record.createdAt >= Engine.DragGate.minimumAge,
            engine.tiledAssignment(of: id) != nil,
            resizeArmed.isEmpty,
            dragArmed.isEmpty || (dragArmed.count == 1 && dragArmed.contains(id))
        {
            if !dragArmed.contains(id) { beginDrag(id) }
            armDragTracking()
            if dragArmed.contains(id) { previewDrag(id) }
        }
        if let read = frameReads[id] {
            read.trailingResize = resized || read.trailingResize == true
            return
        }
        let monitor = engine.assignment(of: id)?.monitor ?? engine.observedWindowMonitor(record)?.id
        let read = FrameRead(monitor: monitor)
        frameReads[id] = read
        let observedAt = record.frameObservedAt
        let target = engine.appliedBoxes[id]
        let land: (Box?) -> Void = { [weak engine] bounds in
            guard let engine, engine.changes.frameReads[id] === read else { return }
            let changes = engine.changes
            changes.frameReads[id] = nil
            guard engine.catalog.fastRecords[id] === record else { return }
            if let trailing = read.trailingResize {
                changes.interpret(id: id, resized: trailing)
                return
            }
            guard engine.belongsToActiveSpace(record), !engine.slideInFlight(forWindow: id), let bounds else { return }
            if record.frameObservedAt != observedAt || engine.appliedBoxes[id] != target {
                if retryIfStale { changes.interpret(id: id, resized: resized, retryIfStale: false) }
                return
            }
            changes.interpretFrame(record, bounds: bounds, resized: resized)
            engine.commit(at: .event)
        }
        let caller = #function
        let expectedPID = record.pid
        frameQueue.addOperation { [platform = engine.platform] in
            // Prefer the app's AX frame (one 20 ms-bounded message) over `CGWindowListCopyWindowInfo`,
            // which stalls for ~500 ms against WindowServer's drag transaction fence.
            let bounds: Box?
            if let axFrame = platform.reportedFrame(of: record) {
                bounds = axFrame
            } else if let snapshot = platform.windowServerInfo(id, caller: caller),
                snapshot.pid == expectedPID
            {
                bounds = snapshot.bounds
            } else {
                bounds = nil
            }
            DispatchQueue.main.async { land(bounds) }
        }
    }

    func cancelFrameReads(on monitor: MonitorId) {
        frameReads = frameReads.filter { $0.value.monitor != monitor }
    }

    func cancelGesturesBeforeSaving() {
        guard hasActiveDrags else { return }
        for id in dragArmed.union(resizeArmed) {
            rollbackDrag(id)
            restoreResizeOrigin(id)
            windowRemoved(id)
        }
    }

    func shutdown() {
        frameReads.removeAll()
        frameQueue.cancelAllOperations()
        stopTracking()
        for timer in reassertTimers.values { timer.invalidate() }
        reassertTimers.removeAll()
    }

    package static func mayArmDrag(id: WindowId, dragArmed: Set<WindowId>, resizeArmed: Set<WindowId>) -> Bool {
        if dragArmed.contains(id) || resizeArmed.contains(id) { return true }
        return dragArmed.isEmpty && resizeArmed.isEmpty
    }

    package static func dropLocation(
        assigned: (monitor: MonitorId, index: Int)?,
        origin: (monitor: MonitorId, index: Int, state: WorkspaceState)?
    ) -> (monitor: MonitorId, index: Int)? {
        if let assigned { return assigned }
        guard let origin else { return nil }
        return (monitor: origin.monitor, index: origin.index)
    }

    package static func isResizeObservation(
        previous: Box,
        current: Box,
        appliedTarget: Box?,
        threshold: Double = 0.5
    ) -> Bool {
        guard abs(current.width - previous.width) >= threshold
            || abs(current.height - previous.height) >= threshold
        else { return false }
        if let appliedTarget,
            abs(current.width - appliedTarget.width) < threshold,
            abs(current.height - appliedTarget.height) < threshold
        {
            return false
        }
        return true
    }

    private func interpretFrame(_ record: WindowRecord, bounds: Box, resized: Bool) {
        let id = record.windowID
        let previousFrame = record.frame
        record.frame = bounds
        record.frameObservedAt = engine.clock()
        if let target = engine.appliedBoxes[id],
            abs(record.frame.x - target.x) < 0.5, abs(record.frame.y - target.y) < 0.5,
            abs(record.frame.width - target.width) < 0.5,
            abs(record.frame.height - target.height) < 0.5
        {
            // A flagged window back on the slot the window manager kept: this event is its exit.
            if record.isNativeFullscreen { engine.probeNativeFullscreen(id: id) }
            return
        }
        if engine.applier.classifyOwnWriteInFlight(id, observed: record.frame, now: engine.clock()) {
            return
        }
        if engine.isParkedTarget(id, actual: record.frame) {
            return
        }
        engine.applier.invalidate(id)

        if Engine.shouldProbeNativeFullscreen(
            flagged: record.isNativeFullscreen,
            frame: record.frame,
            monitors: engine.store.monitors
        ) {
            engine.probeNativeFullscreen(id: id)
        }

        if engine.clock() - record.createdAt < Engine.DragGate.minimumAge {
            return
        }

        if mouseButtonDown {
            guard WindowChangeInterpreter.mayArmDrag(id: id, dragArmed: dragArmed, resizeArmed: resizeArmed) else {
                return
            }
            let resizing = WindowChangeInterpreter.isResizeObservation(
                previous: previousFrame,
                current: record.frame,
                appliedTarget: engine.appliedBoxes[id]
            )
            if resizing {
                if dragArmed.remove(id) != nil {
                    Trace.log("drag→resize reclassify id=\(id) notified-moved=\(!resized)")
                    rollbackDrag(id)
                    engine.clearDropTarget()
                }
                if !resizeArmed.contains(id) {
                    Trace.log("resize arm id=\(id) notified-resized=\(resized)")
                    beginResize(id)
                }
            } else if !resizeArmed.contains(id) {
                beginDrag(id)
            }
            armDragTracking()
            if !resizing, dragArmed.contains(id) {
                previewDrag(id)
            }
            if resizeArmed.contains(id) {
                let now = engine.clock()
                if lastPreviewAt[id].map({ now - $0 }) ?? 1 > InteractionLatencyPolicy.inputBatchInterval {
                    lastPreviewAt[id] = now
                    Trace.log("resize preview id=\(id) frame=(\(record.frame.x),\(record.frame.y),\(record.frame.width)x\(record.frame.height))")
                    resizePreview(id)
                }
            }
            return
        }
        if resizeArmed.remove(id) != nil {
            stopTrackingIfIdle()
            interpretUserResize(id)
        } else if dragArmed.remove(id) != nil {
            stopTrackingIfIdle()
            interpretUserDrag(id)
        } else if engine.region.regionWindow(id) {
            engine.region.gestureCancelled(id)
        } else {
            engine.saveFloatingFrame(record)
            scheduleReassertIfEligible(id)
        }
    }

    /// A pointer event is an independent clock for an armed drag: the application's move
    /// notifications can arrive at 10 Hz, and a slow frame observation must not hold the
    /// preview behind it. The preview reads the pointer and the model, never the dragging
    /// window's frame.
    package func pointerDragged() {
        if let id = dragArmed.first { previewDrag(id) }
    }

    private func previewDrag(_ id: WindowId) {
        guard let record = engine.catalog.records[id] else { return }
        let now = engine.clock()
        guard (lastPreviewAt[id].map { now - $0 } ?? 1) > InteractionLatencyPolicy.inputBatchInterval
        else { return }
        lastPreviewAt[id] = now
        Trace.log("drag arm+preview id=\(id) frame=(\(record.frame.x),\(record.frame.y))")
        if let origin = dragOriginState[id],
            let context = engine.workspaceContext(
                monitorID: origin.monitor,
                index: engine.store.index(
                    ofWorkspace: origin.workspaceID, for: origin.monitor) ?? -1
            )
        {
            engine.dragPreview(
                id: id,
                at: WorkspaceAddress(
                    monitor: origin.monitor, workspaceID: context.workspace.id)
            )
        } else if let location = engine.tiledAssignment(of: id),
            let context = engine.workspaceContext(
                monitorID: location.monitor, index: location.index)
        {
            engine.dragPreview(
                id: id,
                at: WorkspaceAddress(
                    monitor: location.monitor, workspaceID: context.workspace.id)
            )
        }
    }

    package func beginDrag(_ id: WindowId) {
        guard !dragArmed.contains(id) else { return }
        let location = engine.assignment(of: id)
        let monitor = location?.monitor
            ?? (engine.region.regionWindow(id) ? engine.region.regionMonitor : engine.catalog.records[id].flatMap { engine.observedWindowMonitor($0)?.id })
        guard let monitor else { return }
        dragArmed.insert(id)
        var origin = DragOrigin(
            monitor: monitor,
            workspaceID: 0,
            slot: SlotAddress(column: 0, slot: 0, alone: false),
            wasFloating: false,
            floatingBox: nil
        )
        if let location, location.index >= 0,
            let context = engine.workspaceContext(monitorID: location.monitor, index: location.index)
        {
            origin.workspaceID = context.workspace.id
            if let cell = engine.findWindow(id, in: context.workspace.state) {
                origin.slot = SlotAddress(
                    column: cell.column,
                    slot: cell.slot,
                    alone: context.workspace.state.columns[cell.column].count == 1
                )
            }
            origin.floatingBox = context.workspace.floating[id]
            origin.wasFloating = origin.floatingBox != nil
            origin.pageGroups = context.workspace.state.pageGroups
            origin.displayedPage = context.workspace.state.displayedPage
        }
        dragOriginState[id] = origin
    }

    func windowIDs(on monitor: MonitorId) -> Set<WindowId> {
        Set(dragOriginState.filter { $0.value.monitor == monitor }.keys)
            .union(resizeOriginState.filter { $0.value.monitor == monitor }.keys)
    }

    package func cancelContext(on monitor: MonitorId, windowIDs: Set<WindowId> = []) {
        defer { engine.commit(at: .event) }
        cancelFrameReads(on: monitor)
        for id in self.windowIDs(on: monitor).union(windowIDs) {
            rollbackDrag(id)
            restoreResizeOrigin(id)
            resetWindowTracking(id)
        }
        engine.clearDropTarget()
        stopTrackingIfIdle()
        for id in Array(reassertTimers.keys) {
            if engine.assignment(of: id)?.monitor == monitor { cancelReassert(id) }
        }
    }

    private func armDragTracking() {
        guard dragPollTimer == nil else { return }
        let timer = Timer(
            timeInterval: InteractionLatencyPolicy.inputBatchInterval, repeats: true
        ) { [weak self] _ in
            guard let self else { return }
            if self.dragArmed.isEmpty && self.resizeArmed.isEmpty {
                self.stopTracking()
                return
            }
            if self.mouseButtonDown {
                self.releaseDeadline = nil
            } else {
                if let id = self.armedWindow, self.frameReads[id] != nil {
                    let now = self.engine.clock()
                    let deadline = self.releaseDeadline ?? now + InteractionLatencyPolicy.frameSettleLimit
                    self.releaseDeadline = deadline
                    if now < deadline { return }
                }
                let dragged = self.dragArmed
                let resized = self.resizeArmed
                self.dragArmed.removeAll()
                self.resizeArmed.removeAll()
                self.stopTracking()
                for id in resized { self.interpretUserResize(id) }
                for id in dragged where !resized.contains(id) { self.interpretUserDrag(id) }
            }
        }
        dragPollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func stopTracking() {
        releaseDeadline = nil
        dragPollTimer?.invalidate()
        dragPollTimer = nil
    }

    package func windowRemoved(_ id: WindowId) {
        let wasDragging = dragArmed.contains(id)
        resetWindowTracking(id)
        stopTrackingIfIdle()
        if wasDragging { engine.clearDropTarget() }
    }

    private func resetWindowTracking(_ id: WindowId) {
        frameReads[id] = nil
        cancelReassert(id)
        dragArmed.remove(id)
        resizeArmed.remove(id)
        dragOriginState[id] = nil
        resizeOriginState[id] = nil
        lastPreviewAt[id] = nil
    }

    private func stopTrackingIfIdle() {
        if dragArmed.isEmpty && resizeArmed.isEmpty {
            stopTracking()
        }
    }

    private func rollbackDrag(_ id: WindowId) {
        guard let origin = dragOriginState[id] else { return }
        dragOriginState[id] = nil
        lastPreviewAt[id] = nil
        guard let monitor = engine.store.monitor(with: origin.monitor),
            let index = engine.store.index(ofWorkspace: origin.workspaceID, for: origin.monitor),
            let context = engine.workspaceContext(monitorID: origin.monitor, index: index)
        else { return }
        let workspace = context.workspace
        if let location = engine.assignment(of: id),
            let other = engine.workspaceContext(monitorID: location.monitor, index: location.index)?
                .workspace,
            other !== workspace
        {
            return
        }
        guard let record = engine.catalog.records[id] else { return }
        if origin.wasFloating || !record.isTiled {
            if let box = origin.floatingBox { workspace.floating[id] = box }
        } else {
            var restored = Model.planRestore(
                workspace.state,
                id,
                origin.slot,
                policy: engine.modelPolicy(on: origin.monitor)
            )
            restored.pageGroups = origin.pageGroups
            restored.displayedPage = origin.displayedPage
            Model.pruneGroups(&restored, policy: engine.modelPolicy(on: origin.monitor))
            workspace.state = restored
        }
        engine.relayout(monitor: monitor, animated: false)
    }

    package func beginResize(_ id: WindowId) {
        resizeArmed.insert(id)
        if engine.region.regionWindow(id) {
            guard let monitor = engine.region.regionMonitor.flatMap({ engine.store.monitor(with: $0) }) else { return }
            resizeOriginState[id] = ResizeOrigin(
                monitor: monitor.id, index: -1, workspace: nil, state: nil,
                restoreRegion: engine.region.resizeBegan(id)
            )
            return
        }
        guard let location = engine.tiledAssignment(of: id),
            let context = engine.workspaceContext(monitorID: location.monitor, index: location.index)
        else { return }
        resizeOriginState[id] = ResizeOrigin(
            monitor: location.monitor,
            index: location.index,
            workspace: context.workspace,
            state: context.workspace.state,
            restoreRegion: engine.region.resizeBegan(id)
        )
    }

    /// Ends every restore the region's owner armed for a resize in flight: its claim ended.
    func endRegionRestores() {
        for id in resizeOriginState.keys { resizeOriginState[id]?.restoreRegion = nil }
    }

    private func restoreResizeOrigin(_ id: WindowId) {
        guard let origin = resizeOriginState[id] else { return }
        if let state = origin.state, let workspace = origin.workspace,
            engine.store.contains(workspace, on: origin.monitor)
        {
            workspace.state = Self.rebased(
                state, around: id, as: workspace.state, floating: Set(workspace.floating.keys),
                policy: engine.modelPolicy(on: origin.monitor)
            )
        }
        origin.restoreRegion?()
    }

    /// The state a resize began with, carried through what the workspace lived meanwhile: a
    /// window that left stays gone, and a window that joined keeps the column and the place it
    /// joined at. The gestured window stays, since its own preview lifts it out of the columns.
    /// The focus may name a float, so it moves only when its window is gone from both.
    private static func rebased(
        _ saved: WorkspaceState, around gestured: WindowId, as live: WorkspaceState,
        floating: Set<WindowId>, policy: LayoutPolicy
    ) -> WorkspaceState {
        var state = saved
        var savedMembers = Set<WindowId>()
        var liveMembers = Set<WindowId>()
        for column in live.columns { liveMembers.formUnion(column) }
        for column in saved.columns {
            for id in column {
                savedMembers.insert(id)
                if id != gestured && !liveMembers.contains(id) {
                    Model.remove(&state, id, policy: policy)
                }
            }
        }
        if let focused = state.focused, !floating.contains(focused),
            !state.columns.contains(where: { $0.contains(focused) }) {
            state.focused = state.columns.first?.first
        }
        func place(_ id: WindowId) -> (column: Int, slot: Int)? {
            for (column, members) in state.columns.enumerated() {
                if let slot = members.firstIndex(of: id) { return (column, slot) }
            }
            return nil
        }
        var nextColumn = 0
        for liveColumn in live.columns {
            let anchors = liveColumn.enumerated().compactMap { liveSlot, id -> (liveSlot: Int, column: Int, slot: Int)? in
                guard savedMembers.contains(id), let at = place(id) else { return nil }
                return (liveSlot, at.column, at.slot)
            }
            let joined = liveColumn.enumerated().filter { !savedMembers.contains($0.element) }
            guard let first = anchors.first, let last = anchors.last else {
                for (slot, id) in joined {
                    let insertion = Insertion(column: nextColumn, slot: slot, vertical: slot > 0)
                    Model.insert(&state, id, insertion, policy: policy)
                }
                nextColumn += 1
                continue
            }
            for (liveSlot, id) in joined.reversed() {
                // Reverse insertion keeps each run together at its saved boundary.
                let preceding = anchors.last { $0.liveSlot < liveSlot }
                let anchor = preceding ?? first
                let slot = anchor.slot + (preceding == nil ? 0 : 1)
                Model.insert(&state, id, Insertion(column: anchor.column, slot: slot, vertical: true), policy: policy)
            }
            nextColumn = last.column + 1
        }
        return state
    }

    private func resizePreview(_ id: WindowId) {
        restoreResizeOrigin(id)
        if engine.region.regionWindow(id) {
            engine.region.resizePreviewed(id)
            return
        }
        engine.applyUserResize(id: id, live: true)
    }

    private func finishFrameTracking(_ id: WindowId) {
        // A release can beat the last observation. The cached write no longer proves
        // that a rollback to that frame is redundant.
        if frameReads.removeValue(forKey: id) != nil { engine.applier.invalidate(id) }
    }

    private func interpretUserResize(_ id: WindowId) {
        finishFrameTracking(id)
        defer {
            resizeOriginState[id] = nil
            lastPreviewAt[id] = nil
        }
        restoreResizeOrigin(id)
        if engine.region.regionWindow(id) {
            engine.region.resizeEnded(id)
            return
        }
        engine.applyUserResize(id: id, live: false)
    }

    package func interpretUserDrag(_ id: WindowId) {
        finishFrameTracking(id)
        dragArmed.remove(id)
        defer {
            dragOriginState[id] = nil
            lastPreviewAt[id] = nil
            cancelReassert(id)
            engine.clearDropTarget()
        }
        guard let record = engine.catalog.records[id] else { return }

        if engine.region.regionWindow(id) {
            engine.region.gestureCancelled(id)
            return
        }

        if engine.isLayoutPin(id), let location = engine.assignment(of: id),
            let context = engine.workspaceContext(monitorID: location.monitor, index: location.index)
        {
            engine.relayout(monitor: context.monitor, animated: false)
            return
        }

        let origin = dragOriginState[id]
        let source = engine.assignment(of: id) ?? origin.flatMap { origin in
            engine.store.index(ofWorkspace: origin.workspaceID, for: origin.monitor)
                .map { (origin.monitor, $0) }
        }
        if let source, let point = engine.dropJudgingPoint(id: id),
            let monitor = engine.store.monitor(at: point), monitor.id != source.monitor {
            guard let target = engine.userPlacementTarget(for: record, to: monitor, from: source.monitor) else {
                rollbackDrag(id)
                if let origin = engine.store.monitor(with: source.monitor) { engine.relayout(monitor: origin, animated: false) }
                return
            }
            let pinned = engine.pinnedPlacements[id] != nil
            engine.prepareUserPlacement(record, target: target, from: source.monitor)
            if Engine.seat(for: record, in: target.workspace) == .column {
                // A window that floated because its grid was off is a column of a workspace
                // whose grid is on.
                record.tilingMode = .tiled
                engine.insertWindow(id, at: point, preferring: monitor)
            } else {
                // A column dropped where the grid is off floats where it was dropped.
                record.tilingMode = Engine.floatingMode(for: record)
                let frame = engine.floatLanding(record.frame, of: target.workspace, on: monitor)
                if pinned { engine.pinnedPlacements[id] = Engine.PinnedPlacement(monitor: monitor.id, frame: frame) }
                else { target.workspace.floating[id] = frame }
                engine.applyFrame(id, frame, on: monitor.id)
            }
            if let origin = engine.store.monitor(with: source.monitor) { engine.relayout(monitor: origin, animated: false) }
            engine.refreshCaptureWanted()
            return
        }

        if !record.isTiled {
            if let placement = engine.pinnedPlacements[id] {
                // A pinned float's place is its pin: it follows the window it was dragged to.
                engine.pinnedPlacements[id] = Engine.PinnedPlacement(monitor: placement.monitor, frame: record.frame)
            } else if let location = engine.floatingAssignment(of: id),
                let context = engine.workspaceContext(monitorID: location.monitor, index: location.index)
            {
                context.workspace.floating[id] = record.frame
            }
            engine.appliedBoxes[id] = record.frame
            return
        }

        guard let point = engine.pointerLocation(),
            let dropPoint = engine.dropJudgingPoint(id: id)
        else {
            Trace.log("drop lost id=\(id) reason=no-pointer")
            // The drop cannot be judged: the window goes back where it came from, as one let
            // go in the park corner does, instead of staying in no column.
            if dragOriginState[id] != nil {
                rollbackDrag(id)
            } else if let last = engine.appliedBoxes[id] {
                engine.applyFrame(id, last)
            }
            return
        }
        Trace.log("drop id=\(id) pointer=(\(point.x),\(point.y)) judged=(\(dropPoint.x),\(dropPoint.y))")

        if engine.parker.isParked(
            record.frame, monitors: engine.store.monitors
        ) {
            if dragOriginState[id] != nil {
                rollbackDrag(id)
            } else if let last = engine.appliedBoxes[id] {
                engine.applyFrame(id, last)
            }
            return
        }

        let dropLocation = WindowChangeInterpreter.dropLocation(
            assigned: engine.tiledAssignment(of: id),
            origin: origin.flatMap { origin in
                engine.store.index(ofWorkspace: origin.workspaceID, for: origin.monitor)
                    .flatMap { index in
                        engine.workspaceContext(monitorID: origin.monitor, index: index)
                            .map { (monitor: origin.monitor, index: index, state: $0.workspace.state) }
                    }
            }
        )

        if let location = dropLocation,
            let context = engine.workspaceContext(monitorID: location.monitor, index: location.index)
        {
            let monitor = context.monitor
            let workspace = context.workspace
            let planning = engine.dropPlanContext(
                monitor: monitor,
                workspaceIndex: location.index
            )
            if let planned = Model.planMove(
                workspace.state,
                id,
                planning.targets,
                planning.contentPoint(dropPoint),
                dropArea: planning.dropArea,
                policy: engine.modelPolicy(on: location.monitor)
            ) {
                workspace.state = planned
                if engine.focusedWindowID == id {
                    workspace.state.focused = nil
                }
                let anchorColumn = workspace.state.columns.firstIndex { $0.contains(id) }
                let page = anchorColumn.flatMap {
                    Model.pageForColumn(
                        workspace.state,
                        policy: engine.modelPolicy(on: location.monitor),
                        column: $0,
                        direction: 0
                    )
                }
                if let page {
                    engine.setDisplayedPage(page, on: location.monitor, index: location.index)
                }
                Trace.log("drop plan ok id=\(id) content=(\(planning.contentPoint(dropPoint).x),\(planning.contentPoint(dropPoint).y)) anchor=\(page.map { String($0.anchorWindow) } ?? "?") depth=\(page.map { String($0.columnCount) } ?? "?")")
            } else {
                rollbackDrag(id)
                Trace.log("drop plan invalid id=\(id) → origin restore")
            }
            engine.relayout(monitor: monitor, animated: false)
        }
    }

    private var mouseButtonDown: Bool {
        engine.platform.mouseButtonDown
    }
}

import AppKit
import CoreGraphics

import Foundation

public final class OverviewCoordinator {
    unowned let engine: Engine
    private var panels: [MonitorId: OverlayPanel] = [:]
    private var prewarmedMonitors: Set<MonitorId> = []
    private var displayLink: DisplayTicker?
    private var transitionStart: CFAbsoluteTime?
    private var transitionFrom: Double = 0
    private var transitionTo: Double = 0
    private var presentationTimeout: DispatchWorkItem?
    private(set) var progress: Double = 0
    public private(set) var isOpen = false {
        didSet { if isOpen != oldValue { onOpennessChanged?(isOpen) } }
    }
    public var onOpennessChanged: ((Bool) -> Void)?
    public private(set) var selection: WindowId?

    private var centeredWorkspaceID: [MonitorId: Int] = [:]
    private var overviewScrollLastStepAt: [MonitorId: CFAbsoluteTime] = [:]
    private static let overviewScrollStepInterval: CFTimeInterval = 0.18
    private static let overviewScrollDeltaThreshold = 0.05

    private func makeTicker() -> DisplayTicker {
        let ticker = DisplayTicker()
        ticker.setHandler { [weak self] in
            self?.transitionTick()
        }
        return ticker
    }

    private var duration: Double { engine.config.animationDurationMs / 1000.0 }
    private var easing: BezierCurve { engine.config.bezier }
    private var maximumScale: Double { engine.config.overviewMaximumScale }

    public init(engine: Engine) {
        self.engine = engine
    }

    public func toggle() {
        isOpen ? close() : open()
    }

    private(set) var openMonitorID: MonitorId?

    public func open() {
        guard !isOpen else { return }
        FileHandle.standardError.write(
            Data("[mac-overflow-overview] overview: open\n".utf8)
        )
        isOpen = true
        openMonitorID = Self.presentedMonitor(
            trigger: engine.inputMonitorID(),
            available: engine.store.monitors.map(\.id)
        )
        if let focused = engine.focusedWindowID,
            engine.assignment(of: focused)?.monitor == openMonitorID
        {
            selection = focused
        } else if let presented = openMonitorID,
            let workspace = engine.store.activeWorkspace(for: presented),
            let anchor = workspace.state.focused ?? workspace.state.columns.first?.first
        {
            selection = anchor
        } else {
            selection = firstWindow()
        }
        overviewScrollLastStepAt.removeAll()
        centeredWorkspaceID.removeAll()
        engine.setOverview(open: true, monitorID: engine.inputMonitorID())
        prefetchDesktopBackgrounds()

        progress = 1
        transitionStart = nil
        stopDisplayLink()
        rebuildPanels(initialAlpha: 0)
        schedulePresentationTimeout()
        revealWhenContentReady(timedOut: false)
    }

    public func prewarm() {
        guard !isOpen else { return }
        ensurePanels()
        guard panels.keys.contains(where: { !prewarmedMonitors.contains($0) }) else { return }
        rebuildPlans()
        for panel in panels.values {
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            panel.orderFrontRegardless()
            if let view = panel.contentView {
                view.needsDisplay = true
                view.displayIfNeeded()
            }
        }
        prewarmedMonitors.formUnion(panels.keys)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.prewarmFrameDuration) { [weak self] in
            guard let self, !self.isOpen else { return }
            for panel in self.panels.values {
                panel.orderOut(nil)
                panel.ignoresMouseEvents = false
                panel.alphaValue = 1
            }
        }
    }

    public func close(immediate _: Bool = false) {
        guard isOpen || progress > 0 else { return }
        FileHandle.standardError.write(
            Data("[mac-overflow-overview] overview: close\n".utf8)
        )
        isOpen = false
        openMonitorID = nil
        presentationTimeout?.cancel()
        presentationTimeout = nil
        selection = nil
        centeredWorkspaceID.removeAll()
        overviewScrollLastStepAt.removeAll()
        clearPlacementPreview()

        progress = 0
        transitionStart = nil
        stopDisplayLink()
        finishTransition()
        engine.setOverview(open: false, monitorID: nil)
    }

    func contextWillChange(on monitor: MonitorId) {
        guard isOpen else { return }
        panels[monitor]?.resetTransientState()
        if let preview = placementPreview,
            preview.sourceMonitor == monitor || preview.destinationMonitor == monitor {
            panels[preview.sourceMonitor]?.resetTransientState()
            clearPlacementPreview()
        }
        if let selection, engine.assignment(of: selection)?.monitor == monitor { self.selection = nil }
        centeredWorkspaceID[monitor] = nil
        overviewScrollLastStepAt[monitor] = nil
    }

    public func workspaceChanged(monitorID: MonitorId) {
        guard isOpen else { return }
        rebuildPlans()
        if let focused = engine.focusedWindowID, engine.catalog.records[focused] != nil,
            selection == nil || engine.assignment(of: focused)?.monitor == monitorID {
            selection = focused
        }
        redrawAll()
    }

    public func refresh() {
        guard isOpen else { return }
        ensurePanels()
        guard isOpen else { return }
        rebuildPlans()
        let digest = plansDigest()
        guard digest != lastPlansDigest else { return }
        lastPlansDigest = digest
        redrawAll()
    }

    private func firstWindow() -> WindowId? {
        for monitor in engine.store.monitors {
            if let workspace = engine.store.activeWorkspace(for: monitor.id),
                let id = workspace.state.focused ?? workspace.state.columns.first?.first
            {
                return id
            }
        }
        return nil
    }

    private static let prewarmFrameDuration: TimeInterval = 0.05

    func closeIfPresentingDisplayGone(alive: Set<MonitorId>) {
        guard isOpen, let id = openMonitorID, !alive.contains(id) else { return }
        close()
    }

    private func ensurePanels() {
        let monitors = engine.store.monitors
        let alive = Set(monitors.map(\.id))

        closeIfPresentingDisplayGone(alive: alive)

        for (id, panel) in panels where !alive.contains(id) {
            panel.orderOut(nil)
            panels[id] = nil
            prewarmedMonitors.remove(id)
        }
        for monitor in monitors {
            let frame = monitor.frame
            let screenFrame = NSRect(
                x: frame.x,
                y: primaryBottomLeftY(forGlobalTop: frame.y + frame.height),
                width: frame.width,
                height: frame.height
            )
            if let existing = panels[monitor.id] {
                existing.setFrame(screenFrame, display: false)
            } else {
                let panel = OverlayPanel(coordinator: self, monitorID: monitor.id)
                panel.setFrame(screenFrame, display: false)
                panels[monitor.id] = panel
            }
        }
    }

    private func rebuildPanels(initialAlpha: CGFloat) {
        ensurePanels()

        rebuildPlans()
        for (id, panel) in panels {
            guard id == openMonitorID else {
                panel.orderOut(nil)
                panel.ignoresMouseEvents = false
                panel.alphaValue = 1
                continue
            }
            panel.alphaValue = initialAlpha
            panel.ignoresMouseEvents = initialAlpha == 0
            panel.orderFrontRegardless()
        }
        if let id = openMonitorID {
            panels[id]?.makeKey()
        } else {
            panels.values.first?.makeKey()
        }
    }

    private func primaryBottomLeftY(forGlobalTop globalTop: Double) -> Double {
        guard let primary = NSScreen.screens.first else { return 0 }
        let primaryFrame = primary.frame
        let maxY = primaryFrame.origin.y + primaryFrame.height
        return maxY - globalTop
    }

    private func redrawAll() {
        for panel in panels.values {
            panel.contentView?.needsDisplay = true
        }
    }

    private var lastPlansDigest: UInt64 = 0

    func plansDigest() -> UInt64 {
        var hasher = Hasher()
        hasher.combine(openMonitorID)
        for (monitorID, monitorPlan) in plans.sorted(by: { $0.key < $1.key }) {
            hasher.combine(monitorID)
            hasher.combine(monitorPlan.outputWidth)
            for workspace in monitorPlan.workspaces {
                hasher.combine(workspace.active)
                hasher.combine(workspace.workspaceID)
                hasher.combine(workspace.contentWidth)
                hasher.combine(workspace.maximized)
                for (id, box) in workspace.tiledBoxes {
                    hasher.combine(id)
                    hasher.combine(box.x)
                    hasher.combine(box.y)
                    hasher.combine(box.width)
                    hasher.combine(box.height)
                }
                for (id, box) in workspace.floatingBoxes {
                    hasher.combine(id)
                    hasher.combine(box.x)
                    hasher.combine(box.y)
                    hasher.combine(box.width)
                    hasher.combine(box.height)
                }
            }
        }
        return UInt64(bitPattern: Int64(hasher.finalize()))
    }

    private static let contentPresentationTimeout: TimeInterval = 0.75

    private func schedulePresentationTimeout() {
        presentationTimeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.revealWhenContentReady(timedOut: true)
        }
        presentationTimeout = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.contentPresentationTimeout,
            execute: work
        )
    }

    private func revealWhenContentReady(timedOut: Bool) {
        guard isOpen, panels.values.contains(where: { $0.alphaValue == 0 }) else { return }
        let wanted = engine.capture.wanted
        let ready = engine.capture.firstFrameWindowIDs()
        guard OverviewAppearance.contentReadyToPresent(
            wanted: wanted, ready: ready, timedOut: timedOut
        ) else { return }

        presentationTimeout?.cancel()
        presentationTimeout = nil
        for panel in panels.values {
            panel.contentView?.needsDisplay = true
            panel.contentView?.displayIfNeeded()
            panel.alphaValue = 1
            panel.ignoresMouseEvents = false
        }
    }

    private func animate(to target: Double) {
        if duration <= 0 {
            progress = target
            transitionStart = nil
            stopDisplayLink()
            finishTransition()
            return
        }
        transitionFrom = progress
        transitionTo = target
        transitionStart = CFAbsoluteTimeGetCurrent()
        startDisplayLink()
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let ticker = makeTicker()
        ticker.start()
        displayLink = ticker
    }

    private func stopDisplayLink() {
        displayLink?.stop()
        displayLink = nil
    }

    fileprivate func transitionTick() {
        guard let start = transitionStart else {
            stopDisplayLink()
            return
        }
        let raw = duration > 0 ? (CFAbsoluteTimeGetCurrent() - start) / duration : 1.0
        if raw >= 1.0 {
            progress = transitionTo
            transitionStart = nil
            finishTransition()
            stopDisplayLink()
        } else {
            progress = Interpolation.lerp(transitionFrom, transitionTo, easing.value(raw))
        }
        redrawAll()
    }

    private func finishTransition() {
        if progress >= 1.0 && isOpen {
            for panel in panels.values {
                panel.contentView?.needsDisplay = true
            }
        } else if progress <= 0.0 && !isOpen {
            for panel in panels.values {
                panel.orderOut(nil)
                panel.resetTransientState()
            }
            stopDisplayLink()
        }
    }

    struct MonitorPlan {
        let monitor: MonitorInfo
        let workspaces: [Engine.OverviewWorkspace]
        let outputWidth: Double
        var finalPlan: OverviewPlan
    }

    private var plans: [MonitorId: MonitorPlan] = [:]
    private var sidebarLayout = OverviewModel.SidebarLayout(main: Box(), slices: [])
    static let sidebarFraction: Double = 0.3

    func sidebarSlices(for monitorID: MonitorId) -> [OverviewModel.SidebarLayout.Slice] {
        monitorID == openMonitorID ? sidebarLayout.slices : []
    }

    func rebuildPlans() {
        plans.removeAll()
        let presented = openMonitorID
        sidebarLayout = presented.flatMap { id in
            engine.store.monitor(with: id).map { monitor in
                OverviewModel.sidebarLayout(
                    panelWidth: monitor.frame.width,
                    panelHeight: monitor.frame.height,
                    sidebarFraction: Self.sidebarFraction,
                    presented: id,
                    monitors: engine.store.monitors
                )
            }
        } ?? OverviewModel.SidebarLayout(main: Box(), slices: [])
        for monitor in engine.store.monitors {
            guard let snapshot = engine.overviewWorkspaces(monitorID: monitor.id) else { continue }
            let outputWidth = monitor.id == presented
                ? sidebarLayout.main.width
                : monitor.frame.width
            let contentBounds = snapshot.workspaces.map { workspace in
                Box(
                    x: 0,
                    y: 0,
                    width: workspace.contentWidth,
                    height: engine.tilingArea(for: monitor).height
                )
            }
            let active = snapshot.workspaces.firstIndex { $0.active } ?? 0
            let plan = OverviewModel.planContent(
                outputWidth,
                monitor.frame.height,
                contentBounds,
                active,
                maximumScale
            )
            plans[monitor.id] = MonitorPlan(
                monitor: monitor,
                workspaces: snapshot.workspaces,
                outputWidth: outputWidth,
                finalPlan: plan
            )
        }
    }

    func plan(for monitorID: MonitorId) -> MonitorPlan? {
        plans[monitorID]
    }

    func currentPlan(for monitorID: MonitorId) -> OverviewPlan? {
        guard let base = plans[monitorID], let monitor = engine.store.monitor(with: monitorID) else {
            return nil
        }
        let origin = Self.centeredSlot(centeredWorkspaceID[monitorID], in: base.workspaces)
            ?? base.workspaces.firstIndex { $0.active } ?? 0
        return OverviewModel.transition(
            base.finalPlan,
            base.outputWidth,
            monitor.frame.height,
            origin,
            progress
        )
    }

    func noteCaptureFrame(id: WindowId) {
        guard isOpen else { return }
        var marked = false
        for (monitorID, panel) in panels {
            for rect in overviewDirtyRects(for: id, on: monitorID) {
                panel.contentView?.setNeedsDisplay(rect)
                marked = true
            }
        }
        if !marked { redrawAll() }
        revealWhenContentReady(timedOut: false)
    }

    private func overviewDirtyRects(for id: WindowId, on panelMonitor: MonitorId) -> [CGRect] {
        guard panelMonitor == openMonitorID
            || plans[panelMonitor] != nil
        else { return [] }
        var rects: [CGRect] = []
        for (monitorID, monitorPlan) in plans {
            guard monitorID == panelMonitor || panelMonitor == openMonitorID else { continue }
            guard
                let cardIndex = monitorPlan.workspaces.firstIndex(where: {
                    $0.tiledBoxes[id] != nil || $0.floatingBoxes[id] != nil
                })
            else { continue }
            guard
                let currentPlan = currentPlan(for: monitorID),
                currentPlan.workspaceCards.indices.contains(cardIndex)
            else { continue }
            var card = currentPlan.workspaceCards[cardIndex]
            if monitorID != panelMonitor,
                let slice = sidebarLayout.slices.first(where: { $0.monitor.id == monitorID }) {
                card = OverviewModel.sidebarRectFromLocal(card, slice: slice)
            }
            let workspace = monitorPlan.workspaces[cardIndex]
            guard let logical = workspace.tiledBoxes[id] ?? workspace.floatingBoxes[id] else { continue }
            let mapped = OverviewModel.mapContentBox(
                card,
                engine.tilingArea(for: monitorPlan.monitor).height,
                workspace.contentWidth,
                logical
            )
            rects.append(CGRect(
                x: mapped.x - 3,
                y: mapped.y - 3,
                width: mapped.width + 6,
                height: mapped.height + 6
            ))
        }
        return rects
    }

    func desktopImage(for screen: NSScreen) -> NSImage? {
        guard
            let request = engine.wallpaperCache.request(for: screen),
            let image = engine.wallpaperCache.image(for: request)
        else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    private func prefetchDesktopBackgrounds() {
        for screen in NSScreen.screens {
            _ = desktopImage(for: screen)
        }
    }

    static func scrollTargetMonitor(
        at point: Point,
        in slices: [OverviewModel.SidebarLayout.Slice],
        panel monitorID: MonitorId,
        presenting: Bool
    ) -> MonitorId {
        guard presenting,
            let slice = slices.first(where: { $0.frame.contains(point) })
        else { return monitorID }
        return slice.monitor.id
    }

    func scrollOverview(monitorID: MonitorId, deltaY: Double) {
        guard isOpen, abs(deltaY) >= Self.overviewScrollDeltaThreshold else { return }
        guard let plan = plans[monitorID] else { return }
        guard placementPreview == nil else { return }
        let now = CFAbsoluteTimeGetCurrent()
        if let last = overviewScrollLastStepAt[monitorID],
            now - last < Self.overviewScrollStepInterval {
            return
        }
        let cards = plan.workspaces
        guard !cards.isEmpty else { return }
        let currentIndex = Self.centeredSlot(centeredWorkspaceID[monitorID], in: cards)
        let next = currentIndex + (deltaY < 0 ? 1 : -1)
        guard cards.indices.contains(next), next != currentIndex else { return }
        overviewScrollLastStepAt[monitorID] = now

        let current = cards[currentIndex]
        let target = cards[next]
        centeredWorkspaceID[monitorID] = target.workspaceID

        if current.workspaceID == engine.store.activeWorkspace(for: monitorID)?.id,
            current.tiledBoxes.isEmpty, current.floatingBoxes.isEmpty {
            engine.switchToWorkspace(
                target: .id(target.workspaceID),
                monitorID: monitorID,
                forceInstant: true
            )
            return
        }
        redrawAll()
    }

    static func centeredSlot(_ stored: Int?, in cards: [Engine.OverviewWorkspace]) -> Int {
        if let stored, let index = cards.firstIndex(where: { $0.workspaceID == stored }) {
            return index
        }
        return cards.firstIndex { $0.active } ?? 0
    }

    func centeredCardIndex(for monitorID: MonitorId, in cards: [Engine.OverviewWorkspace]) -> Int? {
        let index = Self.centeredSlot(centeredWorkspaceID[monitorID], in: cards)
        return cards.isEmpty ? nil : index
    }

    func select(_ id: WindowId) {
        selection = id
        redrawAll()
    }

    func commitSelection() {
        guard let id = selection else {
            close()
            return
        }
        engine.commitOverviewSelection(id)
        close()
    }

    func clickCard(at point: Point, monitorID: MonitorId) {
        guard let slot = resolveSlot(at: point, monitorID: monitorID),
            let plan = plans[slot.owner],
            let card = plan.workspaces.first(where: { $0.workspaceIndex == slot.workspaceIndex })
        else {
            close()
            return
        }
        if card.workspaceID != engine.store.activeWorkspace(for: slot.owner)?.id {
            engine.switchToWorkspace(target: .id(card.workspaceID), monitorID: slot.owner)
        }
        close()
    }

    func moveSelection(left: Bool) {
        moveSelection(horizontal: left ? -1 : 1)
    }

    func moveSelection(up: Bool) {
        moveSelection(vertical: up ? -1 : 1)
    }

    private func moveSelection(horizontal: Int = 0, vertical: Int = 0) {
        guard
            let current = selection,
            let currentLocation = location(of: current)
        else { return }

        let currentMonitor = currentLocation.monitor
        let currentFrame = frameInOverview(id: current) ?? Box()

        let horizontalAxis = horizontal != 0
        let forward = horizontalAxis ? horizontal > 0 : vertical > 0
        let origin: (Box) -> Double = horizontalAxis ? { $0.x } : { $0.y }
        let extent: (Box) -> Double = horizontalAxis ? { $0.width } : { $0.height }

        let candidates = allSelectableWindows(on: currentMonitor)
            .filter { $0.id != current }
            .filter { candidate in
                let frame = frameInOverview(id: candidate.id) ?? Box()
                return forward
                    ? origin(frame) >= origin(currentFrame) + extent(currentFrame) - 1
                    : origin(frame) + extent(frame) <= origin(currentFrame) + 1
            }
            .sorted { left, right in
                let leftFrame = frameInOverview(id: left.id) ?? Box()
                let rightFrame = frameInOverview(id: right.id) ?? Box()
                return origin(leftFrame) < origin(rightFrame)
            }
        if let nearest = candidates.first {
            selection = nearest.id
            redrawAll()
            return
        }

        guard let neighbor = adjacentMonitor(of: currentMonitor, horizontal: horizontal, vertical: vertical)
        else { return }
        let neighborFrame = plans[neighbor]?.monitor.frame ?? Box()
        let edge = forward ? origin(neighborFrame) : origin(neighborFrame) + extent(neighborFrame)

        let nearest = allSelectableWindows(on: neighbor)
            .min { left, right in
                let leftFrame = frameInOverview(id: left.id) ?? Box()
                let rightFrame = frameInOverview(id: right.id) ?? Box()
                let leftCenter = origin(leftFrame) + extent(leftFrame) / 2
                let rightCenter = origin(rightFrame) + extent(rightFrame) / 2
                return abs(leftCenter - edge) < abs(rightCenter - edge)
            }
        if let nearest {
            selection = nearest.id
            redrawAll()
        }
    }

    private struct SelectableWindow {
        let id: WindowId
    }

    private func allSelectableWindows(on monitorID: MonitorId) -> [SelectableWindow] {
        guard let plan = plans[monitorID] else { return [] }
        var result: [SelectableWindow] = []
        for workspace in plan.workspaces {
            result.append(contentsOf: workspace.tiledBoxes.keys.map { SelectableWindow(id: $0) })
            result.append(
                contentsOf: workspace.floatingBoxes
                    .filter { id, _ in isSelectableFloating(id) }
                    .keys
                    .map { SelectableWindow(id: $0) }
            )
        }
        return result
    }

    private func isSelectableFloating(_ id: WindowId) -> Bool {
        engine.catalog.records[id] != nil && engine.pinnedPlacements[id] == nil
    }

    private func location(of id: WindowId) -> (monitor: MonitorId, frame: Box)? {
        for (monitorID, plan) in plans {
            for workspace in plan.workspaces {
                if workspace.tiledBoxes[id] != nil || workspace.floatingBoxes[id] != nil {
                    return (monitorID, frameInOverview(id: id) ?? Box())
                }
            }
        }
        return nil
    }

    func frameInOverview(id: WindowId) -> Box? {
        guard let mapping = contentMapping(for: id) else { return nil }
        return OverviewModel.mapContentBox(mapping.card, mapping.height, mapping.contentWidth, mapping.logical)
    }

    func overviewScale(for id: WindowId) -> Double {
        guard
            let mapping = contentMapping(for: id),
            mapping.logical.width > 0,
            let frame = frameInOverview(id: id),
            frame.width > 0
        else { return 1 }
        return frame.width / mapping.logical.width
    }

    private struct ContentMapping {
        let card: Box
        let logical: Box
        let height: Double
        let contentWidth: Double
    }

    private func contentMapping(for id: WindowId) -> ContentMapping? {
        let ordered = plans.sorted { left, right in
            left.key == openMonitorID && right.key != openMonitorID
        }
        for (monitorID, monitorPlan) in ordered {
            guard
                let currentPlan = currentPlan(for: monitorID),
                let cardIndex = monitorPlan.workspaces.firstIndex(where: {
                    $0.tiledBoxes[id] != nil || $0.floatingBoxes[id] != nil
                })
            else { continue }
            let workspace = monitorPlan.workspaces[cardIndex]
            var card = currentPlan.workspaceCards.indices.contains(cardIndex)
                ? currentPlan.workspaceCards[cardIndex]
                : Box()
            if let presented = openMonitorID, monitorID != presented,
                let slice = sidebarLayout.slices.first(where: { $0.monitor.id == monitorID })
            {
                card = OverviewModel.sidebarRectFromLocal(card, slice: slice)
            }
            guard let logical = workspace.tiledBoxes[id] ?? workspace.floatingBoxes[id] else { continue }
            return ContentMapping(
                card: card,
                logical: logical,
                height: engine.tilingArea(for: monitorPlan.monitor).height,
                contentWidth: workspace.contentWidth
            )
        }
        return nil
    }

    private func adjacentMonitor(of monitorID: MonitorId, horizontal: Int, vertical: Int) -> MonitorId? {
        guard let source = engine.store.monitor(with: monitorID) else { return nil }

        var best: (MonitorId, Double)?
        for candidate in engine.store.monitors where candidate.id != monitorID {
            let verticallyAligned = source.frame.y < candidate.frame.y + candidate.frame.height
                && candidate.frame.y < source.frame.y + source.frame.height
            let horizontallyAligned = source.frame.x < candidate.frame.x + candidate.frame.width
                && candidate.frame.x < source.frame.x + source.frame.width

            if horizontal > 0, verticallyAligned, candidate.frame.x >= source.frame.x + source.frame.width - 1 {
                let distance = candidate.frame.x - source.frame.x
                if best == nil || distance < best!.1 {
                    best = (candidate.id, distance)
                }
            } else if horizontal < 0, verticallyAligned, candidate.frame.x + candidate.frame.width <= source.frame.x + 1 {
                let distance = source.frame.x - candidate.frame.x
                if best == nil || distance < best!.1 {
                    best = (candidate.id, distance)
                }
            } else if vertical > 0, horizontallyAligned, candidate.frame.y >= source.frame.y + source.frame.height - 1 {
                let distance = candidate.frame.y - source.frame.y
                if best == nil || distance < best!.1 {
                    best = (candidate.id, distance)
                }
            } else if vertical < 0, horizontallyAligned, candidate.frame.y + candidate.frame.height <= source.frame.y + 1 {
                let distance = source.frame.y - candidate.frame.y
                if best == nil || distance < best!.1 {
                    best = (candidate.id, distance)
                }
            }
        }
        return best?.0
    }

    struct PlacementPreview {
        let draggedID: WindowId
        let tiledDrag: Bool
        let sourceMonitor: MonitorId
        let sourceWorkspaceIndex: Int
        let sourceState: WorkspaceState
        let destinationMonitor: MonitorId
        let destinationWorkspaceIndex: Int
        let destinationState: WorkspaceState
        let previewBox: Box
    }

    private(set) var placementPreview: PlacementPreview?

    func updatePlacementPreview(id: WindowId, at point: Point, monitorID: MonitorId) {
        let previous = placementPreview
        placementPreview = planPlacementPreview(id: id, at: point, monitorID: monitorID)
        if let placementPreview {
            let key = "\(placementPreview.destinationMonitor):\(placementPreview.destinationWorkspaceIndex) "
                + "\(Int(placementPreview.previewBox.x))x\(Int(placementPreview.previewBox.y)) "
                + "\(Int(placementPreview.previewBox.width))x\(Int(placementPreview.previewBox.height))"
            let previousKey = previous.map { preview in
                "\(preview.destinationMonitor):\(preview.destinationWorkspaceIndex) "
                    + "\(Int(preview.previewBox.x))x\(Int(preview.previewBox.y)) "
                    + "\(Int(preview.previewBox.width))x\(Int(preview.previewBox.height))"
            }
            if previousKey != key {
                Trace.log("preview plan id=\(id) dest=\(key)")
            }
        } else if previous != nil {
            Trace.log("preview plan cleared id=\(id)")
        }
    }

    func clearPlacementPreview() {
        placementPreview = nil
    }

    private func planPlacementPreview(
        id: WindowId,
        at point: Point,
        monitorID: MonitorId
    ) -> PlacementPreview? {
        guard let record = engine.catalog.records[id] else { return nil }
        guard let source = engine.assignment(of: id) else { return nil }
        guard let slot = resolveSlot(at: point, monitorID: monitorID) else { return nil }
        let ownerID = slot.owner
        guard let owner = engine.store.monitor(with: ownerID) else { return nil }
        let destinationIndex = slot.workspaceIndex
        let contentPoint = slot.contentPoint
        let tiled = record.isTiled

        var sourceState = WorkspaceState()
        if tiled,
            engine.store.workspaces(for: source.monitor).indices.contains(source.index)
        {
            sourceState = Model.planRemoval(
                engine.store.workspaces(for: source.monitor)[source.index].state,
                id,
                policy: engine.modelPolicy(on: source.monitor)
            )
        }

        if !tiled {
            return PlacementPreview(
                draggedID: id,
                tiledDrag: false,
                sourceMonitor: source.monitor,
                sourceWorkspaceIndex: source.index,
                sourceState: sourceState,
                destinationMonitor: ownerID,
                destinationWorkspaceIndex: destinationIndex,
                destinationState: WorkspaceState(),
                previewBox: engine.floatingDropContentBox(
                    for: record, monitor: owner, contentPoint: contentPoint
                )
            )
        }

        guard let plannedState = engine.planOverviewDrop(
            id: id,
            intoMonitor: ownerID,
            workspaceIndex: destinationIndex,
            contentPoint: contentPoint
        ) else { return nil }
        let geometry = engine.layoutGeometry(plannedState, monitor: owner)
        guard let previewBox = geometry.boxes[id] else { return nil }

        return PlacementPreview(
            draggedID: id,
            tiledDrag: true,
            sourceMonitor: source.monitor,
            sourceWorkspaceIndex: source.index,
            sourceState: sourceState,
            destinationMonitor: ownerID,
            destinationWorkspaceIndex: destinationIndex,
            destinationState: plannedState,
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
        let monitorActiveFocused = engine.store.activeWorkspace(for: monitorID)?.state.focused
        guard let monitor = engine.store.monitor(with: monitorID),
            let pointer = engine.pointerLocation(),
            monitor.frame.contains(pointer)
        else {
            return Self.activePreviewDecision(
                pointerOnMonitor: false,
                hovered: nil,
                monitorActiveFocused: monitorActiveFocused,
                globalFocused: engine.focusedWindowID
            )
        }
        let local = Point(x: pointer.x - monitor.frame.x, y: pointer.y - monitor.frame.y)
        var hovered: WindowId?
        var hoveredOwner: MonitorId?
        if let slot = resolveSlot(at: local, monitorID: monitorID),
            let plan = plans[slot.owner],
            let workspace = plan.workspaces.first(where: { $0.workspaceIndex == slot.workspaceIndex })
        {
            hoveredOwner = slot.owner
            hovered = windowInWorkspace(at: slot.contentPoint, workspace: workspace)
        }
        let fallback = hoveredOwner.flatMap { engine.store.activeWorkspace(for: $0)?.state.focused }
            ?? monitorActiveFocused
        return Self.activePreviewDecision(
            pointerOnMonitor: true,
            hovered: hovered,
            monitorActiveFocused: fallback,
            globalFocused: engine.focusedWindowID
        )
    }

    func resolveSlot(
        at point: Point,
        monitorID: MonitorId
    ) -> (owner: MonitorId, workspaceIndex: Int, contentPoint: Point)? {
        if monitorID == openMonitorID {
            for slice in sidebarLayout.slices where slice.frame.contains(point) {
                guard let local = OverviewModel.sidebarPointToLocal(point, slice: slice),
                    let hit = hitTest(monitorID: slice.monitor.id, point: local),
                    let plan = plans[slice.monitor.id],
                    plan.workspaces.indices.contains(hit.workspaceIndex)
                else { return nil }
                let workspace = plan.workspaces[hit.workspaceIndex]
                return (slice.monitor.id, workspace.workspaceIndex, hit.contentPoint)
            }
        }
        guard let hit = hitTest(monitorID: monitorID, point: point),
            let plan = plans[monitorID],
            plan.workspaces.indices.contains(hit.workspaceIndex)
        else { return nil }
        let workspace = plan.workspaces[hit.workspaceIndex]
        return (monitorID, workspace.workspaceIndex, hit.contentPoint)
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
                    engine.tilingArea(for: monitorPlan.monitor).height,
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

    func windowInWorkspace(at content: Point, workspace: Engine.OverviewWorkspace) -> WindowId? {
        for (id, box) in workspace.floatingBoxes where isSelectableFloating(id) {
            if box.contains(content) { return id }
        }
        if let maximized = workspace.maximized,
            let box = workspace.tiledBoxes[maximized],
            box.contains(content)
        {
            return maximized
        }
        for (id, box) in workspace.tiledBoxes where box.contains(content) {
            return id
        }
        return nil
    }

    func window(at point: Point, monitorID: MonitorId) -> WindowId? {
        guard let slot = resolveSlot(at: point, monitorID: monitorID),
            let plan = plans[slot.owner],
            let workspace = plan.workspaces.first(where: { $0.workspaceIndex == slot.workspaceIndex })
        else { return nil }
        return windowInWorkspace(at: slot.contentPoint, workspace: workspace)
    }

    func drop(id: WindowId, at point: Point, monitorID: MonitorId) {
        Trace.log("overview drop begin id=\(id) point=(\(Int(point.x)),\(Int(point.y)))")
        clearPlacementPreview()
        guard let slot = resolveSlot(at: point, monitorID: monitorID) else { return }
        engine.overviewDrop(
            id: id,
            intoMonitor: slot.owner,
            workspaceIndex: slot.workspaceIndex,
            contentPoint: slot.contentPoint
        )
        rebuildPlans()
        redrawAll()
        Trace.log("overview drop end id=\(id)")
    }
}

final class OverlayPanel: NSPanel {
    private weak var coordinator: OverviewCoordinator?
    private let monitorID: MonitorId

    init(coordinator: OverviewCoordinator, monitorID: MonitorId) {
        self.coordinator = coordinator
        self.monitorID = monitorID

        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        level = .screenSaver
        ignoresMouseEvents = false
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let view = OverlayView(coordinator: coordinator, monitorID: monitorID)
        contentView = view
    }

    override var canBecomeKey: Bool { true }

    func resetTransientState() {
        (contentView as? OverlayView)?.resetInteraction()
    }
}

enum OverviewAppearance {
    static func contentReadyToPresent(
        wanted: Set<WindowId>,
        ready: Set<WindowId>,
        timedOut: Bool
    ) -> Bool {
        timedOut || wanted.isSubset(of: ready)
    }

    static func backdropOpacity(progress _: Double) -> Double {
        1
    }

    static let drawsWorkspaceChrome = false

    static func borderWidth(size: Double, scale: Double) -> CGFloat {
        CGFloat(max(2, (size * scale).rounded()))
    }

    static func cornerRadius(radius: Double, scale: Double) -> CGFloat {
        CGFloat(max(0, radius * scale))
    }

    static func color(_ hex: String) -> NSColor? {
        Config.rgbaHex(hex).map {
            NSColor(srgbRed: $0.red, green: $0.green, blue: $0.blue, alpha: $0.alpha)
        }
    }

    static func drawBorder(
        _ border: Config.BorderConfig,
        active: Bool,
        radius: Double,
        scale: Double,
        in context: CGContext,
        rect: CGRect
    ) {
        let width = borderWidth(size: border.size, scale: scale)
        guard width > 0, rect.width > width, rect.height > width else { return }
        let inner = rect.insetBy(dx: width, dy: width)
        guard !inner.isEmpty else { return }

        let outerRadius = cornerRadius(radius: radius, scale: scale)
        context.saveGState()
        context.addPath(
            CGPath(
                roundedRect: rect,
                cornerWidth: outerRadius,
                cornerHeight: outerRadius,
                transform: nil
            )
        )
        let innerRadius = max(0, outerRadius - width)
        context.addPath(
            CGPath(
                roundedRect: inner,
                cornerWidth: innerRadius,
                cornerHeight: innerRadius,
                transform: nil
            )
        )
        context.clip(using: .evenOdd)
        if active, let first = color(border.activeColor) {
            let second = color(border.activeColorSecondary) ?? first
            let angle = border.activeAngle * .pi / 180
            let dx = CGFloat(cos(angle))
            let dy = CGFloat(sin(angle))
            let reach = rect.width / 2 * abs(dx) + rect.height / 2 * abs(dy)
            let colors = [first.cgColor, second.cgColor] as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors,
                locations: [0, 1]
            ) {
                context.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: rect.midX - reach * dx, y: rect.midY - reach * dy),
                    end: CGPoint(x: rect.midX + reach * dx, y: rect.midY + reach * dy),
                    options: []
                )
            }
        } else {
            context.setFillColor((color(border.inactiveColor) ?? .black).cgColor)
            context.fill(rect)
        }
        context.restoreGState()
    }
}

struct OverviewDragGesture {
    private(set) var startPoint: Point?
    private(set) var currentPoint: Point?

    mutating func begin(at point: Point) {
        startPoint = point
        currentPoint = point
    }

    mutating func move(to point: Point) {
        currentPoint = point
    }

    mutating func reset() {
        startPoint = nil
        currentPoint = nil
    }

    func shouldDrop(at releasePoint: Point, threshold: Double = 4) -> Bool {
        guard let startPoint else { return false }
        return abs(startPoint.x - releasePoint.x) > threshold
            || abs(startPoint.y - releasePoint.y) > threshold
    }
}

final class OverlayView: NSView {
    private weak var coordinator: OverviewCoordinator?
    private let monitorID: MonitorId
    private var dragWindowID: WindowId?
    private var dragGesture = OverviewDragGesture()

    init(coordinator: OverviewCoordinator, monitorID: MonitorId) {
        self.coordinator = coordinator
        self.monitorID = monitorID
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("OverlayView is created programmatically")
    }

    func resetInteraction() {
        dragWindowID = nil
        dragGesture.reset()
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var needsPanelToBecomeKey: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let coordinator else { return }
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        drawDesktopBackground(context: context, progress: coordinator.progress)

        guard let plan = coordinator.plan(for: monitorID) else { return }
        guard let currentPlan = coordinator.currentPlan(for: monitorID) else { return }

        let progress = CGFloat(coordinator.progress)
        let centeredIndex = coordinator.centeredCardIndex(for: monitorID, in: plan.workspaces)

        for (index, workspace) in plan.workspaces.enumerated() {
            guard currentPlan.workspaceCards.indices.contains(index) else { continue }
            let card = currentPlan.workspaceCards[index]

            drawWindows(workspace: workspace, index: index, card: card, plan: plan, context: context)
        }

        for slice in coordinator.sidebarSlices(for: monitorID) {
            drawSidebarSlice(slice, context: context)
        }

        if let centeredIndex,
            currentPlan.workspaceCards.indices.contains(centeredIndex) {
            let card = currentPlan.workspaceCards[centeredIndex]
            let cardRect = CGRect(x: card.x, y: card.y, width: card.width, height: card.height)
            let radius = min(12, card.width * 0.03, card.height * 0.03)
            let path = CGPath(
                roundedRect: cardRect,
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            )
            context.setStrokeColor(
                NSColor.controlAccentColor.withAlphaComponent(0.45 * progress).cgColor
            )
            context.setLineWidth(2)
            context.addPath(path)
            context.strokePath()
        }

        if let selection = coordinator.selection, dragWindowID == nil,
            let frame = coordinator.frameInOverview(id: selection)
        {
            OverviewAppearance.drawBorder(
                coordinator.engine.config.border,
                active: true,
                radius: coordinator.engine.cornerRadius(for: selection),
                scale: coordinator.overviewScale(for: selection),
                in: context,
                rect: CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
            )
        }
        if let dragWindowID, let dragPoint = dragGesture.currentPoint,
            coordinator.placementPreview == nil
        {
            let size = coordinator.frameInOverview(id: dragWindowID) ?? Box(width: 120, height: 80)
            let ghostRect = CGRect(
                x: dragPoint.x - size.width / 2,
                y: dragPoint.y - size.height / 2,
                width: size.width,
                height: size.height
            )
            if let capture = coordinator.engine.capture.capture(for: dragWindowID),
                let image = capture.image()
            {
                context.saveGState()
                context.clip(to: ghostRect)
                context.translateBy(x: ghostRect.minX, y: ghostRect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.setAlpha(0.7)
                context.interpolationQuality = .high
                context.draw(
                    image,
                    in: CGRect(x: 0, y: 0, width: ghostRect.width, height: ghostRect.height)
                )
                context.restoreGState()
            } else {
                context.setFillColor(NSColor.white.withAlphaComponent(0.2).cgColor)
                context.fill(ghostRect)
            }
            OverviewAppearance.drawBorder(
                coordinator.engine.config.border,
                active: true,
                radius: coordinator.engine.cornerRadius(for: dragWindowID),
                scale: coordinator.overviewScale(for: dragWindowID),
                in: context,
                rect: ghostRect
            )
        }
    }

    private func drawDesktopBackground(context: CGContext, progress: Double) {
        context.setFillColor(
            NSColor.black.withAlphaComponent(
                CGFloat(OverviewAppearance.backdropOpacity(progress: progress))
            ).cgColor
        )
        context.fill(bounds)

        guard let coordinator,
            let screen = window?.screen,
            let image = coordinator.desktopImage(for: screen),
            image.size.width > 0, image.size.height > 0
        else { return }

        let scale = max(bounds.width / image.size.width, bounds.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        let destination = NSRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        image.draw(
            in: destination,
            from: .zero,
            operation: .copy,
            fraction: 1,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high]
        )
    }

    private func drawSidebarSlice(
        _ slice: OverviewModel.SidebarLayout.Slice,
        context: CGContext
    ) {
        guard let coordinator else { return }
        let frame = CGRect(
            x: slice.frame.x, y: slice.frame.y,
            width: slice.frame.width, height: slice.frame.height
        )
        let path = CGPath(roundedRect: frame, cornerWidth: 10, cornerHeight: 10, transform: nil)
        let fill: NSColor
        if let c = Config.rgbaHex(coordinator.engine.config.kitty.normalBackground) {
            fill = NSColor(
                srgbRed: CGFloat(c.red),
                green: CGFloat(c.green),
                blue: CGFloat(c.blue),
                alpha: 0.92
            )
        } else {
            fill = NSColor.black.withAlphaComponent(0.85)
        }
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.setFillColor(fill.cgColor)
        context.fill(frame)
        context.restoreGState()
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
        context.setLineWidth(1)
        context.addPath(path)
        context.strokePath()

        let ordinal = (coordinator.engine.store.monitors.firstIndex { $0.id == slice.monitor.id } ?? 0) + 1
        let label = "Display \(ordinal)" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.85),
        ]
        let size = label.size(withAttributes: attributes)
        label.draw(
            at: NSPoint(
                x: frame.midX - size.width / 2,
                y: slice.frame.y + (20 - size.height) / 2
            ),
            withAttributes: attributes
        )

        guard let plan = coordinator.plan(for: slice.monitor.id),
            let current = coordinator.currentPlan(for: slice.monitor.id)
        else { return }
        for (index, card) in current.workspaceCards.enumerated() {
            guard plan.workspaces.indices.contains(index) else { continue }
            let miniCard = OverviewModel.sidebarRectFromLocal(card, slice: slice)
            drawWindows(
                workspace: plan.workspaces[index],
                index: index,
                card: miniCard,
                plan: plan,
                context: context
            )
        }
        if let centered = coordinator.centeredCardIndex(for: slice.monitor.id, in: plan.workspaces),
            current.workspaceCards.indices.contains(centered)
        {
            let card = OverviewModel.sidebarRectFromLocal(current.workspaceCards[centered], slice: slice)
            let cardRect = CGRect(x: card.x, y: card.y, width: card.width, height: card.height)
            let radius = min(12, card.width * 0.03, card.height * 0.03)
            let highlight = CGPath(roundedRect: cardRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.setStrokeColor(NSColor.controlAccentColor.withAlphaComponent(0.45).cgColor)
            context.setLineWidth(1.5)
            context.addPath(highlight)
            context.strokePath()
        }
    }

    private func drawWindows(
        workspace: Engine.OverviewWorkspace,
        index: Int,
        card: Box,
        plan: OverviewCoordinator.MonitorPlan,
        context: CGContext
    ) {
        guard let coordinator else { return }
        let height = coordinator.engine.tilingArea(for: plan.monitor).height
        let plannedContentWidth = { (geometry: Geometry) -> Double in
            max(geometry.contentWidth, coordinator.engine.tilingArea(for: plan.monitor).width)
        }

        func drawBox(_ logical: Box, id: WindowId, contentWidth: Double) {
            let mapped = OverviewModel.mapContentBox(card, height, contentWidth, logical)
            let rect = CGRect(x: mapped.x, y: mapped.y, width: mapped.width, height: mapped.height)

            if let capture = coordinator.engine.capture.capture(for: id), let image = capture.image() {
                context.saveGState()
                context.clip(to: rect)
                context.translateBy(x: rect.minX, y: rect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.interpolationQuality = .high
                context.draw(
                    image,
                    in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height)
                )
                context.restoreGState()
            } else {
                context.setFillColor(NSColor(calibratedWhite: 0.75, alpha: 0.15).cgColor)
                context.fill(rect)
            }
            OverviewAppearance.drawBorder(
                coordinator.engine.config.border,
                active: coordinator.activePreviewID(for: plan.monitor.id) == id,
                radius: coordinator.engine.cornerRadius(for: id),
                scale: logical.width > 0 ? mapped.width / logical.width : 1,
                in: context,
                rect: rect
            )
        }

        func drawPreviewFrame(_ logical: Box, contentWidth: Double) {
            let mapped = OverviewModel.mapContentBox(card, height, contentWidth, logical)
            let rect = CGRect(x: mapped.x, y: mapped.y, width: mapped.width, height: mapped.height)
            let accent = OverviewAppearance.color(coordinator.engine.config.border.activeColor)
                ?? .controlAccentColor
            context.setFillColor(accent.withAlphaComponent(0.16).cgColor)
            context.fill(rect)
            context.setStrokeColor(accent.withAlphaComponent(0.95).cgColor)
            context.setLineWidth(4)
            context.stroke(rect)
        }

        func drawFloating(excluding excluded: WindowId?) {
            for (id, box) in workspace.floatingBoxes where id != excluded {
                drawBox(box, id: id, contentWidth: workspace.contentWidth)
            }
        }

        func drawMaximized(excluding excluded: WindowId?) {
            guard let maximized = workspace.maximized,
                maximized != excluded,
                let box = workspace.tiledBoxes[maximized]
            else { return }
            drawBox(box, id: maximized, contentWidth: workspace.contentWidth)
        }

        func drawPlannedMaximized(
            monitor: MonitorInfo,
            maximized: WindowId?,
            viewport: Double,
            excluding excluded: WindowId?,
            contentWidth: Double
        ) {
            guard let maximized, maximized != excluded else { return }
            let box = coordinator.engine.maximizedContentBox(monitor: monitor, viewport: viewport)
            drawBox(box, id: maximized, contentWidth: contentWidth)
        }

        if let preview = coordinator.placementPreview {
            let isDestination = preview.destinationMonitor == plan.monitor.id
                && preview.destinationWorkspaceIndex == workspace.workspaceIndex
            let isSource = preview.sourceMonitor == plan.monitor.id
                && preview.sourceWorkspaceIndex == workspace.workspaceIndex
            let engine = coordinator.engine

            if isDestination, preview.tiledDrag {
                let geometry = engine.layoutGeometry(preview.destinationState, monitor: plan.monitor)
                let contentWidth = plannedContentWidth(geometry)
                let destinationMaximized = engine.maximizedWindow(
                    monitorID: plan.monitor.id,
                    workspaceIndex: workspace.workspaceIndex
                )
                for (id, box) in geometry.boxes
                where id != preview.draggedID && id != destinationMaximized {
                    drawBox(box, id: id, contentWidth: contentWidth)
                }
                drawPlannedMaximized(
                    monitor: plan.monitor,
                    maximized: destinationMaximized,
                    viewport: preview.destinationState.viewport,
                    excluding: preview.draggedID,
                    contentWidth: contentWidth
                )
                drawFloating(excluding: preview.draggedID)
                drawPreviewFrame(preview.previewBox, contentWidth: contentWidth)
                return
            }
            if isDestination, !preview.tiledDrag {
                for (id, box) in workspace.tiledBoxes where id != workspace.maximized {
                    drawBox(box, id: id, contentWidth: workspace.contentWidth)
                }
                drawMaximized(excluding: preview.draggedID)
                drawFloating(excluding: preview.draggedID)
                drawPreviewFrame(preview.previewBox, contentWidth: workspace.contentWidth)
                return
            }
            if isSource, preview.tiledDrag {
                let geometry = engine.layoutGeometry(preview.sourceState, monitor: plan.monitor)
                let contentWidth = plannedContentWidth(geometry)
                let sourceMaximized = engine.maximizedWindow(
                    monitorID: plan.monitor.id,
                    workspaceIndex: workspace.workspaceIndex
                )
                for (id, box) in geometry.boxes where id != sourceMaximized {
                    drawBox(box, id: id, contentWidth: contentWidth)
                }
                drawPlannedMaximized(
                    monitor: plan.monitor,
                    maximized: sourceMaximized,
                    viewport: preview.sourceState.viewport,
                    excluding: preview.draggedID,
                    contentWidth: contentWidth
                )
                drawFloating(excluding: nil)
                return
            }
        }

        for (id, box) in workspace.tiledBoxes where id != workspace.maximized {
            drawBox(box, id: id, contentWidth: workspace.contentWidth)
        }
        drawMaximized(excluding: nil)
        drawFloating(excluding: nil)
    }

    override func mouseDown(with event: NSEvent) {
        guard let coordinator else { return }
        window?.makeKey()
        let local = convert(event.locationInWindow, from: nil)
        let point = Point(x: Double(local.x), y: Double(local.y))

        if let id = coordinator.window(at: point, monitorID: monitorID) {
            dragWindowID = id
            dragGesture.begin(at: point)
            Trace.log("overview drag begin id=\(id) point=(\(Int(point.x)),\(Int(point.y)))")
            coordinator.updatePlacementPreview(id: id, at: point, monitorID: monitorID)
        } else {
            Trace.log("overview mousedown miss point=(\(Int(point.x)),\(Int(point.y)))")
            coordinator.clickCard(at: point, monitorID: monitorID)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let coordinator, let dragWindowID else { return }
        let local = convert(event.locationInWindow, from: nil)
        let point = Point(x: Double(local.x), y: Double(local.y))
        dragGesture.move(to: point)
        coordinator.updatePlacementPreview(id: dragWindowID, at: point, monitorID: monitorID)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let coordinator else { return }
        let local = convert(event.locationInWindow, from: nil)
        let point = Point(x: Double(local.x), y: Double(local.y))

        let shouldDrop = dragGesture.shouldDrop(at: point)
        let dragged = dragWindowID
        dragWindowID = nil
        dragGesture.reset()
        coordinator.clearPlacementPreview()

        guard let dragged else { return }
        guard shouldDrop else {
            Trace.log("overview click-select id=\(dragged)")
            coordinator.select(dragged)
            coordinator.commitSelection()
            return
        }
        Trace.log("overview mouseup drop id=\(dragged) point=(\(Int(point.x)),\(Int(point.y)))")
        coordinator.drop(id: dragged, at: point, monitorID: monitorID)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let coordinator else { return }
        let local = convert(event.locationInWindow, from: nil)
        let point = Point(x: Double(local.x), y: Double(local.y))
        let target = OverviewCoordinator.scrollTargetMonitor(
            at: point,
            in: coordinator.sidebarSlices(for: monitorID),
            panel: monitorID,
            presenting: true
        )
        coordinator.scrollOverview(monitorID: target, deltaY: event.deltaY)
    }

    override func keyDown(with event: NSEvent) {
        guard let coordinator else { return }
        if event.keyCode == 53 {
            coordinator.close()
            return
        }
        switch event.specialKey {
        case .leftArrow:
            coordinator.moveSelection(left: true)
        case .rightArrow:
            coordinator.moveSelection(left: false)
        case .upArrow:
            coordinator.moveSelection(up: true)
        case .downArrow:
            coordinator.moveSelection(up: false)
        case .carriageReturn, .enter, .tab:
            coordinator.commitSelection()
        default:
            super.keyDown(with: event)
        }
    }
}

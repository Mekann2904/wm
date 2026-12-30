import AppKit
import CoreGraphics
import Foundation

import WmCore

extension OverviewCoordinator {
    func sidebarSlices(for monitorID: MonitorId) -> [OverviewModel.SidebarLayout.Slice] {
        monitorID == openMonitorID ? sidebarLayout.slices : []
    }

    func rebuildPlans() {
        plans.removeAll()
        let presented = openMonitorID
        sidebarLayout = presented.flatMap { id in
            monitor(with: id).map { monitor in
                OverviewModel.sidebarLayout(
                    panelWidth: monitor.frame.width,
                    panelHeight: monitor.frame.height,
                    sidebarFraction: OverviewModel.defaultSidebarFraction,
                    presented: id,
                    monitors: monitors
                )
            }
        } ?? OverviewModel.SidebarLayout(main: Box(), slices: [])
        for monitor in monitors {
            guard let snapshot = source.overviewWorkspaces(monitorID: monitor.id) else { continue }
            let outputWidth = monitor.id == presented
                ? sidebarLayout.main.width
                : monitor.frame.width
            let monitorHeight = source.tilingArea(for: monitor).height
            let contentBounds = snapshot.workspaces.map { workspace in
                Box(
                    x: 0,
                    y: 0,
                    width: workspace.contentWidth,
                    height: monitorHeight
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
        guard let base = plans[monitorID], let monitor = monitor(with: monitorID) else {
            return nil
        }
        let origin = Self.centeredSlot(centeredWorkspaceID[monitorID], in: base.workspaces)
        return OverviewModel.transition(
            base.finalPlan,
            base.outputWidth,
            monitor.frame.height,
            origin,
            progress
        )
    }

    func captureImageRefused() {
        revealWhenContentReady(timedOut: false)
    }

    func captureFrameArrived(id: WindowId) {
        guard isOpen else { return }
        // While the presented panel is still hidden waiting for the reveal gate, avoid scheduling
        // dirty-rect redraws: `revealWhenContentReady` will perform one full draw once ready.
        let awaitingReveal: Bool
        if let presentedID = openMonitorID, let panel = panels[presentedID] {
            awaitingReveal = panel.alphaValue == 0
        } else {
            awaitingReveal = panels.values.allSatisfy { $0.alphaValue == 0 }
        }
        if !awaitingReveal {
            var marked = false
            if let presentedID = openMonitorID, let panel = panels[presentedID] {
                for rect in overviewDirtyRects(for: id, on: presentedID) {
                    panel.contentView?.setNeedsDisplay(rect)
                    marked = true
                }
            } else {
                for (monitorID, panel) in panels {
                    for rect in overviewDirtyRects(for: id, on: monitorID) {
                        panel.contentView?.setNeedsDisplay(rect)
                        marked = true
                    }
                }
            }
            if !marked { redrawAll() }
        }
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
                source.tilingArea(for: monitorPlan.monitor).height,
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

    func desktopImage(for screen: NSScreen) -> CGImage? {
        if let wallpaperOverride { return wallpaperOverride(screen) }
        return host.desktopImage(for: screen)
    }

    func prefetchDesktopBackgrounds() {
        if let presentedID = openMonitorID, let screen = panels[presentedID]?.screen {
            _ = desktopImage(for: screen)
            return
        }
        for screen in NSScreen.screens {
            _ = desktopImage(for: screen)
        }
    }

    func precomposeDesktopBackgrounds() {
        if let presentedID = openMonitorID, let panel = panels[presentedID], let screen = panel.screen {
            if let image = desktopImage(for: screen) {
                awaitingWallpaper = false
                wallpaperPollAttempts = 0
                cancelWallpaperPoll()
                (panel.contentView as? OverlayView)?.precomposeBackdrop(image: image, progress: progress)
            } else if !awaitingWallpaper {
                awaitingWallpaper = true
                wallpaperPollAttempts = 0
                scheduleWallpaperPoll()
            }
            return
        }
        prefetchDesktopBackgrounds()
    }

    static func centeredSlot(_ stored: Int?, in cards: [OverviewWorkspace]) -> Int {
        if let stored, let index = cards.firstIndex(where: { $0.workspaceID == stored }) {
            return index
        }
        return cards.firstIndex { $0.active } ?? 0
    }

    func centeredCardIndex(for monitorID: MonitorId, in cards: [OverviewWorkspace]) -> Int? {
        let index = Self.centeredSlot(centeredWorkspaceID[monitorID], in: cards)
        return cards.isEmpty ? nil : index
    }

    func select(_ id: WindowId) {
        selection = id
        redrawAll()
    }

    func commitSelection() {
        guard coverWait == nil else { return }
        guard let id = selection else {
            close()
            return
        }
        let monitor = location(of: id)?.monitor ?? openMonitorID
        source.commitOverviewSelection(id)
        closeBehindCover(on: monitor)
    }

    func clickCard(at point: Point, monitorID: MonitorId) {
        guard coverWait == nil else { return }
        guard let slot = resolveSlot(at: point, monitorID: monitorID),
            let plan = plans[slot.owner],
            let card = plan.workspaces.first(where: { $0.address == slot.address })
        else {
            close()
            return
        }
        if card.workspaceID != source.activeWorkspace(on: slot.owner)?.id {
            source.switchToWorkspace(id: card.workspaceID, monitorID: slot.owner)
        }
        closeBehindCover(on: slot.owner)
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

        // Every frame is looked up once: the sort's comparator used to look two up per
        // comparison, each a pass over the plans. (Dec 18)
        let candidates = allSelectableWindows(on: currentMonitor)
            .filter { $0.id != current }
            .map { candidate in (candidate.id, frameInOverview(id: candidate.id) ?? Box()) }
            .filter { _, frame in
                forward
                    ? origin(frame) >= origin(currentFrame) + extent(currentFrame) - 1
                    : origin(frame) + extent(frame) <= origin(currentFrame) + 1
            }
            .sorted { left, right in
                Self.precedes(left.1, right.1, forward: forward, origin: origin, extent: extent)
            }
        if let nearest = candidates.first {
            selection = nearest.0
            redrawAll()
            return
        }

        guard let neighbor = adjacentMonitor(of: currentMonitor, horizontal: horizontal, vertical: vertical)
        else { return }
        let nearest = allSelectableWindows(on: neighbor)
            .map { candidate in (candidate.id, frameInOverview(id: candidate.id) ?? Box()) }
            .min { left, right in
                Self.precedes(left.1, right.1, forward: forward, origin: origin, extent: extent)
            }
        if let nearest {
            selection = nearest.0
            redrawAll()
        }
    }

    /// Whether `left` comes before `right` along one axis, counted from where an arrow enters:
    /// from the leading edge when the arrow moves forward, from the trailing edge when it moves
    /// back, so the first candidate is the window next to the one the arrow leaves. A card that
    /// ends before another begins is always the nearer one when moving back, whatever its size.
    private static func precedes(
        _ left: Box,
        _ right: Box,
        forward: Bool,
        origin: (Box) -> Double,
        extent: (Box) -> Double
    ) -> Bool {
        if forward { return origin(left) < origin(right) }
        return origin(left) + extent(left) > origin(right) + extent(right)
    }

    struct SelectableWindow {
        let id: WindowId
    }

    func allSelectableWindows(on monitorID: MonitorId) -> [SelectableWindow] {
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

    func isSelectableFloating(_ id: WindowId) -> Bool {
        host.records[id] != nil && !source.isPinned(id)
    }

    func location(of id: WindowId) -> (monitor: MonitorId, frame: Box)? {
        for (monitorID, plan) in plans {
            for workspace in plan.workspaces {
                if workspace.tiledBoxes[id] != nil || workspace.floatingBoxes[id] != nil {
                    return (monitorID, frameInOverview(id: id) ?? Box())
                }
            }
        }
        return nil
    }

    func overviewPlacement(for id: WindowId) -> (frame: Box, scale: Double)? {
        guard let mapping = contentMapping(for: id) else { return nil }
        let frame = OverviewModel.mapContentBox(mapping.card, mapping.height, mapping.contentWidth, mapping.logical)
        let scale = mapping.logical.width > 0 && frame.width > 0 ? frame.width / mapping.logical.width : 1
        return (frame, scale)
    }

    func frameInOverview(id: WindowId) -> Box? {
        overviewPlacement(for: id)?.frame
    }

    func overviewScale(for id: WindowId) -> Double {
        overviewPlacement(for: id)?.scale ?? 1
    }

    struct ContentMapping {
        let card: Box
        let logical: Box
        let height: Double
        let contentWidth: Double
    }

    private func contentMapping(for id: WindowId) -> ContentMapping? {
        func mapping(monitorID: MonitorId, monitorPlan: MonitorPlan) -> ContentMapping? {
            guard
                let currentPlan = currentPlan(for: monitorID),
                let cardIndex = monitorPlan.workspaces.firstIndex(where: {
                    $0.tiledBoxes[id] != nil || $0.floatingBoxes[id] != nil
                })
            else { return nil }
            let workspace = monitorPlan.workspaces[cardIndex]
            var card = currentPlan.workspaceCards.indices.contains(cardIndex)
                ? currentPlan.workspaceCards[cardIndex]
                : Box()
            if let presented = openMonitorID, monitorID != presented,
                let slice = sidebarLayout.slices.first(where: { $0.monitor.id == monitorID })
            {
                card = OverviewModel.sidebarRectFromLocal(card, slice: slice)
            }
            guard let logical = workspace.tiledBoxes[id] ?? workspace.floatingBoxes[id] else { return nil }
            return ContentMapping(
                card: card,
                logical: logical,
                height: source.tilingArea(for: monitorPlan.monitor).height,
                contentWidth: workspace.contentWidth
            )
        }
        if let presented = openMonitorID, let monitorPlan = plans[presented],
            let found = mapping(monitorID: presented, monitorPlan: monitorPlan)
        {
            return found
        }
        for (monitorID, monitorPlan) in plans where monitorID != openMonitorID {
            if let found = mapping(monitorID: monitorID, monitorPlan: monitorPlan) {
                return found
            }
        }
        return nil
    }

    private func adjacentMonitor(of monitorID: MonitorId, horizontal: Int, vertical: Int) -> MonitorId? {
        guard let origin = monitor(with: monitorID) else { return nil }

        var best: (MonitorId, Double)?
        for candidate in monitors where candidate.id != monitorID {
            let verticallyAligned = origin.frame.y < candidate.frame.y + candidate.frame.height
                && candidate.frame.y < origin.frame.y + origin.frame.height
            let horizontallyAligned = origin.frame.x < candidate.frame.x + candidate.frame.width
                && candidate.frame.x < origin.frame.x + origin.frame.width

            if horizontal > 0, verticallyAligned, candidate.frame.x >= origin.frame.x + origin.frame.width - 1 {
                let distance = candidate.frame.x - origin.frame.x
                if best == nil || distance < best!.1 {
                    best = (candidate.id, distance)
                }
            } else if horizontal < 0, verticallyAligned, candidate.frame.x + candidate.frame.width <= origin.frame.x + 1 {
                let distance = origin.frame.x - candidate.frame.x
                if best == nil || distance < best!.1 {
                    best = (candidate.id, distance)
                }
            } else if vertical > 0, horizontallyAligned, candidate.frame.y >= origin.frame.y + origin.frame.height - 1 {
                let distance = candidate.frame.y - origin.frame.y
                if best == nil || distance < best!.1 {
                    best = (candidate.id, distance)
                }
            } else if vertical < 0, horizontallyAligned, candidate.frame.y + candidate.frame.height <= origin.frame.y + 1 {
                let distance = origin.frame.y - candidate.frame.y
                if best == nil || distance < best!.1 {
                    best = (candidate.id, distance)
                }
            }
        }
        return best?.0
    }
}

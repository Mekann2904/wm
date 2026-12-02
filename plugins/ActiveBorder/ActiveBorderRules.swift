import AppKit
import Foundation
import WmCore

extension ActiveBorderController {
    /// What the ring's bitmap depends on. Moving the ring to another window of
    /// the same shape and radius draws nothing: the bitmap is already on screen.
    struct DrawKey: Equatable {
        var rect: NSRect
        var radius: Double
        var glow: Double
        var glowColor: String
        var border: Config.BorderConfig
    }

    static func redrawNeeded(drawn: DrawKey?, now: DrawKey) -> Bool {
        drawn != now
    }

    static func shouldTrack(
        focused: WindowId?,
        facts: WindowDecorationFacts,
        snapshot: WindowDecorationSnapshot,
        borderSize: Double
    ) -> Bool {
        guard focused != nil,
            facts.isManaged,
            !facts.overviewOpen,
            !snapshot.panelMaximized,
            !facts.solitary,
            borderSize > 0,
            !facts.focusedIsForeign,
            !snapshot.slideProxyActive,
            !facts.overlayRetreated
        else { return false }
        return true
    }

    static func ringFrame(
        _ frame: Box,
        monitors: [MonitorInfo],
        isParked: (Box) -> Bool
    ) -> Box? {
        if isParked(frame) { return nil }
        for monitor in monitors {
            let left = max(frame.x, monitor.frame.x)
            let top = max(frame.y, monitor.frame.y)
            let right = min(frame.x + frame.width, monitor.frame.x + monitor.frame.width)
            let bottom = min(frame.y + frame.height, monitor.frame.y + monitor.frame.height)
            if right - left >= Self.minimumVisibleEdge, bottom - top >= Self.minimumVisibleEdge {
                return frame
            }
        }
        return nil
    }

    static func placementFrame(
        queried: Box?,
        engineOwnsMotion: Bool,
        engineFrame: Box?,
        targetChanged: Bool,
        layout: Box?
    ) -> Box? {
        if engineOwnsMotion, let engineFrame { return engineFrame }
        return queried ?? (targetChanged ? layout : nil)
    }

    static func ringTarget(hovered: WindowId?, focused: WindowId?) -> WindowId? {
        hovered ?? focused
    }

    struct HoverKey: Equatable {
        var point: Point?
        var layoutGeneration: UInt
        var frameEvidence: UInt
        var panelOpen: Bool
        var panelSelected: WindowId?
        var panelMaximized: Bool
        var workspaceRouting: Int
        var writesInFlight: Bool
    }

    static func hoverCacheHit(key: HoverKey, cached: HoverKey?) -> Bool {
        key == cached
    }

    static func replyPlacesRing(
        stopped: Bool,
        targetIsCurrent: Bool,
        trackable: Bool
    ) -> Bool {
        !stopped && targetIsCurrent && trackable
    }

    static func fastPoll(
        targetChanged: Bool,
        slideInFlight: Bool,
        applierBusy: Bool,
        dragActive: Bool,
        recentObservedChange: Bool,
        recentInput: Bool,
        freshFrameEvidence: Bool
    ) -> Bool {
        targetChanged || slideInFlight || applierBusy || dragActive
            || recentObservedChange || recentInput || freshFrameEvidence
    }

    static func nextStableTicks(current: Int, fast: Bool) -> Int {
        fast ? 0 : current + 1
    }

    static func pollStride(stableTicks: Int) -> Int {
        if stableTicks < 120 { return 6 }
        if stableTicks < 600 { return 60 }
        return 300
    }

    static func evidenceIsFresh(notedAt: CFAbsoluteTime?, now: CFAbsoluteTime) -> Bool {
        guard let notedAt else { return false }
        return now - notedAt <= evidenceTTL
    }

    static let evidenceTTL: CFAbsoluteTime = 0.1

    static func outsideBorderFrame(window: Box, borderSize: Double, glowRadius: Double = 0) -> Box {
        let width = max(borderSize, 0) + max(glowRadius, 0)
        return Box(
            x: window.x - width,
            y: window.y - width,
            width: window.width + width * 2,
            height: window.height + width * 2
        )
    }

    static func glowRadius(_ settings: ActiveBorderSettings) -> Double {
        settings.glowColor.isEmpty ? 0.0 : max(0.0, settings.glowRadius)
    }

    static let minimumVisibleEdge: Double = 24

    static let changeHold: CFAbsoluteTime = 0.5
}

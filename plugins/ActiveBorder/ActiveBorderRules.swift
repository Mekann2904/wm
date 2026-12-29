import AppKit
import Foundation
import WmCore

extension ActiveBorderController {
    /// What the ring's bitmap depends on: its shape and look, never its place
    /// on screen. The panel is a window the window server moves for free, so a
    /// move with an unchanged shape redraws nothing and a resize redraws.
    struct DrawKey: Equatable {
        var size: NSSize
        var radius: Double
        var glow: Double
        var glowColor: String
        var border: Config.BorderConfig
        var occluders: [Box] = []
    }

    static func redrawNeeded(drawn: DrawKey?, now: DrawKey) -> Bool {
        drawn != now
    }

    /// The single place that turns the panel's rect into a repaint decision, so
    /// `show` and the self test share one rule and the origin cannot creep back in.
    static func drawKey(
        screenRect: NSRect,
        radius: Double,
        glow: Double,
        glowColor: String,
        border: Config.BorderConfig,
        occluders: [Box] = []
    ) -> DrawKey {
        DrawKey(
            size: screenRect.size, radius: radius, glow: glow, glowColor: glowColor,
            border: border, occluders: occluders
        )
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

    static func ringTarget(
        dragging: WindowId?,
        hovered: WindowId?,
        focused: WindowId?
    ) -> WindowId? {
        dragging ?? hovered ?? focused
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

    /// One window the window server lists above the ring's target.
    struct CoveringWindow: Equatable {
        var layer: Int
        var alpha: Double
        var frame: Box?
    }

    /// Keep the border above normal windows without drawing over floating panels.
    static let ringWindowLevel = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)

    /// The windows above the target that hide the target and not the ring. One
    /// above the ring's level hides the ring by itself and one at its level is
    /// the window server's to order, so neither is cut out.
    static func occluders(above windows: [CoveringWindow], ringLevel: Int) -> [Box] {
        windows.compactMap { window in
            guard window.layer < ringLevel, window.alpha > 0, let frame = window.frame
            else { return nil }
            return frame
        }
    }

    /// Each occluder's overlap with the ring, in coordinates whose origin is the
    /// ring's top-left corner, as the flipped view places it.
    static func occlusionClip(_ occluders: [Box], in ring: Box) -> [Box] {
        occluders.compactMap { occluder in
            let left = max(occluder.x, ring.x)
            let top = max(occluder.y, ring.y)
            let right = min(occluder.x + occluder.width, ring.x + ring.width)
            let bottom = min(occluder.y + occluder.height, ring.y + ring.height)
            guard right > left, bottom > top else { return nil }
            return Box(
                x: left - ring.x,
                y: top - ring.y,
                width: right - left,
                height: bottom - top
            )
        }
    }

    /// The windows above the target that the ring was last cut with, each where it is on
    /// screen, and the ring's frame at the read. The boxes are not kept relative to the ring:
    /// a covering window does not move with the ring, so a moved ring cuts with the whole ring
    /// until the next read instead of a hole where nothing covers it.
    struct Clip: Equatable {
        var target: WindowId
        var boxes: [Box]
        var frame: Box
    }

    /// The ring's frame kept on the screen that holds most of it. A window that touches a screen
    /// edge would have that side of its ring off the screen; there the ring runs just inside the
    /// window's edge instead. `inset` is the glow around the ring, which may leave the screen.
    static func onScreen(_ ring: Box, screens: [Box], inset: Double) -> Box {
        guard let screen = screens.max(by: { overlap($0, ring) < overlap($1, ring) }),
            overlap(screen, ring) > 0
        else { return ring }
        let left = max(ring.x, screen.x - inset)
        let top = max(ring.y, screen.y - inset)
        let right = min(ring.x + ring.width, screen.x + screen.width + inset)
        let bottom = min(ring.y + ring.height, screen.y + screen.height + inset)
        guard right > left, bottom > top else { return ring }
        return Box(x: left, y: top, width: right - left, height: bottom - top)
    }

    private static func overlap(_ a: Box, _ b: Box) -> Double {
        let width = min(a.x + a.width, b.x + b.width) - max(a.x, b.x)
        let height = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
        return width > 0 && height > 0 ? width * height : 0
    }

    /// The occluders the ring of `id` is drawn with: none when the clip was read for
    /// another target or another frame.
    static func occluders(of clip: Clip?, for id: WindowId, frame: Box) -> [Box] {
        guard let clip, clip.target == id, sameFrame(clip.frame, frame) else { return [] }
        return clip.boxes
    }

    private static func sameFrame(_ a: Box, _ b: Box) -> Bool {
        func close(_ x: Double, _ y: Double) -> Bool { abs(x - y) <= 0.5 }
        return close(a.x, b.x) && close(a.y, b.y) && close(a.width, b.width) && close(a.height, b.height)
    }

    struct StackingEvidence: Equatable {
        var target: WindowId?
        var frameEvidence: UInt
        var layoutGeneration: UInt
        var panelOpen: Bool
    }

    static func stackingQueryDue(
        evidenceChanged: Bool,
        since last: CFAbsoluteTime?,
        now: CFAbsoluteTime,
        busy: Bool,
        paused: Bool = false
    ) -> Bool {
        if busy { return false }
        guard let last else { return true }
        if now - last < stackingMinInterval { return false }
        let refreshInterval = paused ? pausedStackingRefreshInterval : stackingRefreshInterval
        return evidenceChanged || now - last >= refreshInterval
    }

    static let stackingMinInterval: CFAbsoluteTime = 0.1
    static let stackingRefreshInterval: CFAbsoluteTime = 1
    static let pausedStackingRefreshInterval: CFAbsoluteTime = 30

    static let minimumVisibleEdge: Double = 24

    static let changeHold: CFAbsoluteTime = 0.5
}

import AppKit
import Foundation

extension Engine {
    static func resolvedCornerRadius(
        defaultRadius: Double,
        overrides: [String: Double],
        serverRadius: Double?,
        bundleIdentifier: String?,
        ownerName: String?
    ) -> Double {
        if let bundleIdentifier, let radius = overrides[bundleIdentifier] {
            return radius
        }
        if let ownerName, let radius = overrides[ownerName] {
            return radius
        }
        if let serverRadius {
            return serverRadius
        }
        return defaultRadius
    }

    func cornerRadius(for id: WindowId?) -> Double {
        guard let id, let record = catalog.records[id] else {
            return config.border.cornerRadius
        }
        return Engine.resolvedCornerRadius(
            defaultRadius: config.border.cornerRadius,
            overrides: config.border.cornerRadiusOverrides,
            serverRadius: record.serverCornerRadius(),
            bundleIdentifier: record.resolvedBundleIdentifier(),
            ownerName: record.ownerName
        )
    }
}

public final class ActiveBorderController {
    unowned let engine: Engine

    private var panel: NSPanel?
    private var stopped = false
    private let ticker = DisplayTicker()
    private static let queryQueue = DispatchQueue(
        label: "mac-overflow-overview.active-border",
        qos: .userInitiated
    )
    private var queryInFlight = false
    private var lastObservedTarget: WindowId?
    private var shownID: WindowId?
    private var shownRect: NSRect = .zero
    private var lastChangeAt: CFAbsoluteTime = 0
    private var stableTicks = 0
    private var frameEvidenceAt: [WindowId: CFAbsoluteTime] = [:]
    private var frameEvidenceVersion: UInt = 0
    private var hoverMemo: (key: HoverKey, target: WindowId?)?
    private(set) var hoverMemoHits = 0
    private(set) var hoverMemoMisses = 0

    private static let changeHold: CFAbsoluteTime = 0.5

    public init(engine: Engine) {
        self.engine = engine
    }

    public func start() {
        stopped = false
        ticker.setHandler { [weak self] in
            self?.tick()
        }
        ticker.start()
    }

    public func stop() {
        stopped = true
        ticker.stop()
        panel?.orderOut(nil)
        shownID = nil
        shownRect = .zero
        frameEvidenceAt.removeAll()
        hoverMemo = nil
    }

    public func hideNow() {
        hide()
    }

    public func noteAppearanceChanged() {
        shownRect = .zero
        lastObservedTarget = nil
        hoverMemo = nil
        guard let view = panel?.contentView as? ActiveBorderView else { return }
        view.border = engine.config.border
        view.radius = engine.cornerRadius(for: engine.focusedWindowID)
        view.ringInset = ActiveBorderController.glowRadius(engine.config.border)
        view.needsDisplay = true
    }

    func noteExternalFrameChange(_ id: WindowId) {
        let now = CFAbsoluteTimeGetCurrent()
        frameEvidenceAt[id] = now
        frameEvidenceVersion &+= 1
        if frameEvidenceAt.count > 64 {
            frameEvidenceAt = frameEvidenceAt.filter { now - $0.value <= Self.evidenceTTL }
        }
    }

    static func shouldTrack(
        focused: WindowId?,
        isManaged: Bool,
        overviewOpen: Bool,
        borderSize: Double,
        panelMaximized: Bool = false,
        zenTarget: Bool = false,
        focusedIsForeign: Bool = false,
        slideProxyActive: Bool = false,
        overlayRetreated: Bool = false
    ) -> Bool {
        guard focused != nil,
            isManaged,
            !overviewOpen,
            !panelMaximized,
            !zenTarget,
            borderSize > 0,
            !focusedIsForeign,
            !slideProxyActive,
            !overlayRetreated
        else { return false }
        return true
    }

    static func ringFrame(
        _ frame: Box,
        monitors: [MonitorInfo],
        parker: Parker
    ) -> Box? {
        if parker.isParked(frame, monitors: monitors) { return nil }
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

    static func glowRadius(_ border: Config.BorderConfig) -> Double {
        border.activeGlowColor.isEmpty ? 0 : max(0, border.activeGlowRadius)
    }

    private static let minimumVisibleEdge: Double = 24

    private var currentTarget: WindowId? {
        ActiveBorderController.ringTarget(
            hovered: hoverTarget(at: engine.pointerLocation()),
            focused: engine.focusedWindowID
        )
    }

    func hoverTarget(at point: Point?) -> WindowId? {
        let key = ActiveBorderController.HoverKey(
            point: point,
            layoutGeneration: engine.layoutGeneration,
            frameEvidence: frameEvidenceVersion,
            panelOpen: engine.panel?.open ?? false,
            panelSelected: engine.panelSelectedWindow(),
            panelMaximized: engine.panelMaximized,
            workspaceRouting: {
                var fold = 0
                for monitor in engine.store.monitors {
                    fold = fold * 1_024 + engine.store.activeWorkspaceIndex(for: monitor.id) + 1
                }
                return fold
            }(),
            writesInFlight: engine.applier.hasPendingWork
        )
        if ActiveBorderController.hoverCacheHit(key: key, cached: hoverMemo?.key) {
            hoverMemoHits += 1
            return hoverMemo?.target
        }
        Trace.log("border hit-miss")
        hoverMemoMisses += 1
        let target = engine.ringHoverTarget(at: point)
        hoverMemo = (key, target)
        return target
    }

    private func shouldTrack(_ id: WindowId?) -> Bool {
        let overviewOpenOnTarget: Bool
        if let id, let record = engine.catalog.records[id], let monitor = engine.spaceMonitor(for: record)?.id {
            overviewOpenOnTarget = engine.overviewOpen(on: monitor)
        } else {
            overviewOpenOnTarget = engine.overlay?.isOpen ?? false
        }
        return Self.shouldTrack(
            focused: id,
            isManaged: id.map { engine.catalog.records[$0] != nil } ?? false,
            overviewOpen: overviewOpenOnTarget,
            borderSize: engine.config.border.size,
            panelMaximized: engine.panelMaximized,
            zenTarget: id.map { engine.isZenTarget($0) } ?? false,
            focusedIsForeign: id.map { engine.isForeignFocus($0) } ?? false,
            slideProxyActive: engine.workspaceSlideProxy.isActive,
            overlayRetreated: id.map { engine.isOverlayRetreatActive(for: $0) } ?? false
        )
    }

    private func tick() {
        guard engine.config.border.size > 0 else {
            hide()
            return
        }
        let target = currentTarget
        if let target, engine.isOverlayRetreatActive(for: target) {
            hide()
            return
        }
        let targetChanged = target != lastObservedTarget
        lastObservedTarget = target

        let tracking = shouldTrack(target)
        guard tracking else {
            hide()
            return
        }
        guard !engine.workspaceSlideProxy.isActive else {
            hide()
            return
        }

        if targetChanged, let target, let layout = engine.lastLayoutBoxes[target] {
            place(id: target, frame: layout)
        }

        let now = CFAbsoluteTimeGetCurrent()
        let fast = ActiveBorderController.fastPoll(
            targetChanged: targetChanged,
            slideInFlight: engine.slideInFlight,
            applierBusy: engine.applier.hasPendingWork,
            dragActive: engine.changes.hasActiveDrags,
            recentObservedChange: now - lastChangeAt < Self.changeHold,
            recentInput: engine.lastInputActivityAt.map { now - $0 < Self.changeHold } == true,
            freshFrameEvidence: ActiveBorderController.evidenceIsFresh(
                notedAt: target.flatMap { frameEvidenceAt[$0] },
                now: now
            )
        )
        stableTicks = ActiveBorderController.nextStableTicks(current: stableTicks, fast: fast)
        guard fast || stableTicks % ActiveBorderController.pollStride(stableTicks: stableTicks) == 0 else {
            return
        }
        guard !queryInFlight, let target else { return }

        if let applied = engine.inFlightAppliedFrame(target) {
            apply(id: target, frame: applied)
            return
        }

        queryInFlight = true
        Trace.log("border query id=\(target)")
        ActiveBorderController.queryQueue.async { [weak self, target] in
            let bounds = AXKernel.windowServerInfo(target)?.bounds
            DispatchQueue.main.async {
                self?.queryInFlight = false
                self?.apply(id: target, frame: bounds)
            }
        }
    }

    private func apply(id: WindowId, frame queriedFrame: Box?) {
        guard ActiveBorderController.replyPlacesRing(
            stopped: stopped,
            targetIsCurrent: currentTarget == id,
            trackable: shouldTrack(id)
        ) else {
            hide()
            return
        }
        let frame = ActiveBorderController.placementFrame(
            queried: queriedFrame,
            engineOwnsMotion: engine.slideInFlight(forWindow: id),
            engineFrame: engine.lastAppliedFrame(id),
            targetChanged: shownID != id,
            layout: engine.lastLayoutBoxes[id]
        )
        guard let frame else {
            hide()
            return
        }
        place(id: id, frame: frame)
    }

    private func place(id: WindowId, frame: Box) {
        guard ActiveBorderController.ringFrame(
            frame,
            monitors: engine.store.monitors,
            parker: engine.parker
        ) != nil else {
            hide()
            return
        }
        if let overlayFrame = engine.overlayInteractionFrame?(), overlayFrame.overlaps(frame) {
            hide()
            return
        }
        show(id: id, frame: frame)
    }

    private func show(id: WindowId, frame: Box) {
        guard let primaryMaxY = NSScreen.screens.first?.frame.maxY else { return }
        let glowPadding = ActiveBorderController.glowRadius(engine.config.border)
        let borderFrame = ActiveBorderController.outsideBorderFrame(
            window: frame,
            borderSize: engine.config.border.size,
            glowRadius: glowPadding
        )
        let rect = NSRect(
            x: borderFrame.x,
            y: primaryMaxY - (borderFrame.y + borderFrame.height),
            width: borderFrame.width,
            height: borderFrame.height
        )
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if let view = panel.contentView as? ActiveBorderView {
            view.radius = engine.cornerRadius(for: id)
            view.ringInset = glowPadding
        }

        let changedTarget = shownID != id || rect != shownRect
        if rect != shownRect {
            panel.setFrame(rect, display: false)
            shownRect = rect
        }
        if shownID != id || !panel.isVisible {
            panel.orderFrontRegardless()
            shownID = id
        }
        if changedTarget {
            lastChangeAt = CFAbsoluteTimeGetCurrent()
            panel.contentView?.needsDisplay = true
        }
    }

    private func hide() {
        guard shownID != nil else { return }
        panel?.orderOut(nil)
        shownID = nil
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = ActiveBorderView(frame: .zero)
        view.border = engine.config.border
        panel.contentView = view
        return panel
    }
}

private final class ActiveBorderView: NSView {
    var border = Config.BorderConfig()
    var radius: Double = 10
    var ringInset: Double = 0

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let glow = ActiveBorderController.glowRadius(border)
        let ringRect = bounds.insetBy(dx: glow, dy: glow)
        guard !ringRect.isEmpty else { return }
        if glow > 0, let components = Config.rgbaHex(border.activeGlowColor) {
            context.setShadow(
                offset: .zero,
                blur: glow,
                color: CGColor(
                    srgbRed: CGFloat(components.red),
                    green: CGFloat(components.green),
                    blue: CGFloat(components.blue),
                    alpha: CGFloat(components.alpha)
                )
            )
        }
        OverviewAppearance.drawBorder(
            border,
            active: true,
            radius: radius + border.size,
            scale: 1,
            in: context,
            rect: ringRect
        )
    }
}

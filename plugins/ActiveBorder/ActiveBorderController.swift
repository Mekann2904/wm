import AppKit
import Foundation
import WmCore

final class ActiveBorderController {
    private let observations: any WindowDecorationObservation
    private var config: Config
    private var settings: ActiveBorderSettings

    private var panel: NSPanel?
    private var stopped = false
    private let ticker = ActiveBorderTicker()
    private static let queryQueue = DispatchQueue(
        label: "wm.active-border",
        qos: .userInitiated
    )
    private var queryInFlight = false
    private var lastObservedTarget: WindowId?
    private var shownID: WindowId?
    private var shownRect: NSRect = .zero
    private var drawn: ActiveBorderController.DrawKey?
    private var lastChangeAt: CFAbsoluteTime = 0
    private var stableTicks = 0
    private var frameEvidenceAt: [WindowId: CFAbsoluteTime] = [:]
    private var frameEvidenceVersion: UInt = 0
    private var hoverMemo: (key: HoverKey, target: WindowId?)?
    private(set) var hoverMemoHits = 0
    private(set) var hoverMemoMisses = 0

    init(
        observations: any WindowDecorationObservation,
        config: Config,
        settings: ActiveBorderSettings
    ) {
        self.observations = observations
        self.config = config
        self.settings = settings
    }

    func start() {
        stopped = false
        observations.observe { [weak self] event in
            self?.receive(event)
        }
        ticker.setHandler { [weak self] in
            self?.tick()
        }
        ticker.start()
    }

    func stop() {
        stopped = true
        ticker.stop()
        panel?.orderOut(nil)
        shownID = nil
        shownRect = .zero
        drawn = nil
        frameEvidenceAt.removeAll()
        hoverMemo = nil
    }

    func reload(config: Config, settings: ActiveBorderSettings) {
        self.config = config
        self.settings = settings
        noteAppearanceChanged()
    }

    func hideNow() {
        hide()
    }

    private func receive(_ event: WindowDecorationEvent) {
        switch event {
        case .hide:
            hide()
        case .appearanceChanged(let config):
            self.config = config
            noteAppearanceChanged()
        case .externalFrameChange(let id):
            noteExternalFrameChange(id)
        }
    }

    private func noteAppearanceChanged() {
        shownRect = .zero
        drawn = nil
        lastObservedTarget = nil
        hoverMemo = nil
        guard let view = panel?.contentView as? ActiveBorderView else { return }
        view.border = config.border
        view.radius = observations.facts(for: observations.snapshot.focusedWindowID).cornerRadius
        view.glowColor = settings.glowColor
        view.glow = ActiveBorderController.glowRadius(settings)
        view.needsDisplay = true
    }

    func noteExternalFrameChange(_ id: WindowId) {
        let now = CFAbsoluteTimeGetCurrent()
        frameEvidenceAt[id] = now
        frameEvidenceVersion &+= 1
        if frameEvidenceAt.count > 64 {
            frameEvidenceAt = frameEvidenceAt.filter { now - $0.value <= ActiveBorderController.evidenceTTL }
        }
    }

    func hoverTarget(at point: Point?, snapshot: WindowDecorationSnapshot) -> WindowId? {
        let key = HoverKey(
            point: point,
            layoutGeneration: snapshot.layoutGeneration,
            frameEvidence: frameEvidenceVersion,
            panelOpen: snapshot.panelOpen,
            panelSelected: snapshot.panelSelectedWindow,
            panelMaximized: snapshot.panelMaximized,
            workspaceRouting: snapshot.workspaceRouting,
            writesInFlight: snapshot.writesInFlight
        )
        if ActiveBorderController.hoverCacheHit(key: key, cached: hoverMemo?.key) {
            hoverMemoHits += 1
            return hoverMemo?.target
        }
        hoverMemoMisses += 1
        let target = observations.hoverTarget(at: point)
        hoverMemo = (key, target)
        return target
    }

    private func tick() {
        let snapshot = observations.snapshot
        guard config.border.size > 0 else {
            hide()
            return
        }
        let target = ActiveBorderController.ringTarget(
            hovered: hoverTarget(at: snapshot.pointer, snapshot: snapshot),
            focused: snapshot.focusedWindowID
        )
        let facts = observations.facts(for: target)
        if let target, facts.overlayRetreated {
            hide()
            return
        }
        let targetChanged = target != lastObservedTarget
        lastObservedTarget = target

        let tracking = ActiveBorderController.shouldTrack(
            focused: target,
            facts: facts,
            snapshot: snapshot,
            borderSize: config.border.size
        )
        guard tracking else {
            hide()
            return
        }

        if targetChanged, let target, let layout = snapshot.layoutBoxes[target] {
            place(id: target, frame: layout, monitors: snapshot.monitors)
        }

        let now = CFAbsoluteTimeGetCurrent()
        let fast = ActiveBorderController.fastPoll(
            targetChanged: targetChanged,
            slideInFlight: snapshot.slideInFlight,
            applierBusy: snapshot.writesInFlight,
            dragActive: snapshot.dragActive,
            recentObservedChange: now - lastChangeAt < ActiveBorderController.changeHold,
            recentInput: snapshot.lastInputActivityAt.map {
                now - $0 < ActiveBorderController.changeHold
            } == true,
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

        if let applied = facts.inFlightAppliedFrame {
            apply(id: target, frame: applied)
            return
        }

        queryInFlight = true
        let observations = self.observations
        Self.queryQueue.async { [weak self, target, observations] in
            let bounds = observations.windowFrame(target)
            DispatchQueue.main.async {
                self?.queryInFlight = false
                self?.apply(id: target, frame: bounds)
            }
        }
    }

    private func apply(id: WindowId, frame queriedFrame: Box?) {
        let snapshot = observations.snapshot
        let facts = observations.facts(for: id)
        let hovered = hoverTarget(at: snapshot.pointer, snapshot: snapshot)
        guard ActiveBorderController.replyPlacesRing(
            stopped: stopped,
            targetIsCurrent: ActiveBorderController.ringTarget(
                hovered: hovered,
                focused: snapshot.focusedWindowID
            ) == id,
            trackable: ActiveBorderController.shouldTrack(
                focused: id,
                facts: facts,
                snapshot: snapshot,
                borderSize: config.border.size
            )
        ) else {
            hide()
            return
        }
        let frame = ActiveBorderController.placementFrame(
            queried: queriedFrame,
            engineOwnsMotion: facts.slideInFlight,
            engineFrame: facts.lastAppliedFrame,
            targetChanged: shownID != id,
            layout: facts.layoutBox
        )
        guard let frame else {
            hide()
            return
        }
        place(id: id, frame: frame, monitors: snapshot.monitors)
    }

    private func place(id: WindowId, frame: Box, monitors: [MonitorInfo]) {
        guard ActiveBorderController.ringFrame(
            frame,
            monitors: monitors,
            isParked: { [observations] frame in observations.isParked(frame) }
        ) != nil else {
            hide()
            return
        }
        if let overlayFrame = observations.interactionFrame(), overlayFrame.overlaps(frame) {
            hide()
            return
        }
        show(id: id, frame: frame)
    }

    private func show(id: WindowId, frame: Box) {
        guard let primaryMaxY = NSScreen.screens.first?.frame.maxY else { return }
        let glowPadding = ActiveBorderController.glowRadius(settings)
        let borderFrame = ActiveBorderController.outsideBorderFrame(
            window: frame,
            borderSize: config.border.size,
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
        let radius = observations.facts(for: id).cornerRadius
        if let view = panel.contentView as? ActiveBorderView {
            view.radius = radius
            view.glowColor = settings.glowColor
            view.glow = glowPadding
        }
        let appearance = ActiveBorderController.DrawKey(
            rect: rect, radius: radius, glow: glowPadding, glowColor: settings.glowColor,
            border: config.border
        )

        let changedTarget = shownID != id || rect != shownRect
        if rect != shownRect {
            panel.setFrame(rect, display: false)
            shownRect = rect
        }
        if shownID != id || !panel.isVisible {
            panel.orderFrontRegardless()
            shownID = id
        }
        if changedTarget { lastChangeAt = CFAbsoluteTimeGetCurrent() }
        if ActiveBorderController.redrawNeeded(drawn: drawn, now: appearance) {
            panel.contentView?.needsDisplay = true
            drawn = appearance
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
        view.border = config.border
        view.glowColor = settings.glowColor
        view.glow = ActiveBorderController.glowRadius(settings)
        panel.contentView = view
        return panel
    }
}

final class ActiveBorderTicker {
    final class Target: NSObject {
        var handler: (() -> Void)?
        @objc func fire() {
            handler?()
        }
    }

    private let target = Target()
    private var link: CADisplayLink?
    private var timer: Timer?

    func setHandler(_ handler: @escaping () -> Void) {
        target.handler = handler
    }

    func start() {
        guard link == nil, timer == nil else { return }
        if let screen = NSScreen.main {
            let link = screen.displayLink(target: target, selector: #selector(Target.fire))
            link.add(to: RunLoop.main, forMode: RunLoop.Mode.common)
            self.link = link
        } else {
            let timer = Timer(
                timeInterval: 1.0 / 60.0,
                target: target,
                selector: #selector(Target.fire),
                userInfo: nil,
                repeats: true
            )
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    func stop() {
        link?.invalidate()
        link = nil
        timer?.invalidate()
        timer = nil
    }
}

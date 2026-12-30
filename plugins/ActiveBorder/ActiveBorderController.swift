import AppKit
import CoreGraphics
import Foundation
import QuartzCore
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
    private var clip: ActiveBorderController.Clip?
    private var stackingQueriedAt: CFAbsoluteTime?
    private var stackingEvidence: ActiveBorderController.StackingEvidence?
    private var lastQueriedAt: CFAbsoluteTime = 0
    private var lastQueriedEvidence: ActiveBorderController.StackingEvidence?
    private static let minDragQueryInterval: CFTimeInterval = 0.016
    private var lastChangeAt: CFAbsoluteTime = 0
    private var stableTicks = 0
    // The stage trace follows a drag or a change and never the display refresh:
    // fresh evidence keeps a still ring at 60 Hz, and five lines a tick rotates
    // the 8 MB log every few minutes while the user works.
    private var traceStages = false
    private var frameEvidenceAt: [WindowId: CFAbsoluteTime] = [:]
    private var frameEvidenceVersion: UInt = 0
    private var hoverMemo: (key: HoverKey, target: WindowId?)?
    private(set) var hoverMemoHits = 0
    private(set) var hoverMemoMisses = 0
    private var lastSnapshot: WindowDecorationSnapshot?
    private(set) var pauses = 0
    private(set) var wakes = 0
    static let pauseAfter: CFAbsoluteTime = 3
    static let pauseStableTicks = 180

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
        ticker.displayID = { [weak self] in self?.ringDisplayID() }
        ticker.start()
    }

    /// How many times the ticker was told its display (a suite reads it).
    private(set) var displayAsks = 0

    /// The display the ring's panel is on, else the main screen's.
    private func ringDisplayID() -> MonitorId? {
        displayAsks += 1
        return panel.flatMap(\.screen).flatMap(tickerDisplayID(of:)) ?? NSScreen.main.flatMap(tickerDisplayID(of:))
    }

    func wake() {
        guard !stopped, ticker.isPaused else { return }
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.wake() }
            return
        }
        wakes += 1
        ticker.resume()
    }

    func stop() {
        stopped = true
        ticker.stop()
        panel?.orderOut(nil)
        shownID = nil
        shownRect = .zero
        drawn = nil
        lastQueriedEvidence = nil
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

    /// The frame the window server holds the ring's panel at while it shows. A bench compares it
    /// with the frame the controller asked for.
    var shownPanelFrame: NSRect? {
        panel.flatMap { $0.isVisible ? $0.frame : nil }
    }

    /// The view the ring is drawn by, for a bench that reads what Core Animation does with it.
    var panelContent: NSView? { panel?.contentView }

    /// Whether two snapshots ask for the same ring; monitors are left out
    /// because a display change publishes a layout, which announces itself.
    static func sameMoment(_ a: WindowDecorationSnapshot, _ b: WindowDecorationSnapshot?) -> Bool {
        guard let b else { return false }
        return a.focusedWindowID == b.focusedWindowID && a.pointer == b.pointer
            && a.overlayOpen == b.overlayOpen && a.panelOpen == b.panelOpen
            && a.panelSelectedWindow == b.panelSelectedWindow && a.panelMaximized == b.panelMaximized
            && a.layoutGeneration == b.layoutGeneration && a.layoutBoxes == b.layoutBoxes
            && a.workspaceRouting == b.workspaceRouting && a.writesInFlight == b.writesInFlight
            && a.slideInFlight == b.slideInFlight && a.slideProxyActive == b.slideProxyActive
            && a.dragActive == b.dragActive && a.lastInputActivityAt == b.lastInputActivityAt
    }

    private func receive(_ event: WindowDecorationEvent) {
        // Every note but hide needs a tick to show; the snapshot carries no
        // app-side frame, so the fallback alone would miss an external one.
        if case .hide = event {} else { wake() }
        switch event {
        case .hide:
            hide()
        case .appearanceChanged(let config):
            self.config = config
            noteAppearanceChanged()
        case .externalFrameChange(let id):
            noteExternalFrameChange(id)
        case .changed:
            break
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

    /// The window the ring should ring. While a drag or a resize is armed the
    /// interpreter names it, so the layout walk is skipped: during a drag that
    /// walk cannot reach the window, and its memo never hits because
    /// `frameEvidenceVersion` moves on every notification.
    func resolvedTarget(snapshot: WindowDecorationSnapshot) -> WindowId? {
        let dragging = snapshot.draggingWindow
        return ActiveBorderController.ringTarget(
            dragging: dragging,
            hovered: dragging == nil
                ? hoverTarget(at: snapshot.pointer, snapshot: snapshot)
                : nil,
            focused: snapshot.focusedWindowID
        )
    }

    func tick() {
        let snapshot = observations.snapshot
        let previous = lastSnapshot
        if ticker.isPaused {
            // The 1 Hz fallback: only a change no event announced gets here. The
            // ring's cut is read by a stacking query on a cadence, so a paused
            // look still runs the tick once that query is due.
            let changed = !ActiveBorderController.sameMoment(snapshot, previous)
            let stackingDue = ActiveBorderController.stackingQueryDue(
                evidenceChanged: false,
                since: stackingQueriedAt,
                now: CFAbsoluteTimeGetCurrent(),
                busy: snapshot.writesInFlight || snapshot.slideInFlight,
                paused: true
            )
            guard changed || stackingDue else { return }
            if changed {
                wakes += 1
                ticker.resume()
            }
        }
        defer {
            lastSnapshot = snapshot
            if !stopped, !ticker.isPaused, stableTicks >= ActiveBorderController.pauseStableTicks,
                ActiveBorderController.sameMoment(snapshot, previous),
                CFAbsoluteTimeGetCurrent() - lastChangeAt >= ActiveBorderController.pauseAfter,
                !queryInFlight
            {
                pauses += 1
                ticker.pause()
            }
        }
        guard config.border.size > 0 else {
            hide()
            stableTicks = ActiveBorderController.nextStableTicks(current: stableTicks, fast: false)
            return
        }
        let target = resolvedTarget(snapshot: snapshot)
        let facts = observations.facts(for: target)
        if target != nil, facts.overlayRetreated {
            hide()
            stableTicks = ActiveBorderController.nextStableTicks(current: stableTicks, fast: false)
            return
        }
        let targetChanged = target != lastObservedTarget
        lastObservedTarget = target
        traceStages = snapshot.dragActive || targetChanged

        let tracking = ActiveBorderController.shouldTrack(
            focused: target,
            facts: facts,
            snapshot: snapshot,
            borderSize: config.border.size
        )
        guard tracking else {
            hide()
            stableTicks = ActiveBorderController.nextStableTicks(current: stableTicks, fast: false)
            return
        }

        if targetChanged, let target, let layout = snapshot.layoutBoxes[target] {
            place(id: target, frame: layout, monitors: snapshot.monitors, covering: nil)
        }

        let now = CFAbsoluteTimeGetCurrent()
        let evidence = ActiveBorderController.StackingEvidence(
            target: target,
            frameEvidence: frameEvidenceVersion,
            layoutGeneration: snapshot.layoutGeneration,
            panelOpen: snapshot.panelOpen
        )
        let stackingDue = ActiveBorderController.stackingQueryDue(
            evidenceChanged: evidence != stackingEvidence,
            since: stackingQueriedAt,
            now: now,
            busy: snapshot.writesInFlight || snapshot.slideInFlight,
            paused: ticker.isPaused
        )
        let observedChange = now - lastChangeAt < ActiveBorderController.changeHold
        let inputChange = snapshot.lastInputActivityAt.map {
            now - $0 < ActiveBorderController.changeHold
        } == true
        let freshEvidence = ActiveBorderController.evidenceIsFresh(
            notedAt: target.flatMap { frameEvidenceAt[$0] },
            now: now
        )
        let fast = ActiveBorderController.fastPoll(
            targetChanged: targetChanged,
            slideInFlight: snapshot.slideInFlight,
            applierBusy: snapshot.writesInFlight,
            dragActive: snapshot.dragActive,
            recentObservedChange: observedChange,
            recentInput: inputChange,
            freshFrameEvidence: freshEvidence
        )
        stableTicks = ActiveBorderController.nextStableTicks(current: stableTicks, fast: fast)
        let polls = fast || stackingDue || stableTicks % ActiveBorderController.pollStride(stableTicks: stableTicks) == 0
        guard polls else { return }
        // A gated tick stays silent, so a trace at rest shows the polls and not the
        // display refresh.
        trace(
            "ring tick target=\(target.map { String($0) } ?? "none") fast=\(fast ? 1 : 0) cause=\(fastCause(targetChanged: targetChanged, slideInFlight: snapshot.slideInFlight, applierBusy: snapshot.writesInFlight, dragActive: snapshot.dragActive, observedChange: observedChange, inputChange: inputChange, freshEvidence: freshEvidence)) stable=\(stableTicks) inflight=\(queryInFlight ? 1 : 0)"
        )
        guard !queryInFlight, let target else { return }

        if let applied = facts.inFlightAppliedFrame {
            apply(id: target, frame: applied, covering: nil)
            return
        }

        // Throttle high-rate drag CG queries to ~60 Hz so 120 Hz ProMotion displays do not double
        // WindowServer polling during drags/resizes.
        if snapshot.dragActive, !targetChanged, now - lastQueriedAt < Self.minDragQueryInterval {
            return
        }
        // Outside drags, slides, writes, and stacking refreshes, skip repeated AX frame queries
        // during the post-input/change hold window once the current evidence state has been read.
        // Periodic rest-stride ticks (`!fast`) still run so silent external moves are caught.
        if fast, !snapshot.dragActive, !targetChanged, !stackingDue, !freshEvidence,
            !snapshot.writesInFlight, !snapshot.slideInFlight,
            shownID == target, lastQueriedEvidence == evidence
        {
            return
        }

        queryInFlight = true
        lastQueriedAt = now
        lastQueriedEvidence = evidence
        if stackingDue {
            stackingQueriedAt = now
            stackingEvidence = evidence
        }
        let source = snapshot.dragActive ? "cg" : "ax"
        Trace.recordRingQuery()
        trace("ring query target=\(target) source=\(source)")
        let observations = self.observations
        Self.queryQueue.async { [weak self, target, observations] in
            let bounds =
                source == "cg"
                ? (ActiveBorderController.observedFrame(target) ?? observations.windowFrame(target))
                : observations.windowFrame(target)
            let covering = stackingDue ? ActiveBorderController.coveringWindows(above: target) : nil
            DispatchQueue.main.async {
                self?.queryInFlight = false
                self?.apply(id: target, frame: bounds, covering: covering)
            }
        }
    }

    private static let dictTypeID = CFDictionaryGetTypeID()
    private static let numberTypeID = CFNumberGetTypeID()

    // During a drag the app answers an AX read with a frame it has not caught up
    // to: measured 11 pt behind the window server at the median and 18 pt at p90,
    // with the reply itself under a millisecond. The ring is drawn from the window
    // server's geometry, so it reads the same source while a window is armed.
    static func observedFrame(_ id: WindowId) -> Box? {
        guard let windowID = CGWindowID(exactly: id),
            let raw = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID)
        else { return nil }
        let count = CFArrayGetCount(raw)
        guard count > 0 else { return nil }
        let dictTypeID = Self.dictTypeID
        let numberTypeID = Self.numberTypeID
        let numberKey = Unmanaged.passUnretained(kCGWindowNumber).toOpaque()
        let boundsKey = Unmanaged.passUnretained(kCGWindowBounds).toOpaque()
        for index in 0..<count {
            guard let entryPtr = CFArrayGetValueAtIndex(raw, index) else { continue }
            let entryRef = Unmanaged<CFTypeRef>.fromOpaque(entryPtr).takeUnretainedValue()
            guard CFGetTypeID(entryRef) == dictTypeID else { continue }
            let dict = unsafeBitCast(entryRef, to: CFDictionary.self)
            guard let idPtr = CFDictionaryGetValue(dict, numberKey) else { continue }
            let idRef = Unmanaged<CFTypeRef>.fromOpaque(idPtr).takeUnretainedValue()
            guard CFGetTypeID(idRef) == numberTypeID else { continue }
            var foundID: Int64 = 0
            guard CFNumberGetValue(unsafeBitCast(idRef, to: CFNumber.self), .sInt64Type, &foundID),
                WindowId(bitPattern: foundID) == id
            else { continue }
            guard let boundsPtr = CFDictionaryGetValue(dict, boundsKey) else { return nil }
            let boundsRef = Unmanaged<CFTypeRef>.fromOpaque(boundsPtr).takeUnretainedValue()
            guard CFGetTypeID(boundsRef) == dictTypeID else { return nil }
            var rect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(
                unsafeBitCast(boundsRef, to: CFDictionary.self), &rect
            ) else { return nil }
            return Box(x: rect.origin.x, y: rect.origin.y, width: rect.size.width, height: rect.size.height)
        }
        return nil
    }

    private func apply(id: WindowId, frame queriedFrame: Box?, covering: [CoveringWindow]?) {
        trace(
            "ring reply target=\(id) queried=\(queriedFrame.map { traceBox($0.x, $0.y, $0.width, $0.height) } ?? "none")"
        )
        let snapshot = observations.snapshot
        let facts = observations.facts(for: id)
        let targetIsCurrent = resolvedTarget(snapshot: snapshot) == id
        let trackable = ActiveBorderController.shouldTrack(
            focused: id,
            facts: facts,
            snapshot: snapshot,
            borderSize: config.border.size
        )
        guard ActiveBorderController.replyPlacesRing(
            stopped: stopped,
            targetIsCurrent: targetIsCurrent,
            trackable: trackable
        ) else {
            trace(
                "ring apply target=\(id) rejected=\(stopped ? "stopped" : (targetIsCurrent ? "untrackable" : "stale-target"))"
            )
            if stopped || targetIsCurrent || shownID == id { hide() }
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
            trace("ring apply target=\(id) rejected=no-frame")
            hide()
            return
        }
        place(id: id, frame: frame, monitors: snapshot.monitors, covering: covering)
    }

    private func place(
        id: WindowId,
        frame: Box,
        monitors: [MonitorInfo],
        covering: [CoveringWindow]?
    ) {
        guard ActiveBorderController.ringFrame(
            frame,
            monitors: monitors,
            isParked: { [observations] frame in observations.isParked(frame) }
        ) != nil else {
            trace("ring place target=\(id) rejected=offscreen")
            hide()
            return
        }
        if let overlayFrame = observations.interactionFrame(), overlayFrame.overlaps(frame) {
            trace("ring place target=\(id) rejected=overlay")
            hide()
            return
        }
        show(id: id, frame: frame, monitors: monitors, covering: covering)
    }

    private func show(id: WindowId, frame: Box, monitors: [MonitorInfo], covering: [CoveringWindow]?) {
        guard let primaryMaxY = NSScreen.screens.first?.frame.maxY else { return }
        let glowPadding = ActiveBorderController.glowRadius(settings)
        let borderFrame = ActiveBorderController.onScreen(
            ActiveBorderController.outsideBorderFrame(
                window: frame,
                borderSize: config.border.size,
                glowRadius: glowPadding
            ),
            screens: monitors.map(\.frame),
            inset: glowPadding
        )
        let rect = NSRect(
            x: borderFrame.x,
            y: primaryMaxY - (borderFrame.y + borderFrame.height),
            width: borderFrame.width,
            height: borderFrame.height
        )
        let panel = self.panel ?? makePanel()
        self.panel = panel
        if let covering {
            clip = ActiveBorderController.Clip(
                target: id,
                boxes: ActiveBorderController.occlusionClip(
                    ActiveBorderController.occluders(
                        above: covering,
                        ringLevel: ActiveBorderController.ringWindowLevel.rawValue
                    ),
                    in: borderFrame
                ),
                frame: borderFrame
            )
        }
        let occluders = ActiveBorderController.occluders(of: clip, for: id, frame: borderFrame)
        let radius = observations.facts(for: id).cornerRadius
        if let view = panel.contentView as? ActiveBorderView {
            view.radius = radius
            view.glowColor = settings.glowColor
            view.glow = glowPadding
            view.occluders = occluders
        }
        let appearance = ActiveBorderController.drawKey(
            screenRect: rect, radius: radius, glow: glowPadding, glowColor: settings.glowColor,
            border: config.border, occluders: occluders
        )

        let changedTarget = shownID != id || rect != shownRect
        let moved = rect != shownRect
        if moved {
            panel.setFrame(rect, display: false)
            shownRect = rect
        }
        if shownID != id || !panel.isVisible {
            panel.orderFrontRegardless()
            shownID = id
        }
        // The panel can cross to another display when it is placed, and a link keeps time with
        // the screen it was made from: it is told its display here, not at every tick. (Dec 18)
        if moved { ticker.start() }
        if changedTarget { lastChangeAt = CFAbsoluteTimeGetCurrent() }
        let redraw = ActiveBorderController.redrawNeeded(drawn: drawn, now: appearance)
        if redraw {
            panel.contentView?.needsDisplay = true
            drawn = appearance
        }
        trace(
            "ring place target=\(id) panel=\(traceBox(rect.minX, rect.minY, rect.width, rect.height))"
        )
        trace("ring redraw target=\(id) state=\(redraw ? "taken" : "skipped")")
    }

    private func hide() {
        guard shownID != nil else { return }
        panel?.orderOut(nil)
        (panel?.contentView as? ActiveBorderView)?.releaseTransientMasks()
        shownID = nil
        drawn = nil
        clip = nil
    }

    private func trace(_ message: @autoclosure () -> String) {
        guard traceStages else { return }
        Trace.log(message())
    }

    private func makePanel() -> NSPanel {
        let panel = ActiveBorderPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = ActiveBorderController.ringWindowLevel
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.colorSpace = .sRGB
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let view = ActiveBorderView(frame: .zero)
        view.border = config.border
        view.glowColor = settings.glowColor
        view.glow = ActiveBorderController.glowRadius(settings)
        panel.contentView = view
        return panel
    }

    /// The window server's front-to-back list of the windows above `id`, which
    /// is the front-to-back prefix of its full list. The query makes the window
    /// server commit what is pending first, 25-50 ms while a glide or a slide
    /// streams its frames, so it runs where that wait cannot hold up the main
    /// thread that streams them.
    private static func coveringWindows(above id: WindowId) -> [CoveringWindow]? {
        guard let windowID = CGWindowID(exactly: id),
            let raw = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], windowID)
        else { return nil }
        let count = CFArrayGetCount(raw)
        var windows: [CoveringWindow] = []
        windows.reserveCapacity(count)
        let dictTypeID = Self.dictTypeID
        let numberTypeID = Self.numberTypeID
        let boundsKey = Unmanaged.passUnretained(kCGWindowBounds).toOpaque()
        let layerKey = Unmanaged.passUnretained(kCGWindowLayer).toOpaque()
        let alphaKey = Unmanaged.passUnretained(kCGWindowAlpha).toOpaque()
        for index in 0..<count {
            guard let entryPtr = CFArrayGetValueAtIndex(raw, index) else { continue }
            let entryRef = Unmanaged<CFTypeRef>.fromOpaque(entryPtr).takeUnretainedValue()
            guard CFGetTypeID(entryRef) == dictTypeID else { continue }
            let dict = unsafeBitCast(entryRef, to: CFDictionary.self)

            var bounds: Box?
            if let boundsPtr = CFDictionaryGetValue(dict, boundsKey) {
                let boundsRef = Unmanaged<CFTypeRef>.fromOpaque(boundsPtr).takeUnretainedValue()
                if CFGetTypeID(boundsRef) == dictTypeID {
                    var rect = CGRect.zero
                    if CGRectMakeWithDictionaryRepresentation(
                        unsafeBitCast(boundsRef, to: CFDictionary.self), &rect
                    ) {
                        bounds = Box(
                            x: Double(rect.origin.x),
                            y: Double(rect.origin.y),
                            width: Double(rect.size.width),
                            height: Double(rect.size.height)
                        )
                    }
                }
            }

            var layer = 0
            if let layerPtr = CFDictionaryGetValue(dict, layerKey) {
                let layerRef = Unmanaged<CFTypeRef>.fromOpaque(layerPtr).takeUnretainedValue()
                if CFGetTypeID(layerRef) == numberTypeID {
                    var value: Int64 = 0
                    if CFNumberGetValue(unsafeBitCast(layerRef, to: CFNumber.self), .sInt64Type, &value) {
                        layer = Int(value)
                    }
                }
            }

            var alpha = 1.0
            if let alphaPtr = CFDictionaryGetValue(dict, alphaKey) {
                let alphaRef = Unmanaged<CFTypeRef>.fromOpaque(alphaPtr).takeUnretainedValue()
                if CFGetTypeID(alphaRef) == numberTypeID {
                    var value = 1.0
                    if CFNumberGetValue(unsafeBitCast(alphaRef, to: CFNumber.self), .float64Type, &value) {
                        alpha = value
                    }
                }
            }

            windows.append(CoveringWindow(layer: layer, alpha: alpha, frame: bounds))
        }
        return windows
    }
}

/// The ring's panel keeps the frame it is given. AppKit moves a window whose top reaches into
/// the menu bar's room back below it, which pushed the ring of a window at the top of a screen
/// down: its top lay over the window and the side rings lost their upper ends.
final class ActiveBorderPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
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
    private var fallback: Timer?
    private(set) var isPaused = false
    /// Cap active-border display links at 60 Hz so 120 Hz ProMotion displays do not double wakeups
    /// while drag queries are already throttled to 60 Hz.
    static let preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    /// The display the ticks are to keep time with.
    var displayID: () -> MonitorId? = { NSScreen.main.flatMap(tickerDisplayID(of:)) }
    /// The display the last start kept time with.
    private(set) var boundDisplayID: MonitorId?

    func setHandler(_ handler: @escaping () -> Void) {
        target.handler = handler
    }

    /// Stops the display link; a 1 Hz timer keeps calling the handler so the
    /// tick can notice a change no event announced.
    func pause() {
        guard !isPaused else { return }
        link?.invalidate()
        link = nil
        timer?.invalidate()
        timer = nil
        let fallback = Timer(timeInterval: 5.0, repeats: true) { [target] _ in target.fire() }
        fallback.tolerance = 1.0
        RunLoop.main.add(fallback, forMode: .common)
        self.fallback = fallback
        isPaused = true
    }

    func resume() {
        guard isPaused else { return }
        fallback?.invalidate()
        fallback = nil
        isPaused = false
        start()
    }

    /// Starts the ticks, or moves a running ticker's display link to the display it is now told: a
    /// link keeps time with the screen it was made from.
    func start() {
        guard !isPaused else { return }
        let wanted = displayID()
        if link != nil || timer != nil {
            guard wanted != boundDisplayID else { return }
            link?.invalidate()
            link = nil
            timer?.invalidate()
            timer = nil
        }
        boundDisplayID = wanted
        let screen = wanted.flatMap { id in NSScreen.screens.first { tickerDisplayID(of: $0) == id } } ?? NSScreen.main
        if let screen {
            let link = screen.displayLink(target: target, selector: #selector(Target.fire))
            link.preferredFrameRateRange = Self.preferredFrameRateRange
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
        fallback?.invalidate()
        fallback = nil
        isPaused = false
    }
}

func tickerDisplayID(of screen: NSScreen) -> MonitorId? {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
}

/// The first input `fastPoll` would have stopped at, named for the trace line.
private func fastCause(
    targetChanged: Bool,
    slideInFlight: Bool,
    applierBusy: Bool,
    dragActive: Bool,
    observedChange: Bool,
    inputChange: Bool,
    freshEvidence: Bool
) -> String {
    if targetChanged { return "target" }
    if slideInFlight { return "slide" }
    if applierBusy { return "busy" }
    if dragActive { return "drag" }
    if observedChange { return "observed" }
    if inputChange { return "input" }
    if freshEvidence { return "evidence" }
    return "none"
}

private func traceBox(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> String {
    String(format: "%.1f,%.1f,%.1f,%.1f", x, y, width, height)
}

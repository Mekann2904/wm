import WmCore
import AppKit
import CoreGraphics

import Foundation

final class OverviewCoordinator: OverviewPresenting {
    let source: any OverviewSource
    let host: any PluginHost
    /// The configuration as it is now, so that a reload reaches the next draw.
    let readConfig: () -> Config
    var config: Config { readConfig() }
    var panels: [MonitorId: OverlayPanel] = [:]
    private var displayLink: DisplayTicker?
    private var transitionStart: CFAbsoluteTime?
    private var transitionFrom: Double = 0
    private var transitionTo: Double = 0
    private var presentationTimeout: DispatchWorkItem?
    private var allCardsTimeout: DispatchWorkItem?
    private var waitForAllCards = false
    var awaitingWallpaper = false
    var wallpaperOverride: ((NSScreen) -> CGImage?)?
    private var wallpaperPollWork: DispatchWorkItem?
    var wallpaperPollAttempts = 0
    private var isRevealed = false
    private var eventRefreshScheduled = false
    var lastRefreshFingerprint: RefreshFingerprint?
    private static let wallpaperPollInterval: TimeInterval = 0.02
    private static let maxWallpaperPollAttempts = 25
    /// The switch an open overlay asked for and waits on, with the end of its wait.
    private(set) var coverWait: (monitor: MonitorId, deadline: CFAbsoluteTime)?
    var coverWaitLimit: CFTimeInterval = 0.5
    private(set) var progress: Double = 0
    public private(set) var isOpen = false {
        didSet { if isOpen != oldValue { onOpennessChanged?(isOpen) } }
    }
    public var onOpennessChanged: ((Bool) -> Void)?
    public internal(set) var selection: WindowId?
    public private(set) var openedAt: CFAbsoluteTime?
    public private(set) var lastReveal: OverviewReveal?

    var centeredWorkspaceID: [MonitorId: Int] = [:]

    struct MonitorPlan {
        let monitor: MonitorInfo
        let workspaces: [OverviewWorkspace]
        let outputWidth: Double
        var finalPlan: OverviewPlan
    }

    var plans: [MonitorId: MonitorPlan] = [:]
    var sidebarLayout = OverviewModel.SidebarLayout(main: Box(), slices: [])

    struct PlacementPreview {
        let draggedID: WindowId
        let tiledDrag: Bool
        let sourceMonitor: MonitorId
        let sourceWorkspaceIndex: Int
        let sourceState: WorkspaceState
        let sourceGeometry: Geometry?
        let destinationMonitor: MonitorId
        let destinationWorkspaceIndex: Int
        let destinationState: WorkspaceState
        let destinationGeometry: Geometry?
        let previewBox: Box
    }

    var placementPreview: PlacementPreview?

    private func makeTicker() -> DisplayTicker {
        let ticker = DisplayTicker()
        ticker.setHandler { [weak self] in
            self?.transitionTick()
        }
        return ticker
    }

    private var duration: Double { config.animationDurationMs / 1000.0 }
    /// The transition reads the curve every frame; the configuration is read and the curve baked
    /// once per configuration. (Dec 18: every frame of a transition read the configuration and
    /// baked 255 points.)
    private var easingCache: (config: Config, curve: BezierCurve)?
    private var easing: BezierCurve {
        let current = config
        if let easingCache, easingCache.config == current { return easingCache.curve }
        let curve = current.bezier
        easingCache = (current, curve)
        return curve
    }
    var maximumScale: Double { config.overviewMaximumScale }

    public init(source: any OverviewSource, host: any PluginHost, readConfig: @escaping () -> Config) {
        self.source = source
        self.host = host
        self.readConfig = readConfig
    }

    var monitors: [MonitorInfo] { host.monitors }

    func monitor(with id: MonitorId) -> MonitorInfo? {
        monitors.first { $0.id == id }
    }


    public func toggle() {
        isOpen ? close() : open()
    }

    private(set) var openMonitorID: MonitorId?

    public func open() {
        guard !isOpen else { return }
        FileHandle.standardError.write(
            Data("[wm] overview: open\n".utf8)
        )
        isOpen = true
        openMonitorID = Self.presentedMonitor(
            trigger: source.inputMonitorID(),
            available: monitors.map(\.id)
        )
        if let focused = host.focusedWindowID,
            host.assignment(of: focused)?.monitor == openMonitorID
        {
            selection = focused
        } else if let presented = openMonitorID,
            let workspace = source.activeWorkspace(on: presented),
            let anchor = workspace.state.focused ?? workspace.state.columns.first?.first
        {
            selection = anchor
        } else {
            selection = firstWindow()
        }
        centeredWorkspaceID.removeAll()
        progress = 1
        transitionStart = nil
        stopDisplayLink()
        openedAt = CFAbsoluteTimeGetCurrent()
        ensurePanels()
        // Start composing the Retina backdrop off the main thread immediately so it runs in
        // parallel with capture setup, window snapshots, and panel ordering.
        precomposeDesktopBackgrounds()
        source.setOverview(open: true, monitorID: openMonitorID)
        rebuildPanels(initialAlpha: 0, ensure: false)
        precomposeDesktopBackgrounds()
        schedulePresentationTimeout()
        revealWhenContentReady(timedOut: false)
    }

    public func prewarm() {
        guard !isOpen else { return }
        // Warm CoreText/font metrics without allocating full-screen OverlayPanel IOSurfaces while
        // the overview is closed; panels are created on demand when open() runs and released on close.
        OverlayView.prewarmTextMetrics()
    }

    public func close(immediate _: Bool = false) {
        guard isOpen || progress > 0 else { return }
        FileHandle.standardError.write(
            Data("[wm] overview: close\n".utf8)
        )
        isOpen = false
        isRevealed = false
        openMonitorID = nil
        coverWait = nil
        allCardsTimeout?.cancel()
        allCardsTimeout = nil
        waitForAllCards = false
        eventRefreshScheduled = false
        lastRefreshFingerprint = nil
        presentationTimeout?.cancel()
        presentationTimeout = nil
        selection = nil
        centeredWorkspaceID.removeAll()
        clearPlacementPreview()
        // A press still down outlives the close; its release must find no drag to end. (Dec 18)
        for panel in panels.values { panel.resetTransientState() }

        progress = 0
        transitionStart = nil
        stopDisplayLink()
        finishTransition()
        source.setOverview(open: false, monitorID: nil)
    }

    func contextWillChange(on monitor: MonitorId) {
        guard isOpen else { return }
        panels[monitor]?.resetTransientState()
        if let preview = placementPreview,
            preview.sourceMonitor == monitor || preview.destinationMonitor == monitor {
            panels[preview.sourceMonitor]?.resetTransientState()
            clearPlacementPreview()
        }
        if let selection, host.assignment(of: selection)?.monitor == monitor { self.selection = nil }
        centeredWorkspaceID[monitor] = nil
    }

    public func workspaceChanged(monitorID: MonitorId) {
        guard isOpen else { return }
        rebuildPlans()
        if let focused = host.focusedWindowID, host.records[focused] != nil,
            selection == nil || host.assignment(of: focused)?.monitor == monitorID {
            selection = focused
        }
        redrawAll()
        lastPlansSignature = plansSignature()
        lastRefreshFingerprint = currentRefreshFingerprint()
    }

    /// Coalesced event-driven refresh invoked when the kernel publishes layout/focus/size
    /// changes while the overview is open, avoiding the polling timer's latency.
    func scheduleEventRefresh() {
        guard isOpen, !eventRefreshScheduled else { return }
        eventRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.eventRefreshScheduled = false
            self.refresh()
        }
    }

    struct RefreshFingerprint: Equatable {
        let presented: MonitorId?
        let maximumScale: Double
        let layoutGeneration: UInt
        let workspaceRouting: Int
        let panelOpen: Bool
        let panelMaximized: Bool
        let monitorsCount: Int
        let stateHash: Int
    }

    func currentRefreshFingerprint() -> RefreshFingerprint {
        let snap = host.windowDecorations.snapshot
        var hasher = Hasher()
        hasher.combine(host.focusedWindowID ?? 0)
        hasher.combine(selection ?? 0)
        let monitors = host.monitors
        for monitor in monitors {
            hasher.combine(monitor.id)
            hasher.combine(monitor.frame.x.bitPattern)
            hasher.combine(monitor.frame.y.bitPattern)
            hasher.combine(monitor.frame.width.bitPattern)
            hasher.combine(monitor.frame.height.bitPattern)
            hasher.combine(monitor.workArea.x.bitPattern)
            hasher.combine(monitor.workArea.y.bitPattern)
            hasher.combine(monitor.workArea.width.bitPattern)
            hasher.combine(monitor.workArea.height.bitPattern)
            hasher.combine(source.modelPolicy(on: monitor.id).visibleColumns)
            hasher.combine(source.activeWorkspace(on: monitor.id)?.id ?? -1)
            let tiling = source.tilingArea(for: monitor)
            hasher.combine(tiling.x.bitPattern)
            hasher.combine(tiling.y.bitPattern)
            hasher.combine(tiling.width.bitPattern)
            hasher.combine(tiling.height.bitPattern)
            let workspaces = host.workspaces(for: monitor.id)
            hasher.combine(workspaces.count)
            for (idx, ws) in workspaces.enumerated() {
                hasher.combine(ws.id)
                hasher.combine(ws.state.viewport.bitPattern)
                hasher.combine(ws.state.focused ?? 0)
                hasher.combine(ws.grid.isOn)
                hasher.combine(ws.state.columns.count)
                for col in ws.state.columns {
                    hasher.combine(col.count)
                    for id in col { hasher.combine(id) }
                }
                hasher.combine(ws.state.pageGroups.count)
                for group in ws.state.pageGroups {
                    hasher.combine(group.id)
                    hasher.combine(group.firstColumn)
                    hasher.combine(group.columnShares.count)
                    for share in group.columnShares { hasher.combine(share.bitPattern) }
                    hasher.combine(group.rowShares.count)
                    for row in group.rowShares {
                        hasher.combine(row.count)
                        for share in row { hasher.combine(share.bitPattern) }
                    }
                }
                hasher.combine(ws.floating.count)
                var floatXOR: UInt64 = 0
                for (id, box) in ws.floating {
                    var h = Hasher()
                    h.combine(id)
                    h.combine(box.x.bitPattern)
                    h.combine(box.y.bitPattern)
                    h.combine(box.width.bitPattern)
                    h.combine(box.height.bitPattern)
                    floatXOR ^= UInt64(bitPattern: Int64(h.finalize()))
                }
                hasher.combine(floatXOR)
                if let pinned = source.pinnedFrame(monitor: monitor.id, workspaceIndex: idx) {
                    hasher.combine(pinned.pin.window)
                    hasher.combine(pinned.pin.solitary)
                    hasher.combine(pinned.frame.x.bitPattern)
                    hasher.combine(pinned.frame.y.bitPattern)
                    hasher.combine(pinned.frame.width.bitPattern)
                    hasher.combine(pinned.frame.height.bitPattern)
                } else {
                    hasher.combine(0 as UInt64)
                }
            }
        }
        return RefreshFingerprint(
            presented: openMonitorID,
            maximumScale: maximumScale,
            layoutGeneration: snap.layoutGeneration,
            workspaceRouting: snap.workspaceRouting,
            panelOpen: snap.panelOpen,
            panelMaximized: snap.panelMaximized,
            monitorsCount: monitors.count,
            stateHash: hasher.finalize()
        )
    }

    public func refresh() {
        guard isOpen else { return }
        ensurePanels()
        guard isOpen else { return }
        if awaitingWallpaper {
            checkWallpaperArrival()
        }
        let fingerprint = currentRefreshFingerprint()
        if !plans.isEmpty, fingerprint == lastRefreshFingerprint {
            return
        }
        lastRefreshFingerprint = fingerprint
        let selectionMonitor = selection.flatMap { location(of: $0)?.monitor }
        rebuildPlans()
        reanchorSelection(on: selectionMonitor)
        let signature = plansSignature()
        guard signature != lastPlansSignature else { return }
        lastPlansSignature = signature
        redrawAll()
    }

    /// The accent follows its window. One that left every plan, because it closed or sits on
    /// another Space, hands the accent to the window its workspace focuses next, on the same
    /// monitor when it still shows a card.
    private func reanchorSelection(on monitor: MonitorId?) {
        guard let current = selection, location(of: current) == nil else { return }
        if let monitor, let focused = source.activeWorkspace(on: monitor)?.state.focused,
            location(of: focused) != nil
        {
            selection = focused
        } else if let monitor, let first = allSelectableWindows(on: monitor).first {
            selection = first.id
        } else {
            selection = firstWindow()
        }
    }

    private func firstWindow() -> WindowId? {
        for monitor in monitors {
            if let workspace = source.activeWorkspace(on: monitor.id),
                let id = workspace.state.focused ?? workspace.state.columns.first?.first
            {
                return id
            }
        }
        return nil
    }

    func scheduleWallpaperPoll() {
        wallpaperPollWork?.cancel()
        wallpaperPollWork = nil
        guard isOpen, awaitingWallpaper, wallpaperPollAttempts < Self.maxWallpaperPollAttempts else { return }
        wallpaperPollAttempts += 1
        let work = DispatchWorkItem { [weak self] in
            self?.checkWallpaperArrival()
        }
        wallpaperPollWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.wallpaperPollInterval, execute: work)
    }

    func cancelWallpaperPoll() {
        wallpaperPollWork?.cancel()
        wallpaperPollWork = nil
    }

    func checkWallpaperArrival() {
        guard isOpen, awaitingWallpaper else { return }
        guard let presentedID = openMonitorID, let panel = panels[presentedID], let screen = panel.screen else {
            return
        }
        if let image = desktopImage(for: screen) {
            awaitingWallpaper = false
            wallpaperPollAttempts = 0
            cancelWallpaperPoll()
            (panel.contentView as? OverlayView)?.precomposeBackdrop(image: image, progress: progress)
            redrawAll()
            panel.contentView?.displayIfNeeded()
            CATransaction.flush()
        } else if wallpaperPollAttempts < Self.maxWallpaperPollAttempts {
            scheduleWallpaperPoll()
        } else {
            awaitingWallpaper = false
            wallpaperPollAttempts = 0
            cancelWallpaperPoll()
        }
    }

    func closeIfPresentingDisplayGone(alive: Set<MonitorId>) {
        guard isOpen, let id = openMonitorID, !alive.contains(id) else { return }
        close()
    }

    private func ensurePanels() {
        let monitors = monitors
        // Fast path: steady-state single presenting panel on an existing monitor (zero Set/Array allocations).
        if let id = openMonitorID, panels.count == 1, let existing = panels[id] {
            var target: MonitorInfo?
            var primaryHeight: Double?
            for m in monitors {
                if m.id == id { target = m }
                if primaryHeight == nil && m.frame.x == 0 && m.frame.y == 0 {
                    primaryHeight = m.frame.height
                }
            }
            guard let monitor = target else {
                close()
                return
            }
            let h = primaryHeight ?? NSScreen.screens.first?.frame.height ?? 0
            let frame = monitor.frame
            let screenFrame = NSRect(
                x: frame.x,
                y: h - (frame.y + frame.height),
                width: frame.width,
                height: frame.height
            )
            if existing.frame != screenFrame {
                existing.setFrame(screenFrame, display: false)
            }
            return
        }

        let alive = Set(monitors.map(\.id))
        // Monitor frames are global-top coordinates with the primary display at the origin, so
        // its height converts them to AppKit's bottom-left space without asking AppKit.
        let primaryHeight = monitors.first { $0.frame.x == 0 && $0.frame.y == 0 }?.frame.height
            ?? NSScreen.screens.first?.frame.height ?? 0

        closeIfPresentingDisplayGone(alive: alive)
        guard isOpen else { return }

        // Only allocate a full-screen OverlayPanel for the presenting monitor (or all monitors if
        // none was singled out), avoiding unused multi-display 16+ MB IOSurfaces.
        let targetMonitors = openMonitorID.map { id in monitors.filter { $0.id == id } } ?? monitors
        let needed = Set(targetMonitors.map(\.id))

        for (id, panel) in panels where !needed.contains(id) {
            (panel.contentView as? OverlayView)?.forgetDrawing()
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
            panels[id] = nil
        }
        for monitor in targetMonitors {
            let frame = monitor.frame
            let screenFrame = NSRect(
                x: frame.x,
                y: primaryHeight - (frame.y + frame.height),
                width: frame.width,
                height: frame.height
            )
            if let existing = panels[monitor.id] {
                // Called 20 times per second while open; AppKit's setFrame costs half a
                // millisecond even for an unchanged frame.
                if existing.frame != screenFrame {
                    existing.setFrame(screenFrame, display: false)
                }
            } else {
                let panel = OverlayPanel(coordinator: self, monitorID: monitor.id)
                panel.setFrame(screenFrame, display: false)
                panels[monitor.id] = panel
            }
        }
    }

    private func rebuildPanels(initialAlpha: CGFloat, ensure: Bool = true) {
        if ensure { ensurePanels() }

        rebuildPlans()
        // The panels are shown for these plans and draw them: a refresh finds nothing new.
        lastPlansSignature = plansSignature()
        lastRefreshFingerprint = currentRefreshFingerprint()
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

    /// How many times a redraw was asked: of the presented panel, or of every panel when none is
    /// presented (a suite reads it).
    private(set) var redrawCount = 0

    func redrawAll() {
        redrawCount += 1
        if let id = openMonitorID, let panel = panels[id] {
            panel.contentView?.needsDisplay = true
        } else {
            for panel in panels.values {
                panel.contentView?.needsDisplay = true
            }
        }
    }

    var lastPlansSignature: PlansSignature?

    struct PlansSignature: Equatable {
        let presented: MonitorId?
        let monitorCount: Int
        let workspaceCount: Int
        let windowCount: Int
        let stateHash: Int
    }

    @inline(__always)
    private static func hashBoxes(_ boxes: [WindowId: Box]) -> UInt64 {
        var xor: UInt64 = 0
        for (id, box) in boxes {
            var h = Hasher()
            h.combine(id)
            h.combine(box.x.bitPattern)
            h.combine(box.y.bitPattern)
            h.combine(box.width.bitPattern)
            h.combine(box.height.bitPattern)
            xor ^= UInt64(bitPattern: Int64(h.finalize()))
        }
        return xor
    }

    func plansSignature() -> PlansSignature {
        var monitorXOR: UInt64 = 0
        var workspaceCount = 0
        var windowCount = 0
        for (monitorID, monitorPlan) in plans {
            var mh = Hasher()
            mh.combine(monitorID)
            mh.combine(monitorPlan.outputWidth.bitPattern)
            mh.combine(monitorPlan.workspaces.count)
            mh.combine(source.activeWorkspace(on: monitorID)?.state.focused ?? 0)
            workspaceCount += monitorPlan.workspaces.count
            for workspace in monitorPlan.workspaces {
                mh.combine(workspace.active)
                mh.combine(workspace.workspaceID)
                mh.combine(workspace.contentWidth.bitPattern)
                mh.combine(workspace.pinned ?? 0)
                mh.combine(workspace.tiledBoxes.count)
                mh.combine(Self.hashBoxes(workspace.tiledBoxes))
                mh.combine(workspace.floatingBoxes.count)
                mh.combine(Self.hashBoxes(workspace.floatingBoxes))
                windowCount += workspace.tiledBoxes.count + workspace.floatingBoxes.count
            }
            monitorXOR ^= UInt64(bitPattern: Int64(mh.finalize()))
        }
        var finalHash = Hasher()
        finalHash.combine(monitorXOR)
        finalHash.combine(selection ?? 0)
        finalHash.combine(host.focusedWindowID ?? 0)
        return PlansSignature(
            presented: openMonitorID,
            monitorCount: plans.count,
            workspaceCount: workspaceCount,
            windowCount: windowCount,
            stateHash: finalHash.finalize()
        )
    }

    var isPanelRevealed: Bool { isRevealed }

    /// Keep the full-board sync window tight enough that slow unseeded inactive-workspace captures
    /// do not delay reveal once the active workspace's single-IPC batch capture is already fresh.
    private static let allCardsSyncTimeout: TimeInterval = 0.03
    private static let contentPresentationTimeout: TimeInterval = 0.75

    private func schedulePresentationTimeout() {
        allCardsTimeout?.cancel()
        waitForAllCards = true
        let soft = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.waitForAllCards = false
            self.allCardsTimeout = nil
            self.revealWhenContentReady(timedOut: false)
        }
        allCardsTimeout = soft
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.allCardsSyncTimeout,
            execute: soft
        )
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

    func revealWhenContentReady(timedOut: Bool) {
        guard isOpen, panels.values.contains(where: { $0.alphaValue == 0 }) else { return }
        let wanted = source.captureWanted
        // The gate counts the pictures this open took alone: a seed of the shown workspace is
        // the window as it was, and the overlay comes up over the window as it is.
        let fresh = source.captureFresh()
        let ready = source.captureReady()
        let refused = source.captureRefused.intersection(wanted)
        let activeWorkspace = presentedActiveWorkspace()
        let seededInactive = activeWorkspace.map { ready.subtracting($0) } ?? []
        let activeGate = OverviewAppearance.revealGateWanted(
            all: wanted,
            activeWorkspace: activeWorkspace,
            imageRefused: refused
        )
        let gate = OverviewAppearance.stagedRevealGateWanted(
            all: wanted,
            activeWorkspace: activeWorkspace,
            imageRefused: refused,
            seededInactive: seededInactive,
            waitForAll: waitForAllCards && !timedOut
        )
        guard OverviewAppearance.contentReadyToPresent(
            wanted: gate, ready: fresh, timedOut: timedOut
        ) else { return }

        allCardsTimeout?.cancel()
        allCardsTimeout = nil
        waitForAllCards = false
        eventRefreshScheduled = false
        lastRefreshFingerprint = nil
        presentationTimeout?.cancel()
        presentationTimeout = nil
        let presentedPanels: [OverlayPanel]
        if let id = openMonitorID, let panel = panels[id] {
            presentedPanels = [panel]
        } else {
            presentedPanels = Array(panels.values)
        }
        let tDrawStart = CFAbsoluteTimeGetCurrent()
        for panel in presentedPanels {
            panel.contentView?.needsDisplay = true
            panel.contentView?.displayIfNeeded()
        }
        let tFlushStart = CFAbsoluteTimeGetCurrent()
        // The alpha raise fades in whatever the backing holds. A layer-backed view's drawing lands
        // at the next CoreAnimation commit, so the commit is forced first: the first frame of the
        // fade holds the cards, not the backing's earlier content.
        CATransaction.flush()
        let tFlushEnd = CFAbsoluteTimeGetCurrent()
        for panel in presentedPanels {
            panel.alphaValue = 1
            panel.ignoresMouseEvents = false
        }
        isRevealed = true
        let reveal = OverviewReveal(
            monitor: openMonitorID ?? 0,
            afterMs: openedAt.map { (CFAbsoluteTimeGetCurrent() - $0) * 1000.0 } ?? 0,
            timedOut: timedOut,
            activeReady: activeGate.intersection(fresh).count,
            activeTotal: activeGate.count,
            ready: ready.count,
            wanted: wanted.count
        )
        lastReveal = reveal
        Trace.log(
            "overview reveal monitor=\(reveal.monitor) after_ms=\(Int(reveal.afterMs)) "
                + "draw_ms=\(Self.formatMs(tDrawStart, tFlushStart)) flush_ms=\(Self.formatMs(tFlushStart, tFlushEnd)) "
                + "timed_out=\(timedOut) active_ready=\(reveal.activeReady)/\(reveal.activeTotal) "
                + "ready=\(reveal.ready)/\(reveal.wanted) refused=\(refused.count)"
        )
    }

    private static func formatMs(_ from: CFAbsoluteTime, _ to: CFAbsoluteTime) -> String {
        let tenths = Int64(((to - from) * 10_000.0).rounded())
        let negative = tenths < 0
        let absTenths = negative ? -tenths : tenths
        return negative ? "-\(absTenths / 10).\(absTenths % 10)ms" : "\(absTenths / 10).\(absTenths % 10)ms"
    }

    private func presentedActiveWorkspace() -> Set<WindowId>? {
        guard let monitor = openMonitorID,
            let workspace = source.activeWorkspace(on: monitor)
        else { return nil }
        return Set(workspace.state.columns.flatMap { $0 }).union(workspace.floating.keys)
    }

    /// Leaves after a selection that may have asked for a switch: at once when no switch is live,
    /// and once the switch's cover is on screen otherwise. Closed at once, the overlay would show
    /// the workspace being left for the time the cover captures the display.
    func closeBehindCover(on monitor: MonitorId?) {
        guard let monitor, source.switchInFlight(on: monitor) else {
            close()
            return
        }
        coverWait = (monitor, CFAbsoluteTimeGetCurrent() + coverWaitLimit)
        startDisplayLink()
    }

    /// One frame of the wait for a switch's cover; the display link calls it.
    func coverWaitTick() {
        guard let wait = coverWait else { return }
        let presented = source.coverPresented(on: wait.monitor)
        let live = source.switchInFlight(on: wait.monitor)
        let timedOut = CFAbsoluteTimeGetCurrent() >= wait.deadline
        guard OverviewAppearance.coverHandoffDone(
            coverPresented: presented, transitionLive: live, timedOut: timedOut)
        else { return }
        Trace.log(
            "overview handoff monitor=\(wait.monitor) cover=\(presented) live=\(live) timed_out=\(timedOut)")
        coverWait = nil
        stopDisplayLink()
        close()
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
        if coverWait != nil {
            coverWaitTick()
            return
        }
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
            releasePanels()
            stopDisplayLink()
        }
    }

    /// Destroys closed OverlayPanels and flushes CoreAnimation so WindowServer immediately
    /// reclaims the full-screen CA Whippet Drawable IOSurface (~16 MB per Retina display) and
    /// layer backing stores instead of keeping them resident while the overview is closed.
    private func releasePanels() {
        guard !panels.isEmpty else {
            plans.removeAll()
            lastPlansSignature = nil
            return
        }
        for panel in panels.values {
            (panel.contentView as? OverlayView)?.forgetDrawing()
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        panels.removeAll()
        plans.removeAll()
        lastPlansSignature = nil
        lastRefreshFingerprint = nil
        CATransaction.flush()
    }
}

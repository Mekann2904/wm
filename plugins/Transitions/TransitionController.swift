import AppKit
import Foundation
import WmCore

final class TransitionController: TransitionExtension {
    private let host: any PluginHost
    private var animator: Animator
    private let proxy: WorkspaceSlideProxy
    private let covers: any EdgeCovering
    private let displayContaining: (Box) -> MonitorId?
    private var raiseTokens: [MonitorId: UUID] = [:]

    init(
        host: any PluginHost,
        duration: Double,
        easing: BezierCurve,
        covers: any EdgeCovering = EdgeCovers(),
        displayContaining: @escaping (Box) -> MonitorId? = EdgeCovers.display(containing:)
    ) {
        self.host = host
        self.covers = covers
        self.displayContaining = displayContaining
        proxy = WorkspaceSlideProxy { [weak host] monitor in
            host.flatMap { Self.wallpaper(on: monitor.id, host: $0) }
        }
        animator = Self.makeAnimator(host: host, duration: duration, easing: easing)
    }

    private static func wallpaper(on display: MonitorId, host: any PluginHost) -> CGImage? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
        }.flatMap { host.desktopImage(for: $0) }
    }

    /// A glide's frames stream to the window server unread; the landing is an
    /// `applyFrame`, which the engine verifies.
    private static func makeAnimator(host: any PluginHost, duration: Double, easing: BezierCurve) -> Animator {
        Animator(duration: duration, easing: easing) { [weak host] entry, frame, monitor in
            guard let host else { return false }
            if frame == entry.to {
                host.applyFrame(entry.id, frame, on: monitor, forceSize: false)
                return true
            }
            return host.dispatchFrame(entry.id, frame, on: monitor)
        }
    }

    var instant: Bool { animator.instant }

    func inFlight(on monitor: MonitorId?) -> Bool {
        animator.inFlight(on: monitor)
    }

    func coverActive(on monitor: MonitorId?) -> Bool {
        proxy.isActive(on: monitor)
    }

    func publish(_ publication: TransitionPublication) {
        let monitor = publication.monitor.id
        for id in publication.snap {
            if let box = publication.targets[id] {
                host.applyFrame(id, box, on: monitor, forceSize: false)
            }
        }
        animator.finishOtherKinds(than: .glide, on: monitor)
        covers.hide()
        var current: [WindowId: Box] = [:]
        for id in publication.targets.keys where !publication.snap.contains(id) {
            current[id] = host.windowDecorations.facts(for: id).lastAppliedFrame ?? host.records[id]?.frame
        }
        let isParked = { [weak host] frame in host?.windowDecorations.isParked(frame) ?? false }
        let screen = publication.monitor.frame
        let blocked = TransitionPlan.blockedSides(of: screen, others: publication.otherMonitors)
        let plan = TransitionPlan.glide(
            targets: publication.targets,
            current: current,
            area: publication.area,
            screen: screen,
            dockOnRight: publication.dockOnRight,
            panDirection: publication.direction,
            blocked: blocked,
            isParked: isParked
        )
        let crossing = plan.crossing(blocked, of: screen)
        let coverIDs = TransitionPlan.neighbourCovers(
            crossing, of: screen, records: host.records, isParked: isParked)
        let frames = TransitionPlan.coverFrames(crossing, of: screen)
        let key = host.focusedWindowID
        if let band = frames.neighbour, let display = displayContaining(band) {
            covers.show(band, on: display, below: key, image: Self.wallpaper(on: display, host: host))
        }
        if let strip = frames.edge, let display = displayContaining(strip) {
            covers.show(strip, on: display, below: key, image: Self.wallpaper(on: display, host: host))
        }
        for (id, frame) in plan.stages {
            host.dispatchFrame(id, frame, on: monitor)
        }
        let entries = plan.steps.filter { host.records[$0.id] != nil }.map(Animator.Entry.init)
        let token = UUID()
        raiseTokens[monitor] = token
        let start = { [weak self] in
            guard let self, self.raiseTokens[monitor] == token else { return }
            self.raiseTokens[monitor] = nil
            self.animator.animate(entries: entries, kind: .glide, on: monitor, timing: .spring) { [weak self] cancelled in
                self?.covers.hide()
                publication.settled(cancelled)
            }
        }
        if coverIDs.isEmpty {
            start()
        } else {
            host.raise(coverIDs, over: crossing.map(\.id), on: monitor, then: start)
        }
    }

    func slide(_ entries: [TransitionEntry], on monitor: MonitorId, settled: @escaping (Bool) -> Void) {
        animator.animate(
            entries: entries.map(Animator.Entry.init), kind: .workspaceSlide, on: monitor, settled: settled)
    }

    func cover(
        monitor: MonitorInfo,
        viewport: Box,
        entries: [TransitionEntry],
        reveal: @escaping () -> Void,
        settled: @escaping () -> Void
    ) -> Bool {
        proxy.animate(
            monitor: monitor, viewport: viewport, entries: entries, duration: animator.duration,
            applyRealFrames: reveal, completion: settled
        )
    }

    func finishGlides(on monitor: MonitorId) {
        raiseTokens[monitor] = nil
        animator.finishOtherKinds(than: .workspaceSlide, on: monitor)
    }

    func landCover(on monitor: MonitorId) {
        proxy.finishNow(on: monitor)
    }

    func cancel(on monitor: MonitorId?, except windows: Set<WindowId>) {
        if let monitor { raiseTokens[monitor] = nil } else { raiseTokens.removeAll() }
        covers.hide()
        proxy.cancel(on: monitor)
        animator.finishAllNow(on: monitor, except: windows)
    }

    func displaysChanged(keeping monitors: Set<MonitorId>, prewarm changed: [MonitorInfo]) {
        for id in Array(raiseTokens.keys) where !monitors.contains(id) { raiseTokens[id] = nil }
        covers.hide()
        proxy.prune(keeping: monitors)
        proxy.prewarm(monitors: changed)
        covers.prewarm(changed) { Self.wallpaper(on: $0, host: host) }
    }

    func prewarm(monitors: [MonitorInfo]) {
        proxy.prewarm(monitors: monitors)
        covers.prewarm(monitors) { Self.wallpaper(on: $0, host: host) }
    }

    func prewarmSnapshots(of windows: [WindowId]) {
        WorkspaceSlide.prewarmSnapshots(of: windows)
    }

    func snapshot(of window: WindowId) -> CGImage? {
        WorkspaceSlide.cachedSnapshotImage(for: window)
    }

    func reload(duration: Double, easing: BezierCurve) {
        raiseTokens.removeAll()
        animator.finishAllNow()
        animator = Self.makeAnimator(host: host, duration: duration, easing: easing)
    }
}

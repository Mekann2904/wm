import AppKit
import Foundation
import WmCore

final class TransitionController: TransitionExtension {
    private let host: any PluginHost
    private var animator: Animator
    private let proxy: WorkspaceSlideProxy
    private var revealTokens: [MonitorId: UUID] = [:]
    private var edgeSlides: [MonitorId: PanEdgeSlide] = [:]
    private let captureEdgeEntries: (([TransitionEntry]) async -> [(TransitionEntry, CGImage)]?)?

    init(
        host: any PluginHost, duration: Double, easing: BezierCurve,
        captureEdgeEntries: (([TransitionEntry]) async -> [(TransitionEntry, CGImage)]?)? = nil
    ) {
        self.host = host
        self.captureEdgeEntries = captureEdgeEntries
        proxy = WorkspaceSlideProxy { [weak host] monitor in
            host.flatMap { Self.desktopImage(on: monitor, host: $0) }
        }
        animator = Self.makeAnimator(host: host, duration: duration, easing: easing)
    }

    private static func desktopImage(on monitor: MonitorInfo, host: any PluginHost) -> CGImage? {
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == monitor.id
        }
        return screen.flatMap { host.desktopImage(for: $0) }
    }

    private static func makeAnimator(host: any PluginHost, duration: Double, easing: BezierCurve) -> Animator {
        Animator(duration: duration, easing: easing) { [weak host] entry, frame, monitor in
            host?.dispatchFrame(entry.id, frame, on: monitor) ?? false
        }
    }

    var instant: Bool { animator.instant }

    func inFlight(on monitor: MonitorId?) -> Bool {
        animator.inFlight(on: monitor) || (monitor.map { edgeSlides[$0] != nil } ?? !edgeSlides.isEmpty)
    }

    func coverActive(on monitor: MonitorId?) -> Bool {
        proxy.isActive(on: monitor)
    }

    func publish(_ publication: TransitionPublication) {
        let monitor = publication.monitor.id
        landEdgeSlides(on: monitor)
        for id in publication.snap {
            if let box = publication.targets[id] {
                host.applyFrame(id, box, on: monitor, forceSize: false)
            }
        }
        animator.finishOtherKinds(than: .glide, on: monitor)
        var current: [WindowId: Box] = [:]
        for id in publication.targets.keys where !publication.snap.contains(id) {
            current[id] = host.windowDecorations.facts(for: id).lastAppliedFrame ?? host.records[id]?.frame
        }
        var plan = TransitionPlan.glide(
            targets: publication.targets,
            current: current,
            area: publication.area,
            screen: publication.monitor.frame,
            dockOnRight: publication.dockOnRight,
            panDirection: publication.direction,
            isParked: { [weak host] frame in host?.windowDecorations.isParked(frame) ?? false }
        )
        let blocked = TransitionPlan.blockedSides(
            of: publication.monitor.frame, others: publication.otherMonitors)
        let crossesBlockedEdge = plan.steps.contains { step in
            switch step.edge {
            case let .entering(side), let .exiting(side): return blocked.contains(side)
            case .sliding: return false
            }
        }
        let sceneSteps = plan.steps
        let canCover = publication.snap.isEmpty && !publication.dockOnRight
            && sceneSteps.allSatisfy { host.records[$0.id] != nil }
            && !plan.snaps.values.contains { $0.overlaps(publication.area) }
            && !host.records.values.contains {
                $0.frame.overlaps(publication.area) && host.isFloatingWindow($0.windowID)
            }
        if !blocked.isEmpty {
            let settled = plan.settleEdges(targets: publication.targets, blocked: blocked)
            if settled > 0 {
                let animated = Set<WindowId>(plan.steps.map { $0.id })
                plan.stages = plan.stages.filter { animated.contains($0.key) }
            }
        }
        let requests = plan.arrivals.compactMap { id, target -> RevealRequest? in
            guard let covers = plan.covers[id], !covers.isEmpty else { return nil }
            return RevealRequest(id: id, approach: plan.approaches[id] ?? target, target: target, covers: covers)
        }
        let entries = plan.steps
            .filter { host.records[$0.id] != nil }
            .map { Animator.Entry(TransitionEntry(id: $0.id, from: $0.from, to: $0.to)) }
        let token = UUID()
        revealTokens[monitor] = token
        let begin: ([(TransitionEntry, CGImage)]?, CGImage?) -> Void = { [weak self] snapshots, wallpaper in
            guard let self, self.revealTokens[monitor] == token else { return }
            if let snapshots, let wallpaper, let driver = snapshots.first?.0 {
                let landings = publication.targets.compactMap { id, target -> RevealRequest? in
                    guard current[id] != target else { return nil }
                    return RevealRequest(id: id, approach: plan.approaches[id] ?? target, target: target, covers: [])
                }
                let slide = PanEdgeSlide(viewport: publication.area, screen: publication.monitor.frame,
                                         wallpaper: wallpaper, snapshots: snapshots, landings: landings)
                self.edgeSlides[monitor] = slide
                slide.show()
                let strip = Animator.Entry(driver, draw: { [weak slide] frame in
                    slide?.draw(offset: frame.x - driver.from.x)
                })
                self.revealTokens[monitor] = nil
                self.animator.animate(entries: [strip], kind: .glide, on: monitor, timing: .spring) {
                    [weak self, weak slide] cancelled in
                    guard let self, let slide, self.edgeSlides[monitor] === slide, !cancelled else {
                        publication.settled(true)
                        return
                    }
                    self.host.reveal(slide.landings, on: monitor) { [weak self, weak slide] in
                        guard let self, let slide, self.edgeSlides[monitor] === slide else {
                            publication.settled(true)
                            return
                        }
                        slide.handOff { [weak self, weak slide] in
                            guard let self, let slide, self.edgeSlides[monitor] === slide else {
                                publication.settled(true)
                                return
                            }
                            self.edgeSlides[monitor] = nil
                            publication.settled(false)
                        }
                    }
                }
                return
            }
            for (id, frame) in plan.snaps {
                self.host.applyFrame(id, frame, on: monitor, forceSize: false)
            }
            for (id, frame) in plan.stages {
                self.host.applyFrame(id, frame, on: monitor, forceSize: false)
            }
            let start = { [weak self] in
                guard let self, self.revealTokens[monitor] == token else { return }
                self.revealTokens[monitor] = nil
                self.animator.animate(entries: entries, kind: .glide, on: monitor, timing: .spring) {
                    [weak host = self.host] cancelled in
                    for (id, frame) in plan.arrivals {
                        host?.applyFrame(id, frame, on: monitor, forceSize: false)
                    }
                    publication.settled(cancelled)
                }
            }
            if requests.isEmpty { start() } else { self.host.reveal(requests, on: monitor, then: start) }
        }
        if let captureEdgeEntries, !instant, crossesBlockedEdge, canCover, !animator.inFlight(on: monitor),
            let travel = PanEdgeSlide.travel(of: sceneSteps),
            let wallpaper = Self.desktopImage(on: publication.monitor, host: host) {
            let scene = PanEdgeSlide.sceneEntries(sceneSteps, travel: travel)
            Task { @MainActor in begin(await captureEdgeEntries(scene), wallpaper) }
        } else {
            begin(nil, nil)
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

    private func landEdgeSlides(on monitor: MonitorId? = nil, except windows: Set<WindowId> = []) {
        for id in Array(edgeSlides.keys) where monitor == nil || id == monitor {
            guard let slide = edgeSlides.removeValue(forKey: id) else { continue }
            for request in slide.landings where !windows.contains(request.id) {
                host.applyFrame(request.id, request.target, on: id, forceSize: false)
            }
            slide.hide()
        }
    }

    func finishGlides(on monitor: MonitorId) {
        revealTokens[monitor] = nil
        landEdgeSlides(on: monitor)
        animator.finishOtherKinds(than: .workspaceSlide, on: monitor)
    }

    func landCover(on monitor: MonitorId) {
        proxy.finishNow(on: monitor)
    }

    func cancel(on monitor: MonitorId?, except windows: Set<WindowId>) {
        if let monitor { revealTokens[monitor] = nil } else { revealTokens.removeAll() }
        landEdgeSlides(on: monitor, except: windows)
        proxy.cancel(on: monitor)
        animator.finishAllNow(on: monitor, except: windows)
    }

    func displaysChanged(keeping monitors: Set<MonitorId>, prewarm changed: [MonitorInfo]) {
        for id in Array(edgeSlides.keys) where !monitors.contains(id) { cancel(on: id, except: []) }
        for id in Array(revealTokens.keys) where !monitors.contains(id) { revealTokens[id] = nil }
        proxy.prune(keeping: monitors)
        proxy.prewarm(monitors: changed)
    }

    func prewarm(monitors: [MonitorInfo]) {
        proxy.prewarm(monitors: monitors)
    }

    func prewarmSnapshots(of windows: [WindowId]) {
        WorkspaceSlide.prewarmSnapshots(of: windows)
    }

    func snapshot(of window: WindowId) -> CGImage? {
        WorkspaceSlide.cachedSnapshotImage(for: window)
    }

    func reload(duration: Double, easing: BezierCurve) {
        revealTokens.removeAll()
        landEdgeSlides()
        animator.finishAllNow()
        animator = Self.makeAnimator(host: host, duration: duration, easing: easing)
    }
}

import AppKit
import Foundation
import WmCore

final class TransitionController: TransitionExtension {
    private let host: any PluginHost
    private var animator: Animator
    private let proxy: WorkspaceSlideProxy

    init(host: any PluginHost, duration: Double, easing: BezierCurve) {
        self.host = host
        proxy = WorkspaceSlideProxy { [weak host] monitor in
            guard let screen = NSScreen.screens.first(where: { screen in
                let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
                return id == monitor.id
            }) else { return nil }
            return host?.desktopImage(for: screen)
        }
        animator = Self.makeAnimator(host: host, duration: duration, easing: easing)
    }

    private static func makeAnimator(host: any PluginHost, duration: Double, easing: BezierCurve) -> Animator {
        Animator(duration: duration, easing: easing) { [weak host] entry, frame, monitor in
            host?.dispatchFrame(entry.id, frame, on: monitor) ?? false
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
        var current: [WindowId: Box] = [:]
        for id in publication.targets.keys where !publication.snap.contains(id) {
            current[id] = host.windowDecorations.facts(for: id).lastAppliedFrame ?? host.records[id]?.frame
        }
        let plan = TransitionPlan.glide(
            targets: publication.targets,
            current: current,
            area: publication.area,
            screen: publication.monitor.frame,
            dockOnRight: publication.dockOnRight,
            panDirection: publication.direction,
            isParked: { [weak host] frame in host?.windowDecorations.isParked(frame) ?? false }
        )
        if plan.crosses(publication.otherMonitors) {
            animator.finishOtherKinds(than: .workspaceSlide, on: monitor)
            if coverPan(plan, publication) { return }
            for (id, frame) in publication.targets {
                host.applyFrame(id, frame, on: monitor, forceSize: false)
            }
            publication.settled(false)
            return
        }
        for (id, frame) in plan.stages {
            host.applyFrame(id, frame, on: monitor, forceSize: false)
        }
        let entries = plan.steps
            .filter { host.records[$0.id] != nil }
            .map { Animator.Entry(TransitionEntry(id: $0.id, from: $0.from, to: $0.to)) }
        animator.animate(entries: entries, kind: .glide, on: monitor, settled: publication.settled)
        for (id, frame) in plan.snaps {
            host.applyFrame(id, frame, on: monitor, forceSize: false)
        }
    }

    private func coverPan(_ plan: PanSlidePlan, _ publication: TransitionPublication) -> Bool {
        let monitor = publication.monitor.id
        let targets = publication.targets
        return cover(
            monitor: publication.monitor,
            viewport: publication.area,
            entries: plan.steps.map { TransitionEntry(id: $0.id, from: $0.from, to: $0.to) },
            reveal: { [weak host] in
                for (id, frame) in targets { host?.applyFrame(id, frame, on: monitor, forceSize: false) }
            },
            settled: { publication.settled(false) }
        )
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
        animator.finishOtherKinds(than: .workspaceSlide, on: monitor)
    }

    func landCover(on monitor: MonitorId) {
        proxy.finishNow(on: monitor)
    }

    func cancel(on monitor: MonitorId?, except windows: Set<WindowId>) {
        proxy.cancel(on: monitor)
        animator.finishAllNow(on: monitor, except: windows)
    }

    func displaysChanged(keeping monitors: Set<MonitorId>, prewarm changed: [MonitorInfo]) {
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
        animator.finishAllNow()
        animator = Self.makeAnimator(host: host, duration: duration, easing: easing)
    }
}

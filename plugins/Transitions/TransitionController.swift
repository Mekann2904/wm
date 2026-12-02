import AppKit
import Foundation
import WmCore

final class TransitionController: TransitionExtension {
    private let host: any PluginHost
    private var animator: Animator
    private var windowsMove: Bool
    private let proxy: WorkspaceSlideProxy
    private final class Refits {
        var monitors: [MonitorId: Set<WindowId>] = [:]
    }
    private let refits = Refits()

    init(host: any PluginHost, duration: Double, easing: BezierCurve, windowsMove: Bool) {
        self.host = host
        self.windowsMove = windowsMove
        proxy = WorkspaceSlideProxy { [weak host] monitor in
            host.flatMap { Self.wallpaper(on: monitor.id, host: $0) }
        }
        animator = Self.makeAnimator(host: host, refits: refits, duration: duration, easing: easing)
    }

    private static func wallpaper(on display: MonitorId, host: any PluginHost) -> CGImage? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display
        }.flatMap { host.desktopImage(for: $0) }
    }

    /// A glide's frames stream to the window server unread; the landing is an
    /// `applyFrame`, which the engine verifies. AppKit fits a window to the
    /// neighbour display while more than half of it lies there and keeps that
    /// height, so the size is written again once a gliding window has most of
    /// it back on its own display, and when a leaving window lands at its park.
    private static func makeAnimator(
        host: any PluginHost, refits: Refits, duration: Double, easing: BezierCurve
    ) -> Animator {
        Animator(duration: duration, easing: easing) { [weak host] entry, frame, monitor in
            guard let host else { return false }
            let again = entry.needsSize?(frame) == true
            if frame == entry.to {
                let forceSize = entry.landsAtPark
                    || (again && refits.monitors[monitor, default: []].insert(entry.id).inserted)
                host.applyFrame(entry.id, frame, on: monitor, forceSize: forceSize)
                return true
            }
            let forceSize = again && refits.monitors[monitor, default: []].insert(entry.id).inserted
            return host.dispatchFrame(entry.id, frame, on: monitor, forceSize: forceSize)
        }
    }

    var glidesInstant: Bool { !windowsMove || animator.instant }

    var slidesInstant: Bool { animator.instant }

    func inFlight(on monitor: MonitorId?) -> Bool {
        animator.inFlight(on: monitor)
    }

    func coverActive(on monitor: MonitorId?) -> Bool {
        proxy.isActive(on: monitor)
    }

    func publish(_ publication: TransitionPublication) {
        let monitor = publication.monitor.id
        if glidesInstant {
            for (id, box) in publication.targets {
                host.applyFrame(id, box, on: monitor, forceSize: false)
            }
            publication.settled(false)
            return
        }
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
        let isParked = { [weak host] frame in host?.windowDecorations.isParked(frame) ?? false }
        let screen = publication.monitor.frame
        refits.monitors[monitor] = []
        let plan = TransitionPlan.glide(
            targets: publication.targets,
            current: current,
            opening: publication.opening,
            area: publication.area,
            screen: screen,
            dockOnRight: publication.dockOnRight,
            panDirection: publication.direction,
            shared: TransitionPlan.sharedEdges(of: publication.monitor, among: host.monitors),
            isParked: isParked
        )
        for (id, windows) in plan.covers.sorted(by: { $0.key < $1.key }) {
            host.raise(windows.sorted())
        }
        for (id, frame) in plan.snaps where !publication.snap.contains(id) {
            host.applyFrame(id, frame, on: monitor, forceSize: false)
        }
        for (id, frame) in plan.stages {
            host.dispatchFrame(id, frame, on: monitor, forceSize: false)
        }
        let entries = plan.steps.filter { host.records[$0.id] != nil }.map(Animator.Entry.init)
        animator.animate(entries: entries, kind: .glide, on: monitor, timing: .spring) { cancelled in
            publication.settled(cancelled)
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

    func reload(duration: Double, easing: BezierCurve, windowsMove: Bool) {
        animator.finishAllNow()
        self.windowsMove = windowsMove
        animator = Self.makeAnimator(host: host, refits: refits, duration: duration, easing: easing)
    }
}

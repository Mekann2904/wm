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
    /// The operation every frame written on a monitor goes through: the newest transition's.
    /// The frames that land the motion a new transition supersedes go through it as well,
    /// because the kernel already refuses the superseded operation's own frames.
    private final class Operations {
        var current: [MonitorId: any TransitionOperation] = [:]
    }
    private let refits = Refits()
    private let operations = Operations()

    init(host: any PluginHost, duration: Double, easing: BezierCurve, windowsMove: Bool) {
        self.host = host
        self.windowsMove = windowsMove
        proxy = WorkspaceSlideProxy { [weak host] monitor in
            host.flatMap { Self.wallpaper(on: monitor.id, host: $0) }
        }
        animator = Self.makeAnimator(operations: operations, refits: refits, duration: duration, easing: easing)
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
    /// Every frame goes through the monitor's transition operation; the engine
    /// refuses it once it ended that transition.
    private static func makeAnimator(
        operations: Operations, refits: Refits, duration: Double, easing: BezierCurve
    ) -> Animator {
        Animator(duration: duration, easing: easing) { [operations, refits] entry, frame, monitor in
            guard let operation = operations.current[monitor] else { return false }
            let again = entry.needsSize?(frame) == true
            let refit = again && refits.monitors[monitor, default: []].insert(entry.id).inserted
            if frame == entry.to {
                operation.applyFrame(entry.id, frame, forceSize: entry.landsAtPark || refit)
                return true
            }
            return operation.dispatchFrame(entry.id, frame, forceSize: refit)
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

    func coverPresented(on monitor: MonitorId) -> Bool {
        proxy.isPresenting(on: monitor)
    }

    func publish(_ publication: TransitionPublication) {
        let monitor = publication.monitor.id
        let operation = publication.operation
        operations.current[monitor] = operation
        if glidesInstant {
            for (id, box) in publication.targets {
                operation.applyFrame(id, box)
            }
            publication.settled(false)
            return
        }
        for id in publication.snap {
            if let box = publication.targets[id] {
                operation.applyFrame(id, box)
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
        for (_, windows) in plan.covers.sorted(by: { $0.key < $1.key }) {
            operation.raise(windows.sorted())
        }
        for (id, frame) in plan.snaps where !publication.snap.contains(id) {
            operation.applyFrame(id, frame)
        }
        for (id, frame) in plan.stages {
            operation.dispatchFrame(id, frame)
        }
        let entries = plan.steps.filter { host.records[$0.id] != nil }.map(Animator.Entry.init)
        animator.animate(entries: entries, kind: .glide, on: monitor, timing: .spring) { cancelled in
            publication.settled(cancelled)
        }
    }

    func slide(
        _ entries: [TransitionEntry], operation: any TransitionOperation, settled: @escaping (Bool) -> Void
    ) {
        let monitor = operation.monitor
        operations.current[monitor] = operation
        animator.animate(
            entries: entries.map(Animator.Entry.init), kind: .workspaceSlide, on: monitor, settled: settled)
    }

    func cover(
        monitor: MonitorInfo,
        viewport: Box,
        entries: [TransitionEntry],
        operation: any TransitionOperation,
        reveal: @escaping () -> Void,
        settled: @escaping () -> Void
    ) -> Bool {
        // The overview asks for a switch while its overlay stands and leaves once the cover
        // shows. The display's capture leaves this process's windows out, the overlay among
        // them, so the cover is made as on any switch; its list of windows is read anew there,
        // the overlay being younger than the one held.
        proxy.animate(
            monitor: monitor, viewport: viewport, entries: entries, duration: animator.duration,
            overlayOpen: host.windowDecorations.snapshot.overlayOpen,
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
        if !slidesInstant {
            proxy.prewarm(monitors: changed)
        }
    }

    func prewarm(monitors: [MonitorInfo]) {
        guard !slidesInstant else { return }
        proxy.prewarm(monitors: monitors)
    }

    func prewarmSnapshots(of windows: [WindowId]) {
        WorkspaceSlide.prewarmSnapshots(of: windows)
    }

    func snapshot(of window: WindowId, size: (width: Double, height: Double)) -> CGImage? {
        WorkspaceSlide.cachedSnapshot(for: window, current: CGSize(width: size.width, height: size.height))
    }

    func reload(duration: Double, easing: BezierCurve, windowsMove: Bool) {
        animator.finishAllNow()
        self.windowsMove = windowsMove
        animator = Self.makeAnimator(operations: operations, refits: refits, duration: duration, easing: easing)
        if slidesInstant {
            proxy.prune(keeping: [])
            WorkspaceSlide.clearSnapshots()
        }
    }
}

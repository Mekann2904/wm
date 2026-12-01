import Foundation

extension Engine {
    var transitionsAnimate: Bool { transitionExtension?.instant == false }

    var slideInFlight: Bool {
        transitionExtension?.inFlight(on: nil) == true || transitionExtension?.coverActive(on: nil) == true
    }

    func slideInFlight(on monitor: MonitorId) -> Bool {
        transitionExtension?.inFlight(on: monitor) == true || transitionExtension?.coverActive(on: monitor) == true
    }

    func slideInFlight(forWindow id: WindowId) -> Bool {
        guard let record = catalog.records[id], let monitor = spaceMonitor(for: record)?.id else { return false }
        return slideInFlight(on: monitor)
    }

    func inFlightAppliedFrame(_ id: WindowId) -> Box? {
        guard slideInFlight(forWindow: id) else { return nil }
        return lastApplied[id]
    }

    func lastAppliedFrame(_ id: WindowId) -> Box? {
        lastApplied[id]
    }

    private func supersedePublication(on monitor: MonitorId) {
        publicationCoordinator.reset(on: monitor)
        if slideInFlight(on: monitor) { stopTransitions(on: monitor) }
    }

    func landCover(on monitor: MonitorId) {
        guard transitionExtension?.coverActive(on: monitor) == true else { return }
        Trace.log("cover landed by publication monitor=\(monitor)")
        transitionExtension?.landCover(on: monitor)
    }

    func publishBoxes(
        monitor: MonitorInfo,
        animated: Bool,
        snap: Set<WindowId> = [],
        panDirection: Int = 0
    ) -> [WindowId: Box] {
        guard !suspendedDisplays.contains(monitor.id) else { return [:] }
        landCover(on: monitor.id)
        let index = store.activeWorkspaceIndex(for: monitor.id)
        guard animated, transitionsAnimate, let transitions = transitionExtension else {
            supersedePublication(on: monitor.id)
            parkPending(on: monitor.id)
            drainPendingAdoptions(on: monitor.id)
            supersedePublication(on: monitor.id)
            let boxes = resolveTargetBoxes(monitor: monitor, workspaceIndex: index)
            for (id, box) in boxes {
                applyFrame(id, box, on: monitor.id)
            }
            applyFloating(for: monitor, workspaceIndex: index)
            notePublishedBoxes(boxes, for: monitor)
            if deferred.prunes.remove(monitor.id) != nil {
                pruneEmptyInactiveWorkspaces(on: monitor.id)
            }
            return boxes
        }
        let boxes = resolveTargetBoxes(monitor: monitor, workspaceIndex: index)
        let generation = publicationCoordinator.begin(on: monitor.id)
        transitions.publish(
            TransitionPublication(
                monitor: monitor,
                targets: boxes,
                snap: Set(boxes.keys).intersection(snap),
                direction: panDirection,
                area: tilingArea(for: monitor),
                dockOnRight: panelReservesWidth(on: monitor),
                otherMonitors: store.monitors.filter { $0.id != monitor.id }.map(\.frame),
                settled: { [weak self] cancelled in
                    self?.animationDidComplete(generation: generation, cancelled: cancelled, on: monitor.id)
                }
            ))
        applyFloating(for: monitor, workspaceIndex: index)
        notePublishedBoxes(boxes, for: monitor)
        return boxes
    }
}

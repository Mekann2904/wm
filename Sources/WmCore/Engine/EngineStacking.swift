import ApplicationServices
import Foundation

enum StackingPass {
    struct Surface: Equatable {
        let id: WindowId
        let pid: pid_t
        let tiled: Bool?
        let systemPrompt: Bool
    }

    static func raises(_ frontToBack: [Surface], raised: WindowId) -> [Surface] {
        frontToBack.filter { surface in
            guard surface.id != raised else { return false }
            if let tiled = surface.tiled { return !tiled }
            return surface.systemPrompt
        }.reversed()
    }
}

extension Engine {
    /// The window list query makes the window server commit the daemon's
    /// pending transactions first and waits for them, 25-50 ms while a glide
    /// streams its frames, on the main thread; a glide in flight defers the pass
    /// to its settle.
    func raiseFloatersAboveTiled(after record: WindowRecord) {
        if slideInFlight(forWindow: record.windowID) {
            deferred.floaterRaises.insert(record.windowID)
            return
        }
        raiseFloaters(record)
    }

    func raiseDeferredFloaters(on monitor: MonitorId) {
        let ids = deferred.floaterRaises.filter { id in
            catalog.records[id].flatMap { spaceMonitor(for: $0)?.id } == monitor
        }
        deferred.floaterRaises.subtract(ids)
        for id in ids {
            if let record = catalog.records[id] { raiseFloaters(record) }
        }
    }

    private func raiseFloaters(_ record: WindowRecord) {
        guard let snapshots = AXKernel.windowList([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        else { return }

        var elements: [WindowId: AXUIElement] = [:]
        var frontToBack: [StackingPass.Surface] = []
        for snapshot in snapshots {
            guard snapshot.onScreen, snapshot.layer == 0, snapshot.pid > 0, snapshot.pid != getpid()
            else { continue }
            let known = catalog.records[snapshot.id]
            elements[snapshot.id] = known?.element
            frontToBack.append(
                StackingPass.Surface(
                    id: snapshot.id,
                    pid: snapshot.pid,
                    tiled: known?.isTiled,
                    systemPrompt: known == nil && WindowCatalog.isSystemPrompt(pid: snapshot.pid)
                )
            )
        }
        for surface in StackingPass.raises(frontToBack, raised: record.windowID) {
            let element = elements[surface.id]
            AXKernel.lane(for: surface.pid).async {
                let target = element ?? AXKernel.windowElement(pid: surface.pid, windowID: surface.id)
                var outcome = "no element"
                if let target {
                    outcome = "raise=\(AXUIElementPerformAction(target, kAXRaiseAction as CFString).rawValue)"
                }
                Trace.log("stacking raise id=\(surface.id) pid=\(surface.pid) \(outcome)")
            }
        }
    }
}

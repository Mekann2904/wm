import ApplicationServices
import Foundation

struct RevealMask {
    let subjects: Set<WindowId>
    let covers: [WindowId]
}

extension Engine {
    /// The windows a glide keeps above `id` while it slides out under them;
    /// empty when `id` is not crossing a shared edge.
    func revealCovers(for id: WindowId) -> [WindowId] {
        revealMasks.values.first { $0.subjects.contains(id) }?.covers ?? []
    }

    func releaseRevealMask(on monitor: MonitorId?) {
        if let monitor { revealMasks[monitor] = nil } else { revealMasks.removeAll() }
    }

    func raise(_ coverIDs: Set<WindowId>, over subjects: [WindowId], on monitor: MonitorId, then: @escaping () -> Void) {
        guard !coverIDs.isEmpty else { return then() }
        var order: [WindowId] = []
        if let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) {
            order = AXKernel.parseWindowList(raw).map(\.id)
        }

        var raised: [(id: WindowId, pid: pid_t, element: AXUIElement)] = []
        for id in StackingPass.revealRaises(covers: coverIDs, frontToBack: order) {
            guard let record = catalog.records[id] else { continue }
            raised.append((id, record.pid, record.element))
        }
        revealMasks[monitor] = RevealMask(subjects: Set(subjects), covers: raised.map(\.id))
        AXKernel.queue.async { [weak self] in
            for raise in raised {
                AXKernel.lane(for: raise.pid).sync {
                    AXKernel.applyMessagingTimeout(raise.element)
                    let rc = AXUIElementPerformAction(raise.element, kAXRaiseAction as CFString).rawValue
                    AXKernel.applyMessagingTimeout(raise.element)
                    Trace.log("reveal raise id=\(raise.id) pid=\(raise.pid) rc=\(rc)")
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let record = raised.last.flatMap({ self.catalog.records[$0.id] }) {
                    self.raiseFloatersAboveTiled(after: record)
                }
                then()
            }
        }
    }
}

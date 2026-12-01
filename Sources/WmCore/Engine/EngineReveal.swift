import ApplicationServices
import Foundation

extension Engine {
    func reveal(_ requests: [RevealRequest], on monitor: MonitorId, then: @escaping () -> Void) {
        let coverIDs = Set(requests.flatMap(\.covers))
        var order: [WindowId] = []
        if let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) {
            order = AXKernel.parseWindowList(raw).map(\.id)
        }
        var raised: [(id: WindowId, pid: pid_t, element: AXUIElement)] = []
        for id in StackingPass.revealRaises(covers: coverIDs, frontToBack: order) {
            guard let record = catalog.records[id] else { continue }
            raised.append((id, record.pid, record.element))
        }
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
                self.revealWrites(requests.map { (id: $0.id, frame: $0.approach) }, on: monitor) {
                    let landing = requests.filter { $0.target != $0.approach }
                    guard !landing.isEmpty else { return then() }
                    self.revealWrites(landing.map { (id: $0.id, frame: $0.target) }, on: monitor, then: then)
                }
            }
        }
    }

    private func revealWrites(
        _ writes: [(id: WindowId, frame: Box)],
        on monitor: MonitorId,
        then: @escaping () -> Void
    ) {
        var pids: Set<pid_t> = []
        for write in writes {
            applyFrame(write.id, write.frame, on: monitor, forceSize: false)
            guard let pid = catalog.records[write.id]?.pid else { continue }
            pids.insert(pid)
        }
        guard !pids.isEmpty else { return then() }
        let pending = DispatchGroup()
        for pid in pids {
            pending.enter()
            AXKernel.lane(for: pid).async {
                DispatchQueue.main.async { pending.leave() }
            }
        }
        pending.notify(queue: .main) { then() }
    }
}

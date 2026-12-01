import ApplicationServices
import Foundation

struct RevealMask {
    let subjects: Set<WindowId>
    let covers: [WindowId]
}

extension Engine {
    /// The windows a glide keeps above `id` while it uncovers them; empty when
    /// `id` is not being revealed.
    func revealCovers(for id: WindowId) -> [WindowId] {
        revealMasks.values.first { $0.subjects.contains(id) }?.covers ?? []
    }

    func releaseRevealMask(on monitor: MonitorId?) {
        if let monitor { revealMasks[monitor] = nil } else { revealMasks.removeAll() }
    }

    func reveal(_ requests: [RevealRequest], on monitor: MonitorId, then: @escaping () -> Void) {
        let coverIDs = Set(requests.flatMap(\.covers))
        if coverIDs.isEmpty {
            landRevealRequests(requests, on: monitor, then: then)
            return
        }
        var order: [WindowId] = []
        if let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) {
            order = AXKernel.parseWindowList(raw).map(\.id)
        }
        var raised: [(id: WindowId, pid: pid_t, element: AXUIElement)] = []
        for id in StackingPass.revealRaises(covers: coverIDs, frontToBack: order) {
            guard let record = catalog.records[id] else { continue }
            raised.append((id, record.pid, record.element))
        }
        revealMasks[monitor] = RevealMask(subjects: Set(requests.map(\.id)), covers: raised.map(\.id))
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
                self.landRevealRequests(requests, on: monitor, then: then)
            }
        }
    }

    private func landRevealRequests(_ requests: [RevealRequest], on monitor: MonitorId, then: @escaping () -> Void) {
        revealWrites(requests.map { (id: $0.id, frame: $0.approach) }, on: monitor) {
            let landing = requests.filter { $0.target != $0.approach }
            guard !landing.isEmpty else { return then() }
            self.revealWrites(landing.map { (id: $0.id, frame: $0.target) }, on: monitor, then: then)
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

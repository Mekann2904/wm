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

    static func revealRaises(covers: Set<WindowId>, frontToBack: [WindowId]) -> [WindowId] {
        let listed = frontToBack.filter(covers.contains).reversed()
        return covers.filter { !frontToBack.contains($0) } + listed
    }
}

extension Engine {
    func raiseFloatersAboveTiled(after record: WindowRecord) {
        guard let raw = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        else { return }

        var elements: [WindowId: AXUIElement] = [:]
        var frontToBack: [StackingPass.Surface] = []
        for snapshot in AXKernel.parseWindowList(raw) {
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

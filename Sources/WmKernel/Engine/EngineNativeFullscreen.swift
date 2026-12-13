import Foundation
import WmCore

extension Engine {
    static let fullscreenShapeTolerance: Double = 1
    static let fullscreenSliverMaxHeight: Double = 120
    static let fullscreenWidthFraction: Double = 0.98
    static let nativeFullscreenExitRestoreDelay: TimeInterval = 0.6

    package static func fullscreenShaped(_ frame: Box, monitors: [MonitorInfo]) -> Bool {
        for monitor in monitors {
            let mFrame = monitor.frame
            guard mFrame.width > 0, mFrame.height > 0 else { continue }
            let deltas = [
                abs(frame.x - mFrame.x),
                abs(frame.y - mFrame.y),
                abs(frame.width - mFrame.width),
                abs(frame.height - mFrame.height),
            ]
            if deltas.allSatisfy({ $0 <= fullscreenShapeTolerance }),
                deltas.filter({ $0 > 0 }).count <= 1
            { return true }
            if frame.width >= fullscreenWidthFraction * mFrame.width,
                frame.height < fullscreenSliverMaxHeight
            { return true }
        }
        return false
    }

    package static func shouldProbeNativeFullscreen(flagged: Bool, frame: Box, monitors: [MonitorInfo]) -> Bool {
        flagged || fullscreenShaped(frame, monitors: monitors)
    }

    package static func fullscreenFlagDisagrees(
        flagged: Bool,
        composited: Bool,
        frame: Box,
        monitors: [MonitorInfo]
    ) -> Bool {
        guard composited else { return false }
        return fullscreenShaped(frame, monitors: monitors) != flagged
    }

    package func probeNativeFullscreen(id: WindowId, fromBackstop: Bool = false) {
        guard let record = catalog.records[id],
            !nativeFullscreenProbes.contains(id),
            fromBackstop || !nativeFullscreenBlindPids.contains(record.pid)
        else { return }
        nativeFullscreenProbes.insert(id)
        let read = readNativeFullscreen
        let element = record.element
        let pid = record.pid
        AXKernel.lane(for: pid).async { [weak self] in
            let answer = read(element)
            DispatchQueue.main.async {
                guard let self else { return }
                self.nativeFullscreenProbes.remove(id)
                guard self.catalog.records[id] === record else { return }
                guard let value = answer else {
                    self.nativeFullscreenBlindPids.insert(pid)
                    return
                }
                self.nativeFullscreenBlindPids.remove(pid)
                self.setNativeFullscreen(value, id: id)
            }
        }
    }

    package func setNativeFullscreen(_ on: Bool, id: WindowId) {
        guard let record = catalog.records[id], record.isNativeFullscreen != on else { return }
        record.isNativeFullscreen = on
        if on {
            applier.cancelPending(windowIDs: [id])
            applier.invalidate(id)
            record.writeFailures = 0
            spaceLog("fullscreen enter id=\(id) owner=\(record.ownerName)")
        } else {
            applier.invalidate(id)
            spaceLog("fullscreen exit id=\(id) owner=\(record.ownerName)")
            let monitorID = assignment(of: id)?.monitor ?? spaceMonitor(for: record)?.id
            if let monitorID {
                DispatchQueue.main.asyncAfter(deadline: .now() + Engine.nativeFullscreenExitRestoreDelay) { [weak self] in
                    self?.restoreAfterNativeFullscreenExit(id: id, monitorID: monitorID)
                }
            }
        }
    }

    package func restoreAfterNativeFullscreenExit(id: WindowId, monitorID: MonitorId) {
        guard let record = catalog.records[id],
            !record.isNativeFullscreen,
            let monitor = store.monitor(with: monitorID),
            !hasActiveTransition(on: monitorID)
        else { return }
        relayout(monitor: monitor, animated: false)
    }
}

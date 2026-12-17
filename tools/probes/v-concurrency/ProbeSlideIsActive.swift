@testable import Transitions
import Foundation
import WmCore

func probeTsanSlideIsActive() {
    let rounds = 20_000
    FileHandle.standardError.write(Data("probe C5: isActive read on a background thread while main cancels\n".utf8))
    let proxy = WorkspaceSlideProxy(desktopImage: { _ in nil })
    let monitor = MonitorInfo(id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800), frame: Box(x: 0, y: 0, width: 1000, height: 800))
    _ = proxy.animate(monitor: monitor, viewport: monitor.workArea, entries: [], duration: 0.2, applyRealFrames: {}, completion: {})
    let slideDone = DispatchSemaphore(value: 0)
    DispatchQueue(label: "probe.asks", qos: .userInitiated).async {
        for _ in 0..<rounds {
            _ = proxy.isActive(on: monitor.id)
        }
        slideDone.signal()
    }
    for _ in 0..<rounds {
        proxy.cancel(on: monitor.id)
    }
    _ = slideDone.wait(timeout: .now() + 60)
    FileHandle.standardError.write(Data("probe done\n".utf8))
}

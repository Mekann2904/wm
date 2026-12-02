import CoreGraphics
import Foundation

protocol OverviewPresenting: AnyObject {
    var isOpen: Bool { get }
    var openedAt: CFAbsoluteTime? { get }
    var lastReveal: OverviewStatus.Reveal? { get }
    func close(immediate: Bool)
    func refresh()
    func contextWillChange(on monitor: MonitorId)
    func workspaceChanged(monitorID: MonitorId)
}

extension OverviewPresenting {
    var openedAt: CFAbsoluteTime? { nil }
    var lastReveal: OverviewStatus.Reveal? { nil }
}

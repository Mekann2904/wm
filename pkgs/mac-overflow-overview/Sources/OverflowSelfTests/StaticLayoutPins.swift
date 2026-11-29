@testable import OverflowKit
import Foundation

/// A layout override a self-test sets directly: one pin for every workspace.
final class StaticLayoutPins: LayoutOverride {
    let precedence: Int
    var pin: LayoutPin?
    var fills: [FillAction] = []
    var released: [WindowId] = []
    var carried: [(window: WindowId, to: ObjectIdentifier)] = []
    var selections: [WindowId] = []

    init(precedence: Int = 0) {
        self.precedence = precedence
    }

    func pin(in workspace: Workspace, monitor: MonitorInfo) -> LayoutPin? { pin }

    func frame(for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo, area: Box) -> Box {
        area.insetBy(pin.solitary ? 0 : 10)
    }

    func setFill(_ action: FillAction, for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) {
        fills.append(action)
        if action == .off { self.pin = nil }
    }

    func release(_ pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) {
        if self.pin == pin { self.pin = nil }
        released.append(pin.window)
    }

    func carry(_ pin: LayoutPin, from: Workspace, to: Workspace, monitor: MonitorInfo) {
        carried.append((pin.window, ObjectIdentifier(to)))
    }

    func selected(_ window: WindowId, pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) -> Bool {
        selections.append(window)
        self.pin = LayoutPin(window: window, solitary: pin.solitary, releasedByPan: pin.releasedByPan)
        return true
    }
}

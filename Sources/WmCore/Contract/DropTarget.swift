import Foundation

/// Where a dragged window lands if the pointer lets go where it is: the window, the monitor
/// and its slot on screen, in the engine's screen coordinates. The kernel reports one for
/// every change while a window is dragged, and nil when the pointer judges no landing slot
/// or the drag is over.
public struct DropTarget: Equatable {
    public let window: WindowId
    public let monitor: MonitorId
    public let slot: Box

    public init(window: WindowId, monitor: MonitorId, slot: Box) {
        self.window = window
        self.monitor = monitor
        self.slot = slot
    }
}

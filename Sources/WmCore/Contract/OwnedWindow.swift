import Foundation

/// A window a plugin claimed, and the only way the plugin writes its frame. Every member is
/// refused once the plugin released the window or the daemon stopped the plugin.
public final class OwnedWindow {
    /// The window as the kernel numbers it.
    public let id: WindowId

    private let write: (OwnedWindow, Box, MonitorId?, Bool) -> Bool
    private let park: (OwnedWindow, MonitorInfo, ParkCorner?) -> Box?
    private let detachWindow: (OwnedWindow) -> Bool
    private var live = true

    package init(
        id: WindowId,
        write: @escaping (OwnedWindow, Box, MonitorId?, Bool) -> Bool,
        park: @escaping (OwnedWindow, MonitorInfo, ParkCorner?) -> Box?,
        detach: @escaping (OwnedWindow) -> Bool
    ) {
        self.id = id
        self.write = write
        self.park = park
        self.detachWindow = detach
    }

    /// Ends the claim of this window; every member answers false or nil from here on.
    package func end() {
        live = false
    }

    /// Writes `frame` to the window through the kernel's write lane. False when the kernel
    /// knows no such window, holds its writes, a gesture has it, or the claim ended.
    @discardableResult public func applyFrame(_ frame: Box, on monitor: MonitorId? = nil, forceSize: Bool = false) -> Bool {
        live ? write(self, frame, monitor, forceSize) : false
    }

    /// Where the window parks on `monitor`, from the size the kernel last wrote or observed;
    /// nil when the kernel knows no such window or the claim ended.
    public func parkFrame(monitor: MonitorInfo, corner: ParkCorner? = nil) -> Box? {
        live ? park(self, monitor, corner) : nil
    }

    /// Takes the window out of the workspace model as a float of the plugin's own; false when
    /// the kernel knows no such window or the claim ended.
    @discardableResult public func detach() -> Bool {
        live ? detachWindow(self) : false
    }
}

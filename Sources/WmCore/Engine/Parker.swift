import Foundation
struct Parker {
    public init() {}

    public func parkedFrame(
        windowSize: (width: Double, height: Double),
        monitor: MonitorInfo,
        corner: ParkCorner = .bottomLeft
    ) -> Box {
        let bottom = monitor.workArea.y + monitor.workArea.height
        switch corner {
        case .bottomLeft:
            return Box(
                x: monitor.workArea.x - windowSize.width + 1,
                y: bottom - 1,
                width: windowSize.width,
                height: windowSize.height
            )
        case .bottomRight:
            return Box(
                x: monitor.workArea.x + monitor.workArea.width - 1,
                y: bottom - 1,
                width: windowSize.width,
                height: windowSize.height
            )
        }
    }

    public func isParked(
        _ frame: Box,
        monitors: [MonitorInfo]
    ) -> Bool {
        parkedMonitor(of: frame, monitors: monitors) != nil
    }

    public func parkedMonitor(
        of frame: Box,
        monitors: [MonitorInfo]
    ) -> MonitorId? {
        var best: (MonitorId, Double)?
        for monitor in monitors {
            guard let distance = Parker.cornerDistance(frame, monitor: monitor) else { continue }
            if best == nil || distance < best!.1 {
                best = (monitor.id, distance)
            }
        }
        return best?.0
    }

    // The platform never places a window at the corner y: the window server keeps 32 points of a
    // borderless window on screen and AppKit keeps a titled window's 28-point bar, so a window that
    // was written to the corner is read back at bottom - 32 at the lowest.
    static let parkZoneBottomTolerance: Double = 40

    private static func cornerDistance(_ frame: Box, monitor: MonitorInfo) -> Double? {
        let left = monitor.workArea.x
        let right = monitor.workArea.x + monitor.workArea.width
        let bottom = monitor.workArea.y + monitor.workArea.height
        guard frame.y >= bottom - Parker.parkZoneBottomTolerance else { return nil }
        if frame.x + frame.width <= left + 2 {
            return abs(frame.x + frame.width - (left + 1)) + abs(frame.y - (bottom - 1))
        }
        if frame.x >= right - 2 {
            return abs(frame.x - (right - 1)) + abs(frame.y - (bottom - 1))
        }
        return nil
    }
}

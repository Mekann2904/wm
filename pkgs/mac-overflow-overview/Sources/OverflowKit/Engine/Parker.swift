import Foundation

public enum ParkCorner {
    case bottomLeft
    case bottomRight

    public static func parkingCorner(
        for monitor: MonitorInfo,
        monitors: [MonitorInfo]
    ) -> ParkCorner {
        let area = monitor.workArea
        let bottom = area.y + area.height
        func spill(_ corner: ParkCorner) -> Double {
            var worst = 0.0
            for other in monitors where other.id != monitor.id {
                let vertical = max(0, other.frame.y + other.frame.height - (bottom - 1))
                guard vertical > 0 else { continue }
                let horizontal: Bool
                switch corner {
                case .bottomLeft: horizontal = other.frame.x < area.x + 1
                case .bottomRight: horizontal = other.frame.x + other.frame.width > area.x + area.width - 1
                }
                if horizontal { worst = max(worst, min(vertical, other.frame.height)) }
            }
            return worst
        }
        return spill(.bottomRight) < spill(.bottomLeft) ? .bottomRight : .bottomLeft
    }
}

public struct Parker {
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

    static let parkZoneBottomTolerance: Double = 30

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

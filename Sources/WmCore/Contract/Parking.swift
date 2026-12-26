public enum ParkCorner {
    case bottomLeft
    case bottomRight

    public static func parkingCorner(
        for monitor: MonitorInfo,
        monitors: [MonitorInfo]
    ) -> ParkCorner {
        guard monitors.count > 1 else { return .bottomLeft }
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


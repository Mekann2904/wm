import Foundation
import WmCore
package struct Parker {
    public init() {}

    @inline(__always)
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

    /// Lower bound on `frame.y` for any parked window across `monitors`. Any window with
    /// `frame.y < minParkY` cannot be parked, avoiding monitor-array loops in hot publication passes.
    @inline(__always)
    static func minimumParkY(for monitors: [MonitorInfo]) -> Double {
        var minY = Double.infinity
        for m in monitors {
            let y = m.workArea.y + m.workArea.height - Parker.parkZoneBottomTolerance
            if y < minY { minY = y }
        }
        return minY
    }

    /// Whether a display shows the frame as a window: some of it lies inside the work area above
    /// the band the platform's clamp can keep of a parked frame, and wider than the one-point
    /// strip a parked frame leaves (two points at most, for rounding).
    private static func shownOn(_ frame: Box, monitor: MonitorInfo) -> Bool {
        let area = monitor.workArea
        let width = min(frame.x + frame.width, area.x + area.width) - max(frame.x, area.x)
        let bandTop = area.y + area.height - Parker.parkedTargetClampTolerance - 1
        return width > 2 && max(frame.y, area.y) < min(frame.y + frame.height, bandTop)
    }

    /// Whether `observed` is still the parked corner of `target` after the platform clamped
    /// the window, usually upward to keep its title bar reachable. The side the target hangs
    /// off is what keeps it parked, however far the platform moved it along the other axis.
    package func matchesParkedTarget(
        _ observed: Box,
        target: Box,
        monitors: [MonitorInfo]
    ) -> Bool {
        // A known parking target can spill onto a neighbor even when it is the best corner.
        guard let monitorID = nearestCorner(of: target, monitors: monitors) else { return false }
        if nearestCorner(of: observed, monitors: monitors) == monitorID { return true }
        // The platform clamps a parked frame upward to keep its title bar reachable, farther
        // than the 40 points `parkedMonitor` recognizes for an unpaired frame. A frame that
        // moved 80 points up is on its way back into the workspace, not clamped at the corner.
        guard observed.y >= target.y - Parker.parkedTargetClampTolerance,
            observed.y <= target.y + 2
        else { return false }
        guard let monitor = monitors.first(where: { $0.id == monitorID }) else { return false }
        let area = monitor.workArea
        let left = area.x
        let right = area.x + area.width
        if target.x >= right - 2 {
            return observed.x >= right - 2
        }
        if target.x + target.width <= left + 2 {
            return observed.x + observed.width <= left + 2
        }
        return false
    }

    public func parkedMonitor(
        of frame: Box,
        monitors: [MonitorInfo]
    ) -> MonitorId? {
        guard let candidate = nearestCorner(of: frame, monitors: monitors) else { return nil }
        for m in monitors where m.id != candidate {
            if Parker.shownOn(frame, monitor: m) { return nil }
        }
        return candidate
    }

    private func nearestCorner(of frame: Box, monitors: [MonitorInfo]) -> MonitorId? {
        var bestID: MonitorId = 0
        var bestDist = Double.infinity
        for monitor in monitors {
            guard let distance = Parker.cornerDistance(frame, monitor: monitor) else { continue }
            if distance < bestDist {
                bestDist = distance
                bestID = monitor.id
            }
        }
        return bestDist.isFinite ? bestID : nil
    }

    // Covers the platform's clamps: 32 points of a borderless window, a titled window's 28-point bar.
    static let parkZoneBottomTolerance: Double = 40
    static let parkedTargetClampTolerance: Double = 80

    private static func cornerDistance(_ frame: Box, monitor: MonitorInfo) -> Double? {
        let left = monitor.workArea.x
        let right = monitor.workArea.x + monitor.workArea.width
        let bottom = monitor.workArea.y + monitor.workArea.height
        guard frame.y >= bottom - Parker.parkZoneBottomTolerance else { return nil }
        if abs(frame.x + frame.width - left) <= 2 {
            return abs(frame.x + frame.width - (left + 1)) + abs(frame.y - (bottom - 1))
        }
        if abs(frame.x - right) <= 2 {
            return abs(frame.x - (right - 1)) + abs(frame.y - (bottom - 1))
        }
        return nil
    }
}

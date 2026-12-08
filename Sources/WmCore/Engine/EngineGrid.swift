import Foundation

extension Engine {
    public enum GridTarget {
        case toggle
        case on
        case off

        /// The three words `wm grid` takes. Nil for anything else.
        public static func parse(_ arguments: [String]) -> GridTarget? {
            switch arguments.first {
            case nil, "toggle": return .toggle
            case "on": return .on
            case "off": return .off
            default: return nil
            }
        }
    }

    /// How a window joins a workspace. A window that floats for its own reason (its class, a user
    /// choice, a write failure) floats in every workspace. Otherwise the workspace decides: a
    /// column when its grid is on, a float at the frame it arrived with when its grid is off.
    enum Seat: Equatable {
        case column
        case floating
    }

    static func seat(for record: WindowRecord, in workspace: Workspace) -> Seat {
        if record.classification == .floatingTracked { return .floating }
        if record.tilingMode == .userFloating || record.tilingMode == .writeFailureFloating {
            return .floating
        }
        return workspace.grid.isOn ? .column : .floating
    }

    /// The step a column the page parked comes on screen by: the nearest one this far in from the
    /// edge it was parked toward, each column further away one more step toward the centre.
    static let fanStep: Double = 32

    /// Where every member of a layout sits once its grid turns off. A window of a column the page
    /// shows keeps the frame it was written at. A window of a column the page parks comes on screen
    /// from the edge its column was parked toward, keeping the size and the vertical place its
    /// column gives it. Pure.
    static func gridOffLanding(
        columns: [[WindowId]],
        onPage: [WindowId: Box],
        offPage: [WindowId: Box],
        area: Box
    ) -> [WindowId: Box] {
        let centre = area.x + area.width / 2
        var landing: [WindowId: Box] = [:]
        var fromLeft = 0
        var fromRight = 0
        for column in columns {
            for id in column {
                if let kept = onPage[id] { landing[id] = kept }
            }
            let parked = column.compactMap { id in offPage[id].map { (id: id, box: $0) } }
            guard let nearest = parked.first else { continue }
            let leftward = nearest.box.x + nearest.box.width / 2 < centre
            let rank: Int
            if leftward {
                fromLeft += 1
                rank = fromLeft
            } else {
                fromRight += 1
                rank = fromRight
            }
            let step = fanStep * Double(rank)
            for entry in parked {
                let x = leftward
                    ? area.x + step
                    : area.x + area.width - entry.box.width - step
                landing[entry.id] = Box(
                    x: x, y: entry.box.y, width: entry.box.width, height: entry.box.height
                ).clamped(into: area)
            }
        }
        return landing
    }

    /// `wm grid`. Turns the grid of the active workspace on a display off or on.
    @discardableResult
    public func setGrid(_ target: GridTarget, monitorID: MonitorId?) -> MutationOutcome {
        fatalError("not implemented")
    }

    func turnGridOff(monitor: MonitorInfo, workspace: Workspace) {
        fatalError("not implemented")
    }

    func turnGridOn(monitor: MonitorInfo, workspace: Workspace) {
        fatalError("not implemented")
    }

    /// The one way a window joins a workspace whose grid is off: the frame is stored, the record
    /// says why it floats, and the frame is written when the workspace shows.
    func acceptFloatingArrival(
        _ record: WindowRecord,
        to monitor: MonitorInfo,
        workspace: Workspace,
        frame: Box
    ) {
        fatalError("not implemented")
    }

    /// Where a floating window of `workspace` may sit on `monitor`.
    func floatLanding(_ frame: Box, of workspace: Workspace, on monitor: MonitorInfo) -> Box {
        fatalError("not implemented")
    }
}

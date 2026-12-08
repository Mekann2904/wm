@testable import WmCore
import AppKit
import Foundation

extension SelfTest {
    mutating func gridOffLandingFansTheParkedColumnsOnScreen() {
        let area = Box(x: 100, y: 50, width: 1000, height: 700)
        let shown = Box(x: 100, y: 50, width: 496, height: 700)
        let second = Box(x: 604, y: 50, width: 496, height: 700)
        let landing = Engine.gridOffLanding(
            columns: [[1], [2], [3], [4]],
            onPage: [1: shown, 2: second],
            offPage: [
                3: Box(x: 1100, y: 50, width: 496, height: 700),
                4: Box(x: 1604, y: 50, width: 496, height: 700),
            ],
            area: area
        )
        check(
            landing[1] == shown && landing[2] == second,
            "a window of a column the page shows keeps the frame it was written at"
        )
        check(
            landing[3]?.x == area.x + area.width - 496 - 32,
            "the nearest parked column comes on screen 32 points in from the edge it was parked toward"
        )
        check(
            landing[4]?.x == area.x + area.width - 496 - 64,
            "each column further away comes one more step toward the centre"
        )
        check(
            landing[3]?.y == 50 && landing[3]?.width == 496 && landing[3]?.height == 700,
            "a landed window keeps the size and the vertical place its column gives it"
        )

        let mirrored = Engine.gridOffLanding(
            columns: [[1], [2], [3]],
            onPage: [1: shown],
            offPage: [
                2: Box(x: area.x - 496 + 1, y: 50, width: 496, height: 700),
                3: Box(x: area.x - 496 + 1, y: 50, width: 496, height: 700),
            ],
            area: area
        )
        check(
            mirrored[2]?.x == area.x + 32 && mirrored[3]?.x == area.x + 64,
            "a column parked toward the left edge lands mirrored, the nearest one 32 points in"
        )
        check(
            Engine.gridOffLanding(
                columns: [[1], [2]],
                onPage: [:],
                offPage: [
                    1: Box(x: 2000, y: 50, width: 496, height: 700),
                    2: Box(x: 2500, y: 50, width: 496, height: 700),
                ],
                area: area
            ).values.allSatisfy { $0.x >= area.x && $0.x + $0.width <= area.x + area.width },
            "a workspace whose page shows nothing keeps every column inside the tiling area"
        )
        check(
            Engine.gridOffLanding(
                columns: [[1]],
                onPage: [:],
                offPage: [1: Box(x: 2000, y: 50, width: 1400, height: 700)],
                area: area
            )[1] == Box(x: area.x, y: 50, width: 1400, height: 700),
            "a column wider than the tiling area is as far inside as it can be"
        )
        check(
            Engine.gridOffLanding(columns: [[1], [2]], onPage: [1: shown], offPage: [:], area: area)
                == [1: shown],
            "a layout the page shows entirely lands where it is"
        )
    }

    mutating func aFloatingWindowOffTheGridKeepsAStripOnTheDisplay() {
        let display = Box(x: 0, y: 0, width: 1000, height: 800)
        let hangingLeft = Box(x: -480, y: -380, width: 500, height: 400).hangingInside(display, strip: 24)
        check(
            hangingLeft.x + hangingLeft.width == 24 && hangingLeft.y + hangingLeft.height == 24,
            "a frame that hangs past the left and top edges keeps 24 points of it on the display"
        )
        check(
            hangingLeft.width == 500 && hangingLeft.height == 400,
            "keeping a strip on the display does not resize the window"
        )
        let hangingRight = Box(x: 1200, y: 900, width: 500, height: 400).hangingInside(display, strip: 24)
        check(
            hangingRight.x == 976 && hangingRight.y == 776,
            "a frame that hangs past the right and bottom edges keeps 24 points of it on the display"
        )
        let inside = Box(x: 100, y: 100, width: 400, height: 300)
        check(inside.hangingInside(display, strip: 24) == inside, "a frame inside the display is not moved")
        let sliver = Box(x: -1000, y: -1000, width: 10, height: 10).hangingInside(display, strip: 24)
        check(
            sliver == Box(x: 14, y: 14, width: 10, height: 10),
            "a window narrower than the strip stays on the display whole"
        )
    }

    mutating func aWindowJoinsAnOffWorkspaceAsAFloat() {
        let monitor = Self.isolatedDisplay(950, x: 950_000)
        let onGrid = Workspace(id: 1)
        let offGrid = Workspace(id: 2)
        offGrid.grid = .off(kept: WorkspaceState(columns: [[7]], focused: 7))
        let tiled = Self.isolatedRecord(950_001, on: monitor, space: 0)
        let userFloat = Self.isolatedRecord(950_002, on: monitor, space: 0)
        userFloat.tilingMode = .userFloating
        let failed = Self.isolatedRecord(950_003, on: monitor, space: 0)
        failed.tilingMode = .writeFailureFloating
        let gridOff = Self.isolatedRecord(950_004, on: monitor, space: 0)
        gridOff.tilingMode = .gridOffFloating
        let dialog = Self.isolatedRecord(950_005, on: monitor, space: 0, classification: .floatingTracked)

        check(
            Engine.seat(for: tiled, in: onGrid) == .column
                && Engine.seat(for: tiled, in: offGrid) == .floating,
            "a tiled window is a column on the grid and a float while it is off"
        )
        check(
            Engine.seat(for: userFloat, in: onGrid) == .floating
                && Engine.seat(for: userFloat, in: offGrid) == .floating
                && Engine.seat(for: failed, in: onGrid) == .floating
                && Engine.seat(for: failed, in: offGrid) == .floating,
            "a window that floats by its user's choice or a write failure floats in every workspace"
        )
        check(
            Engine.seat(for: dialog, in: onGrid) == .floating
                && Engine.seat(for: dialog, in: offGrid) == .floating,
            "a window its class keeps floating floats in every workspace"
        )
        check(
            Engine.seat(for: gridOff, in: onGrid) == .column,
            "a window that floated because its grid was off is a column again on the grid"
        )
        check(
            Engine.seat(for: gridOff, in: offGrid) == .floating,
            "a window that reached another workspace whose grid is off stays a float"
        )
    }

    mutating func theGridOfAWorkspaceKeepsTheLayoutItTurnsOff() {
        let workspace = Workspace(id: 3)
        check(
            workspace.grid.isOn && workspace.grid.kept == nil,
            "a workspace starts on the grid and carries no layout to return to"
        )
        let kept = WorkspaceState(
            columns: [[11, 12], [13]],
            viewport: 40,
            focused: 13,
            displayedPage: DisplayedPage(anchorWindow: 13, columnCount: 1)
        )
        workspace.grid = .off(kept: kept)
        check(
            !workspace.grid.isOn && workspace.grid.kept == kept,
            "off, the grid carries the whole layout it returns with"
        )
    }

    mutating func aWindowThatFloatsOffTheGridIsStillAFloat() {
        let monitor = Self.isolatedDisplay(951, x: 951_000)
        let record = Self.isolatedRecord(951_001, on: monitor, space: 0)
        record.tilingMode = .gridOffFloating
        check(record.isFloating && !record.isTiled, "a window that floats off the grid is a float, not a tile")
        check(
            StatePersistence.FloatingDisposition(tilingMode: .gridOffFloating) == .gridOffFloating
                && StatePersistence.FloatingDisposition.gridOffFloating.tilingMode == .gridOffFloating,
            "the grid-off reason survives the round trip through a floating disposition"
        )
        check(
            StatePersistence.FloatingDisposition(tilingMode: .tiled) == nil,
            "a tiled window has no floating disposition"
        )
    }
}

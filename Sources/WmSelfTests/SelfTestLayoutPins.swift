@testable import WmCore
import AppKit
import Foundation
@testable import WmKernel

/// A layout override a self-test sets directly: one pin, for every workspace
/// or for one of them.
final class StaticLayoutPins: LayoutOverride {
    let precedence: Int
    var pin: LayoutPin?
    /// When set, the pin answers for this workspace only.
    weak var workspace: Workspace?
    var fills: [FillAction] = []
    var released: [WindowId] = []
    var carried: [(window: WindowId, to: ObjectIdentifier)] = []
    var selections: [WindowId] = []
    /// true: an overview click into another workspace moves the pin there.
    var follows = false
    /// true: the pin's frame is the tiling area itself, as a maximize's is.
    var fillsArea = false
    /// When set, the pin's frame is this fraction of the area, centered: a zen-like box.
    var centeredFraction: Double?

    init(precedence: Int = 0) {
        self.precedence = precedence
    }

    func pin(in workspace: Workspace, monitor: MonitorInfo) -> LayoutPin? {
        self.workspace == nil || self.workspace === workspace ? pin : nil
    }

    func frame(for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo, area: Box) -> Box {
        if let centeredFraction {
            let width = max(1, (area.width * centeredFraction).rounded())
            return Box(x: (area.x + (area.width - width) / 2).rounded(), y: area.y.rounded(),
                       width: width, height: max(1, area.height.rounded()))
        }
        return fillsArea || pin.solitary ? area : area.insetBy(10)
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

    func followsSelection(_ window: WindowId, into workspace: Workspace, monitor: MonitorInfo) -> Bool {
        guard follows else { return false }
        self.workspace = workspace
        self.pin = LayoutPin(window: window, solitary: true, releasedByPan: true)
        return true
    }
}

extension SelfTest {
    private func pinFixture(config: Config = { var config = Config(); config.visibleColumns = 2; return config }())
        -> (engine: Engine, monitor: MonitorInfo, workspace: Workspace, policy: LayoutPolicy)
    {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        for index in 0..<3 {
            engine.catalog.register(
                WindowRecord(
                    windowID: WindowId(index + 1),
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: "Test",
                    title: "",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        let policy = LayoutPolicy(visibleColumns: 2)
        for index in 0..<3 {
            Model.insert(&workspace.state, WindowId(index + 1), nil, policy: policy)
        }
        engine.focusedWindowID = 1
        return (engine, monitor, workspace, policy)
    }

    /// The engine's side of a non-solitary pin whose frame is the tiling area:
    /// a maximize, whoever provides it.
    mutating func layoutPinToggleAndGeometry() {
        let fixture = pinFixture()
        let engine = fixture.engine, monitor = fixture.monitor, workspace = fixture.workspace
        let pins = StaticLayoutPins()
        engine.pins.add(pins)
        let provider = engine.pins.providers.first { $0 === pins }

        let area = engine.tilingArea(for: monitor)
        let plain = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        guard let slot1 = plain[1], let slot2 = plain[2] else {
            check(false, "pin fixture windows resolve target boxes")
            return
        }

        pins.pin = LayoutPin(window: 1, solitary: false, releasedByPan: false)
        check(engine.layoutPin(monitor: monitor.id, workspaceIndex: 0) == pins.pin, "the engine reports the provider's pin")
        let maximized = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(maximized[1] == area.insetBy(10), "a pinned window's screen box is the provider's frame of the tiling area")
        check(maximized[2] == slot2, "neighbour slots keep their layout under a pinned window")

        engine.setLayoutPinFill(.off, monitor: monitor.id, workspaceIndex: 0)
        check(pins.fills == [.off] && pins.pin == nil, "a fill action reaches the provider")
        check(engine.layoutPin(monitor: monitor.id, workspaceIndex: 0) == nil, "a released pin is gone")

        pins.pin = LayoutPin(window: 3, solitary: false, releasedByPan: false)
        let paged = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(paged[3] == area.insetBy(10), "pinning an off-page window covers the visible area")

        Model.remove(&workspace.state, 3, policy: fixture.policy)
        engine.releaseStaleLayoutPins(in: (monitor, workspace))
        check(
            engine.layoutPin(monitor: monitor.id, workspaceIndex: 0) == nil && pins.pin == nil,
            "a pinned window removed from the columns releases the pin"
        )
        _ = provider
    }

    /// The focus a non-solitary pin locks: the window behind it cannot take the focus.
    mutating func layoutPinFocusLock() {
        let fixture = pinFixture()
        let engine = fixture.engine, workspace = fixture.workspace
        let pins = StaticLayoutPins()
        engine.pins.add(pins)
        pins.pin = LayoutPin(window: 1, solitary: false, releasedByPan: false)

        engine.focus(direction: .right)
        check(engine.focusedWindowID == 1, "focus stays on the pinned window")

        engine.focusedWindowID = 2
        engine.focus(direction: .right)
        check(engine.focusedWindowID == 1, "drifted focus locks back onto the pinned window")

        engine.focusWindow(2)
        check(engine.focusedWindowID == 1, "focusWindow redirects behind-targets to the pinned window")

        let before = workspace.state.columns
        engine.moveWindow(direction: .right)
        check(workspace.state.columns == before, "moving the pinned window is a no-op")

        check(
            engine.focusWindow(at: Point(x: 500, y: 400)) == nil,
            "follow-mouse does not change focus while a window is pinned"
        )
        pins.pin = nil
    }

    mutating func layoutPinOverviewBoxes() {
        let fixture = pinFixture()
        let engine = fixture.engine, monitor = fixture.monitor, workspace = fixture.workspace
        let pins = StaticLayoutPins()
        pins.fillsArea = true
        engine.pins.add(pins)
        engine.pan(monitorID: monitor.id, direction: 1)
        let viewport = workspace.state.viewport
        pins.pin = LayoutPin(window: 3, solitary: false, releasedByPan: false)

        guard let snapshot = engine.overviewWorkspaces(monitorID: monitor.id),
            let card = snapshot.workspaces.first
        else {
            check(false, "pin overview fixture produces a card")
            return
        }
        check(card.pinned == 3, "overview card carries the pinned window id")
        let expected = Box(
            x: viewport,
            y: 0,
            width: engine.tilingArea(for: monitor).width,
            height: engine.tilingArea(for: monitor).height
        )
        check(card.tiledBoxes[3] == expected, "the pinned preview box is the visible page area")
    }
}

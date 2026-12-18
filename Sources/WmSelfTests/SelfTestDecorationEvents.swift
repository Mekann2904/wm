import Foundation
import WmCore
import WmKernel

extension SelfTest {
    /// The border ticker stops its display link at rest and relies on the
    /// decoration port to be told when anything it draws from has changed.
    mutating func decorationEventRules() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        let port = WindowDecorationObserver(engine: engine, platform: SelfTest.scriptedPlatform(of: engine))
        var events: [WindowDecorationEvent] = []
        port.observe { events.append($0) }
        func changed(_ event: WindowDecorationEvent) -> Bool {
            if case .changed = event { return true }
            return false
        }

        engine.notePointerEvent(Point(x: a.frame.x + 10, y: 10))
        check(events.count == 1 && changed(events[0]), "a pointer event reaches the port as a change")
        engine.notePointerEvent(Point(x: a.frame.x + 11, y: 10))
        check(events.count == 2, "every pointer event is announced")

        engine.focusedWindowID = WindowId(7)
        check(events.count == 3 && changed(events[2]), "a focus change is announced")
        engine.focusedWindowID = WindowId(7)
        check(events.count == 3, "the same focused window again announces nothing")
        engine.focusedWindowID = nil
        check(events.count == 4 && changed(events[3]), "losing the focus is announced")
        check(engine.decorationPorts.count == 1, "the port is registered once")
    }

    /// `decorationFacts` is asked at the ticker's rate for the focused and the hovered window.
    mutating func decorationFactsWalkThePlacementOnce() {
        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 102_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b])
        let tiled = Self.isolatedRecord(997_201, on: b, space: 0)
        let float = Self.isolatedRecord(997_202, on: b, space: 0, classification: .floatingTracked)
        let elsewhere = Self.isolatedRecord(997_203, on: a, space: 0)
        for record in [tiled, float, elsewhere] { engine.catalog.register(record) }
        engine.catalog.claimFloating(float.windowID, owner: "test")
        let workspace = engine.store.activeWorkspace(for: b.id)!
        workspace.state = WorkspaceState(columns: [[tiled.windowID]], focused: tiled.windowID)
        workspace.floating = [float.windowID: float.frame]
        engine.store.activeWorkspace(for: a.id)!.state =
            WorkspaceState(columns: [[elsewhere.windowID]], focused: elsewhere.windowID)
        engine.lastLayoutBoxes = [tiled.windowID: tiled.frame]
        engine.lastApplied = [tiled.windowID: tiled.frame, float.windowID: float.frame]
        #if DEBUG
        for record in [tiled, float, elsewhere] {
            engine.assignmentWalks = 0
            let facts = engine.decorationFacts(for: record.windowID)
            check(engine.assignmentWalks <= 1,
                  "the facts for a window walk the placement once, not five (walks \(engine.assignmentWalks))")
            check(facts.isManaged && facts.layoutBox == engine.lastLayoutBoxes[record.windowID]
                && facts.lastAppliedFrame == engine.lastApplied[record.windowID]
                && !facts.overviewOpen && !facts.slideInFlight,
                  "the facts read as before for \(record.windowID)")
        }
        engine.assignmentWalks = 0
        check(engine.decorationFacts(for: nil).isManaged == false && engine.assignmentWalks == 0,
              "no window asks for no walk (walks \(engine.assignmentWalks))")
        #endif
    }
}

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
}

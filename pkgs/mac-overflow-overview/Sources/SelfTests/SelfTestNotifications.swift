@testable import OverflowKit
import ApplicationServices
import Foundation

extension SelfTest {
    static func windowEventLabel(_ event: WindowEvent?) -> String {
        guard let event else { return "none" }
        switch event {
        case .created(let id, _): return "created \(id)"
        case .destroyed(let id): return "destroyed \(id)"
        case .focused(let id): return "focused \(id)"
        case .moved(let id): return "moved \(id)"
        case .resized(let id): return "resized \(id)"
        case .focusedAppChanged(let pid): return "focusedAppChanged \(pid)"
        case .minimized(let id): return "minimized \(id)"
        case .deminiaturized(let id): return "deminiaturized \(id)"
        case .titleChanged(let id): return "titleChanged \(id)"
        }
    }

    static func drainMainQueue(ticks: Int = 40) {
        for _ in 0 ..< ticks {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
    }

    mutating func windowNotificationMapping() {
        let id = WindowId(901)
        func event(_ name: String, echo: Bool = false) -> String {
            Self.windowEventLabel(
                WindowObserver.windowNotificationEvent(
                    notification: name,
                    id: id,
                    echo: { _ in echo }
                )
            )
        }
        check(
            Set(WindowObserver.windowNotificationNames) == [
                kAXUIElementDestroyedNotification as String,
                kAXMovedNotification as String,
                kAXResizedNotification as String,
                kAXWindowMiniaturizedNotification as String,
                kAXWindowDeminiaturizedNotification as String,
                kAXTitleChangedNotification as String,
                kAXWindowMovedNotification as String,
                kAXWindowResizedNotification as String,
            ],
            "the observer subscribes to the eight window notifications Apple sends"
        )
        check(
            event(kAXWindowMiniaturizedNotification as String) == "minimized 901",
            "a miniaturized notification emits the minimized event"
        )
        check(
            event(kAXWindowDeminiaturizedNotification as String) == "deminiaturized 901",
            "a deminiaturized notification emits the deminiaturized event"
        )
        check(
            event(kAXTitleChangedNotification as String) == "titleChanged 901",
            "a title changed notification emits the title changed event"
        )
        check(
            event(kAXMovedNotification as String) == "moved 901"
                && event(kAXWindowMovedNotification as String) == "moved 901",
            "both move names take the moved path"
        )
        check(
            event(kAXResizedNotification as String) == "resized 901"
                && event(kAXWindowResizedNotification as String) == "resized 901",
            "both resize names take the resized path"
        )
        check(
            event(kAXWindowMovedNotification as String, echo: true) == "none"
                && event(kAXWindowResizedNotification as String, echo: true) == "none"
                && event(kAXMovedNotification as String, echo: true) == "none"
                && event(kAXResizedNotification as String, echo: true) == "none",
            "a move or resize the WM wrote itself emits nothing"
        )
        check(
            event(kAXUIElementDestroyedNotification as String) == "none",
            "a destroyed notification is answered by the destroy probe, not by an emitted event"
        )
        check(
            event(kAXFocusedWindowChangedNotification as String) == "none"
                && event("AXSomethingElse") == "none",
            "a window observer ignores the names it does not own"
        )
    }

    mutating func titleChangeWithUnreadableElement() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.engineFixture(monitors: [monitor])
        let element = AXUIElementCreateApplication(993_001)
        let id = WindowId(993_901)
        let record = WindowRecord(
            windowID: id,
            pid: 993_001,
            element: element,
            appElement: element,
            ownerName: "Title fixture",
            title: "before",
            classification: .tiled,
            frame: Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 400)
        )
        engine.catalog.register(record)
        engine.pendingPanelDecision.insert(id)
        engine.handle(.titleChanged(id))
        engine.handle(.titleChanged(WindowId(993_902)))
        AXKernel.lane(for: record.pid).sync {}
        Self.drainMainQueue()
        check(
            engine.catalog.records[id]?.title == "before",
            "an unreadable title leaves the record's title unchanged"
        )
        check(
            engine.titleReadsInFlight.isEmpty && engine.titleChangePending.isEmpty,
            "an unreadable title leaves no title read in flight"
        )
        check(
            engine.pendingPanelDecision.contains(id),
            "a title change does not resolve the pending panel decision, which would adopt and write frames"
        )
        check(
            engine.catalog.records[WindowId(993_902)] == nil,
            "a title change for an unregistered window changes nothing"
        )
    }

    mutating func titleBurstCoalescesToOneReadPerLanding() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.engineFixture(monitors: [monitor])
        let element = AXUIElementCreateApplication(993_001)
        let id = WindowId(993_921)
        let record = WindowRecord(
            windowID: id,
            pid: 993_001,
            element: element,
            appElement: element,
            ownerName: "Title burst fixture",
            title: "before",
            classification: .tiled,
            frame: Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 400)
        )
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: monitor.id)!.state.columns = [[id]]
        engine.pendingPanelDecision.insert(id)
        let reads = SelfTestTitleReads()
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        engine.readTitle = { _, attribute in
            let landing = reads.landing()
            if landing == 1 {
                started.signal()
                release.wait()
            }
            return "\(attribute) after \(landing)"
        }
        engine.handle(.titleChanged(id))
        check(
            started.wait(timeout: .now() + 2) == .success,
            "the first title change reads the title on the app lane"
        )
        for _ in 0 ..< 5 {
            engine.handle(.titleChanged(id))
        }
        check(
            reads.value == 1,
            "a burst of title changes while one read is in flight starts no second read"
        )
        release.signal()
        Self.drainMainQueue()
        check(
            reads.value == 2,
            "the burst costs exactly one trailing read after the in-flight one lands"
        )
        check(
            engine.catalog.records[id]?.title == "AXTitle after 2",
            "the trailing read lands the title the window now has"
        )
        check(
            engine.titleReadsInFlight.isEmpty && engine.titleChangePending.isEmpty,
            "the trailing read leaves neither a read in flight nor a change pending"
        )
        check(
            engine.capture.wanted.isEmpty,
            "a title change requests no thumbnail recapture"
        )
        check(
            engine.pendingPanelDecision.contains(id),
            "a title change does not resolve the pending panel decision, which would adopt and write frames"
        )
    }
}

final class SelfTestTitleReads {
    private let lock = NSLock()
    private var calls = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    func landing() -> Int {
        lock.lock()
        defer { lock.unlock() }
        calls += 1
        return calls
    }
}

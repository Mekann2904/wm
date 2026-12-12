@testable import WmCore
import ApplicationServices
import Foundation
@testable import WmKernel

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
        case .mainChanged(let id): return "mainChanged \(id)"
        case .appActivated(let pid): return "appActivated \(pid)"
        case .appDeactivated(let pid): return "appDeactivated \(pid)"
        case .appHidden(let pid): return "appHidden \(pid)"
        case .appShown(let pid): return "appShown \(pid)"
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
        engine.deferred.regionHolds.insert(id)
        engine.handle(.titleChanged(id))
        engine.handle(.titleChanged(WindowId(993_902)))
        AXKernel.lane(for: record.pid).sync {}
        Self.drainMainQueue()
        check(
            engine.catalog.records[id]?.title == "before",
            "an unreadable title leaves the record's title unchanged"
        )
        check(
            engine.titleReads.isEmpty,
            "an unreadable title leaves no title read outstanding"
        )
        check(
            engine.regionHolds(id),
            "a title change does not resolve the pending panel decision, which would adopt and write frames"
        )
        check(
            engine.catalog.records[WindowId(993_902)] == nil,
            "a title change for an unregistered window changes nothing"
        )
    }

    /// A title read begun at intake belongs to the record it read: when the id names another
    /// record by the time it lands, the title is dropped and the owner's wait goes on.
    mutating func intakeTitleReadBelongsToItsRecord() {
        for replaced in [true, false] {
            let monitor = Self.isolatedDisplay(901, x: 100_000)
            let engine = Self.engineFixture(monitors: [monitor])
        _ = Self.claimScriptedRegion(engine, monitor: monitor.id, width: 250, open: false)
        Self.scriptedRegion(of: engine).waitsForTitles = true
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [monitor.id: 7]
            let element = AXUIElementCreateApplication(993_001)
            let id = WindowId(replaced ? 993_941 : 993_942)
            let frame = Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 400)
            engine.windowCreated(id, draft: NewWindowDraft(
                windowID: id, pid: 993_001, element: element, appElement: element,
                ownerName: "Title fixture", title: nil, classification: .tiled, frame: frame
            ))
            check(engine.regionHolds(id), "fixture: a window without a title waits for one")
            var successor: WindowRecord?
            if replaced {
                let fresh = WindowRecord(
                    windowID: id, pid: 993_001, element: element, appElement: element,
                    ownerName: "Title fixture", title: "fresh", classification: .tiled, frame: frame
                )
                engine.catalog.forget(id)
                engine.catalog.register(fresh)
                successor = fresh
            }
            AXKernel.lane(for: 993_001).sync {}
            Self.drainMainQueue()
            if let successor {
                check(engine.catalog.records[id] === successor && successor.title == "fresh",
                      "the title a read landed for a replaced record is dropped")
                check(engine.regionHolds(id),
                      "a stale read does not end the wait of the record that took the id")
            } else {
                check(engine.catalog.records[id]?.title == "" && !engine.regionHolds(id),
                      "the read lands on the record it read and ends the wait")
            }
        }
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
        engine.deferred.regionHolds.insert(id)
        let reads = SelfTestCounter()
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        engine.readTitle = { _, attribute in
            let landing = reads.next()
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
        // The app lane lands a read on the main queue from another thread, so a block enqueued
        // now may run first: wait for the last landing itself, within a bound.
        Self.pumpRunLoop(until: { engine.titleReads.isEmpty })
        check(
            reads.value == 2,
            "the burst costs exactly one trailing read after the in-flight one lands"
        )
        check(
            engine.catalog.records[id]?.title == "AXTitle after 2",
            "the trailing read lands the title the window now has"
        )
        check(
            engine.titleReads.isEmpty,
            "the trailing read leaves no title read outstanding"
        )
        check(
            engine.capture.wanted.isEmpty,
            "a title change requests no thumbnail recapture"
        )
        check(
            engine.regionHolds(id),
            "a title change does not resolve the pending panel decision, which would adopt and write frames"
        )
    }

    mutating func appNotificationMapping() {
        let id = WindowId(902)
        func event(_ name: String, window: WindowId? = nil, pid: pid_t = 7) -> String {
            Self.windowEventLabel(
                WindowObserver.appNotificationEvent(
                    notification: name,
                    windowID: { window },
                    pid: pid
                )
            )
        }
        check(
            Set(WindowObserver.appNotificationNames) == [
                kAXWindowCreatedNotification as String,
                kAXFocusedWindowChangedNotification as String,
                kAXMainWindowChangedNotification as String,
                kAXApplicationActivatedNotification as String,
                kAXApplicationDeactivatedNotification as String,
                kAXApplicationHiddenNotification as String,
                kAXApplicationShownNotification as String,
                kAXSheetCreatedNotification as String,
                kAXDrawerCreatedNotification as String,
            ],
            "the observer subscribes to the nine application notifications Apple sends"
        )
        check(
            event(kAXWindowCreatedNotification as String) == "none"
                && event(kAXSheetCreatedNotification as String) == "none"
                && event(kAXDrawerCreatedNotification as String) == "none",
            "a created window, sheet or drawer is answered by the creation path, not by an emitted event"
        )
        check(
            event(kAXFocusedWindowChangedNotification as String, window: id) == "focused 902",
            "a focused window change names the focused window"
        )
        check(
            event(kAXFocusedWindowChangedNotification as String) == "none",
            "a focused window change without a window emits nothing"
        )
        check(
            event(kAXMainWindowChangedNotification as String, window: id) == "mainChanged 902",
            "a main window change names the new main window"
        )
        check(
            event(kAXMainWindowChangedNotification as String) == "none",
            "a main window change without a window emits nothing"
        )
        check(
            event(kAXApplicationActivatedNotification as String, pid: 42) == "appActivated 42"
                && event(kAXApplicationDeactivatedNotification as String, pid: 42) == "appDeactivated 42"
                && event(kAXApplicationHiddenNotification as String, pid: 42) == "appHidden 42"
                && event(kAXApplicationShownNotification as String, pid: 42) == "appShown 42",
            "an application notification names the pid the element reports"
        )
        check(
            event("AXSomethingElse", window: id) == "none",
            "an application observer ignores the names it does not own"
        )
    }

    mutating func appRegistrationTable() {
        let all = Set(WindowObserver.appNotificationNames)
        check(
            WindowObserver.missingAppNotifications(registered: []) == WindowObserver.appNotificationNames,
            "a pid with nothing registered attempts every application name in table order"
        )
        let partial: Set<String> = [
            kAXWindowCreatedNotification as String,
            kAXApplicationHiddenNotification as String,
        ]
        let missing = WindowObserver.missingAppNotifications(registered: partial)
        check(
            Set(missing) == all.subtracting(partial) && missing.count == 7,
            "a pid that registered two names attempts only the seven still missing"
        )
        check(
            WindowObserver.missingAppNotifications(registered: all).isEmpty,
            "a pid that registered every name attempts none"
        )
    }
    static func sessionEventLabel(_ event: SessionEvent) -> String {
        switch event {
        case .willSleep: return "willSleep"
        case .didWake: return "didWake"
        case .screensDidSleep: return "screensDidSleep"
        case .screensDidWake: return "screensDidWake"
        case .willPowerOff: return "willPowerOff"
        case .sessionDidBecomeActive: return "sessionDidBecomeActive"
        case .sessionDidResignActive: return "sessionDidResignActive"
        }
    }

    mutating func sessionScanGate() {
        check(
            Engine.shouldScan(runsScan: true, sessionSuspended: false),
            "a scan the ladder asked for runs while the session is live"
        )
        check(
            !Engine.shouldScan(runsScan: false, sessionSuspended: false),
            "a scan the ladder skipped stays skipped while the session is live"
        )
        check(
            !Engine.shouldScan(runsScan: true, sessionSuspended: true)
                && !Engine.shouldScan(runsScan: false, sessionSuspended: true),
            "a suspended session runs no scan whatever the ladder asked for"
        )
    }

    mutating func sessionEventsSuspendAndResume() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.engineFixture(monitors: [monitor])
        for event in [SessionEvent.screensDidSleep, .sessionDidResignActive] {
            engine.sessionSuspended = false
            engine.handle(event)
            check(
                engine.sessionSuspended,
                "\(Self.sessionEventLabel(event)) suspends the scans"
            )
        }
        for event in [SessionEvent.didWake, .screensDidWake, .sessionDidBecomeActive] {
            engine.sessionSuspended = true
            engine.handle(event)
            check(
                !engine.sessionSuspended,
                "\(Self.sessionEventLabel(event)) resumes the scans"
            )
        }
        for event in [SessionEvent.willSleep, .willPowerOff] {
            let sleeps = DispatchSemaphore(value: 0)
            engine.sessionSuspended = true
            engine.stateWriter = StateWriter { _ in
                sleeps.signal()
                return true
            }
            engine.handle(event)
            check(
                sleeps.wait(timeout: .now() + 2) == .success && engine.sessionSuspended,
                "\(Self.sessionEventLabel(event)) persists the state and keeps the scans suspended"
            )
        }
    }

    mutating func suspendedTickReadsNoWindowList() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let scans = SelfTestCounter()
        let engine = Self.engineFixture(monitors: [monitor], windowList: { known in
            _ = scans.next()
            return Self.fixtureWindowList(known)
        })
        engine.handle(.screensDidSleep)
        engine.reconcileScanTick()
        WindowCatalog.scanQueue.sync {}
        Self.drainMainQueue()
        check(
            scans.value == 0,
            "a suspended engine's scan tick reads no window list"
        )
        engine.handle(.screensDidWake)
        WindowCatalog.scanQueue.sync {}
        Self.drainMainQueue()
        check(
            scans.value == 1,
            "a wake reconciles against a fresh window list"
        )
    }
}

final class SelfTestCounter {
    private let lock = NSLock()
    private var calls = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }

    @discardableResult func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        calls += 1
        return calls
    }
}

extension SelfTest {
    mutating func createdNonWindowIsUnmanaged() {
        check(WindowCatalog.isNonWindowRole(kAXSheetRole as String), "a sheet role is not a window role")
        check(WindowCatalog.isNonWindowRole(kAXDrawerRole as String), "a drawer role is not a window role")
        check(WindowCatalog.isNonWindowRole(kAXUnknownRole as String), "an unknown role is not a window role")
        check(!WindowCatalog.isNonWindowRole(kAXWindowRole as String), "the window role is a window role")
        check(!WindowCatalog.isNonWindowRole(""), "a role that could not be read is not judged yet")
    }
}

extension SelfTest {
    mutating func minimizeBurstScansTwice() {
        let monitor = Self.isolatedDisplay(902, x: 100_000)
        let scans = SelfTestCounter()
        let engine = Self.engineFixture(monitors: [monitor], windowList: { known in
            _ = scans.next()
            return Self.fixtureWindowList(known)
        })
        engine.handle(.minimized(WindowId(1)))
        WindowCatalog.scanQueue.sync {}
        Self.drainMainQueue()
        check(scans.value == 1, "one minimize reads the window list once")
        for id in 2 ... 9 {
            engine.handle(.minimized(WindowId(id)))
        }
        WindowCatalog.scanQueue.sync {}
        Self.drainMainQueue()
        check(
            scans.value == 3,
            "eight minimize events during one scan add one follow-up scan, not eight"
        )
    }

    mutating func discardedReconcileScanStillFollowsUp() {
        let monitor = Self.isolatedDisplay(903, x: 100_000)
        let scans = SelfTestCounter()
        let engine = Self.engineFixture(monitors: [monitor], windowList: { known in
            _ = scans.next()
            return Self.fixtureWindowList(known)
        })
        engine.handle(.deminiaturized(WindowId(1)))
        engine.catalog.refreshAsync { _ in }
        WindowCatalog.scanQueue.sync {}
        Self.drainMainQueue()
        check(
            scans.value == 3,
            "a reconcile whose scan a newer scan discards scans again instead of stopping"
        )
        engine.handle(.deminiaturized(WindowId(2)))
        WindowCatalog.scanQueue.sync {}
        Self.drainMainQueue()
        check(scans.value == 4, "the engine still reconciles after a discarded scan")
    }
}

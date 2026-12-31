import ApplicationServices
import Foundation
import WmCore
import WmDarwin
import WmKernel

extension SelfTest {
    static func eventLabel(_ event: PlatformEvent?) -> String {
        guard let event else { return "none" }
        switch event {
        case .created(let id, _): return "created \(id)"
        case .windowGone(let id): return "windowGone \(id)"
        case .windowGoneVerified(let id, _): return "windowGone \(id)"
        case .focused(let id, _): return "focused \(id)"
        case .moved(let id): return "moved \(id)"
        case .resized(let id): return "resized \(id)"
        case .focusedAppChanged(let pid): return "focusedAppChanged \(pid)"
        case .minimized(let id): return "minimized \(id)"
        case .deminiaturized(let id): return "deminiaturized \(id)"
        case .titleChanged(let id): return "titleChanged \(id)"
        case .mainChanged(let id, _): return "mainChanged \(id)"
        case .appActivated(let pid): return "appActivated \(pid)"
        case .appDeactivated(let pid): return "appDeactivated \(pid)"
        case .appHidden(let pid): return "appHidden \(pid)"
        case .appShown(let pid): return "appShown \(pid)"
        case .applicationLaunched(let pid): return "applicationLaunched \(pid)"
        case .applicationTerminated(let pid): return "applicationTerminated \(pid)"
        case .willSleep: return "willSleep"
        case .didWake: return "didWake"
        case .screensDidSleep: return "screensDidSleep"
        case .screensDidWake: return "screensDidWake"
        case .willPowerOff: return "willPowerOff"
        case .sessionDidBecomeActive: return "sessionDidBecomeActive"
        case .sessionDidResignActive: return "sessionDidResignActive"
        case .activeSpaceDidChange: return "activeSpaceDidChange"
        case .screensDidChange: return "screensDidChange"
        }
    }

    mutating func observersOfApplicationsNoLongerRunningAreForgotten() {
        let mine = getpid()
        check(
            WindowObserver.deadObservedApplications(observed: [1, 2, mine, 400_001], running: [2, mine, 3]) == [1, 400_001],
            "an observed application that is no longer running is forgotten, a running or the daemon's own is kept"
        )
        check(
            WindowObserver.deadObservedApplications(observed: [1, 2, mine, 400_001], isAlive: { $0 == 2 }) == [1, 400_001],
            "liveness-based dead-application pruning skips our own pid and flags only dead observed pids"
        )
        check(
            WindowObserver.isProcessAlive(mine) && !WindowObserver.isProcessAlive(-1),
            "isProcessAlive reports the current process alive and invalid pids dead"
        )
    }

    mutating func windowNotificationMapping() {
        let id = WindowId(901)
        func event(_ name: String, echo: Bool = false) -> String {
            Self.eventLabel(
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
        let id = WindowId(993_901)
        let record = WindowRecord(
            windowID: id,
            pid: 993_001,
            ownerName: "Title fixture",
            title: "before",
            classification: .tiled,
            frame: Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 400)
        )
        engine.catalog.register(record)
        engine.deferred.regionHolds.insert(id)
        engine.tell(.titleChanged(id))
        engine.tell(.titleChanged(WindowId(993_902)))
        ApplicationLane.of(pid: record.pid).sync {}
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
            let id = WindowId(replaced ? 993_941 : 993_942)
            let frame = Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 400)
            engine.windowCreated(id, draft: NewWindowDraft(
                windowID: id, pid: 993_001,
                ownerName: "Title fixture", title: nil, classification: .tiled, frame: frame
            ))
            check(engine.regionHolds(id), "fixture: a window without a title waits for one")
            var successor: WindowRecord?
            if replaced {
                let fresh = WindowRecord(
                    windowID: id, pid: 993_001,
                    ownerName: "Title fixture", title: "fresh", classification: .tiled, frame: frame
                )
                engine.catalog.forget(id)
                engine.catalog.register(fresh)
                successor = fresh
            }
            ApplicationLane.of(pid: 993_001).sync {}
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

    /// A number the catalog drops without a successor must not leave its title read pending, and a
    /// window another application opens under a stale record's number must not adopt that record.
    mutating func replacedRecordsDoNotBlockLaterWindows() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.engineFixture(monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let id = WindowId(993_948)
        engine.catalog.register(Self.isolatedRecord(id, on: monitor, space: 7, pid: 993_010))
        var reads = 0
        Self.scriptedPlatform(of: engine).title = { _ in reads += 1; return "read" }
        engine.tell(.titleChanged(id))
        engine.catalog.forget(id)
        ApplicationLane.of(pid: 993_010).sync {}
        Self.drainMainQueue()
        check(engine.titleReads[id] == nil, "a title read whose record left ends with it")
        let successor = Self.isolatedRecord(id, on: monitor, space: 7, pid: 993_010)
        engine.catalog.register(successor)
        engine.tell(.titleChanged(id))
        ApplicationLane.of(pid: 993_010).sync {}
        Self.drainMainQueue()
        check(successor.title == "read" && engine.titleReads[id] == nil,
              "the next window of that number reads its own title")

        let reused = WindowId(993_949)
        let stale = Self.isolatedRecord(reused, on: monitor, space: 7, pid: 993_020)
        stale.offScreen = false
        engine.catalog.register(stale)
        engine.windowCreated(reused, draft: NewWindowDraft(
            windowID: reused, pid: 993_021, ownerName: "New owner", title: "", classification: .tiled,
            frame: Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 400)))
        check(engine.catalog.records[reused]?.pid == 993_021,
              "a window another application opens under a stale number replaces that record")
    }

    mutating func frameNotificationsDoNotBlockInput() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.engineFixture(monitors: [monitor])
        let id = WindowId(993_922)
        let record = Self.isolatedRecord(id, on: monitor, space: 7)
        engine.activeSpaceID = 7
        engine.catalog.register(record)
        let original = record.frame
        let pid = record.pid
        let reads = SelfTestCounter()
        let onMain = SelfTestCounter()
        let other = Self.isolatedRecord(id + 1, on: monitor, space: 7)
        engine.catalog.register(other)
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        Self.scriptedPlatform(of: engine).info = { window in
            let n = window == id ? reads.next() : 10
            if Thread.isMainThread { onMain.next() }
            if n == 1 {
                started.signal()
                if !Thread.isMainThread { release.wait() }
            }
            var bounds = original
            bounds.x += Double(n)
            return CGWindowSnapshot(id: window, pid: pid, layer: 0, ownerName: nil, bounds: bounds, onScreen: true)
        }
        engine.tell(.moved(id))
        check(started.wait(timeout: .now() + 2) == .success && onMain.value == 0,
              "a move reads the window server off the input thread (main reads: \(onMain.value))")
        for _ in 0..<8 { engine.tell(.resized(id)) }
        check(reads.value == 1 && record.frame == original,
              "input keeps flowing while one frame read is blocked (reads: \(reads.value))")
        engine.tell(.moved(other.windowID))
        Self.pumpRunLoop(until: { other.frame.x == original.x + 10 })
        check(other.frame.x == original.x + 10, "a blocked window does not stall another window's frame")
        release.signal()
        Self.pumpRunLoop(until: { record.frame.x != original.x })
        check(reads.value == 2 && record.frame.x == original.x + 2,
              "a burst lands only the latest frame with one trailing read (reads: \(reads.value))")

        engine.tell(.moved(id))
        record.frameObservedAt += 1
        Self.pumpRunLoop(until: { record.frame.x == original.x + 4 })
        check(reads.value == 4 && record.frame.x == original.x + 4,
              "a scan overtaking the pending read forces a fresh observation")

        let settled = record.frame
        engine.tell(.moved(id))
        engine.changes.cancelContext(on: monitor.id, windowIDs: [id])
        let next = Self.isolatedRecord(id + 2, on: monitor, space: 7)
        engine.catalog.register(next)
        engine.tell(.moved(next.windowID))
        Self.pumpRunLoop(until: { next.frame != original })
        check(next.frame != original && record.frame == settled,
              "a frame read cannot land after its display context closes")
    }

    mutating func titleBurstCoalescesToOneReadPerLanding() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.engineFixture(monitors: [monitor])
        let id = WindowId(993_921)
        let record = WindowRecord(
            windowID: id,
            pid: 993_001,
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
        SelfTest.scriptedPlatform(of: engine).title = { _ in
            let landing = reads.next()
            if landing == 1 {
                started.signal()
                release.wait()
            }
            return "AXTitle after \(landing)"
        }
        engine.tell(.titleChanged(id))
        check(
            started.wait(timeout: .now() + 2) == .success,
            "the first title change reads the title on the app lane"
        )
        for _ in 0 ..< 5 {
            engine.tell(.titleChanged(id))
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
            engine.captureWanted.isEmpty && Self.scriptedPictures(of: engine).wants == 0,
            "a title change with the overview closed asks the pictures nothing"
        )
        check(
            engine.regionHolds(id),
            "a title change does not resolve the pending panel decision, which would adopt and write frames"
        )
    }

    /// The application says which of its windows is focused. The engine asks it through the platform
    /// and adopts the window it names while the application is the frontmost one.
    mutating func frontmostApplicationNamesItsFocusedWindow() {
        let a = MonitorInfo(id: 976, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                            frame: Box(x: 0, y: 0, width: 1000, height: 800))
        let engine = Self.isolatedEngine(config: Config(), monitors: [a])
        engine.activeSpaceID = 1
        engine.spaceOfDisplay = [a.id: 1]
        engine.stateWriter = StateWriter { _ in true }
        engine.catalog.register(Self.isolatedRecord(55, on: a, space: 1, pid: 996_001))
        engine.store.activeWorkspace(for: a.id)!.state.columns = [[55]]
        let seen: Set<WindowId> = [55]
        let platform = SelfTest.scriptedPlatform(of: engine)
        platform.readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: seen, frameUpdates: [:],
                 discovered: [], observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: seen)
        }
        func land() {
            platform.lane.sync {}
            Self.drainMainQueue()
        }
        engine.fullReconcile()
        engine.relayout(monitor: a, animated: false)

        platform.frontmost = { 996_001 }
        platform.focusedWindow = { $0.windowID == 55 ? 55 : nil }
        engine.fullReconcile()
        land()
        check(engine.focusedWindowID == 55, "reconcile adopts the window the frontmost application names")

        engine.focusedWindowID = nil
        platform.focusedWindow = { _ in nil }
        engine.fullReconcile()
        land()
        check(engine.focusedWindowID == nil, "an application that names no window moves no focus")
        platform.focusedWindow = { _ in 56 }
        engine.fullReconcile()
        land()
        check(engine.focusedWindowID == nil, "a window the engine does not hold is not adopted")

        engine.focusedWindowID = 55
        platform.focusedWindow = { _ in 56 }
        engine.tell(.appActivated(996_001))
        land()
        check(engine.focusedWindowID == 55 && engine.catalog.records[56] == nil,
              "an application that names a window the engine does not hold leaves the focus model alone")

        platform.focusedWindow = { _ in 55 }
        engine.tell(.appActivated(996_001))
        land()
        check(engine.focusedWindowID == 55, "an application that comes forward hands focus to the window it names")

        engine.focusedWindowID = nil
        platform.focusedWindow = { _ in
            platform.frontmost = { 996_002 }
            return 55
        }
        engine.tell(.appActivated(996_001))
        land()
        check(engine.focusedWindowID == nil, "an answer that lands after another application came forward is dropped")

        let created = WindowId(56)
        platform.frontmost = { 996_001 }
        platform.focusedWindow = { $0.windowID == created ? created : nil }
        engine.windowCreated(created, draft: NewWindowDraft(
            windowID: created, pid: 996_001,
            ownerName: "Focus fixture", title: "titled", classification: .tiled,
            frame: Box(x: a.frame.x + 100, y: 100, width: 400, height: 400)))
        land()
        check(engine.focusedWindowID == created,
              "a window created while its application is frontmost is adopted as the focused one")
    }

    mutating func appNotificationMapping() {
        let id = WindowId(902)
        func event(_ name: String, window: WindowId? = nil, pid: pid_t = 7) -> String {
            Self.eventLabel(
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
        for event in [PlatformEvent.screensDidSleep, .sessionDidResignActive] {
            engine.sessionSuspended = false
            engine.tell(event)
            check(
                engine.sessionSuspended,
                "\(Self.eventLabel(event)) suspends the scans"
            )
        }
        for event in [PlatformEvent.didWake, .screensDidWake, .sessionDidBecomeActive] {
            engine.sessionSuspended = true
            engine.tell(event)
            check(
                !engine.sessionSuspended,
                "\(Self.eventLabel(event)) resumes the scans"
            )
        }
        for event in [PlatformEvent.willSleep, .willPowerOff] {
            let sleeps = DispatchSemaphore(value: 0)
            engine.sessionSuspended = true
            engine.stateWriter = StateWriter { _ in
                sleeps.signal()
                return true
            }
            engine.tell(event)
            check(
                sleeps.wait(timeout: .now() + 2) == .success && engine.sessionSuspended,
                "\(Self.eventLabel(event)) persists the state and keeps the scans suspended"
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
        engine.tell(.screensDidSleep)
        engine.reconcileScanTick()
        WindowScan.scanQueue.sync {}
        Self.drainMainQueue()
        check(
            scans.value == 0,
            "a suspended engine's scan tick reads no window list"
        )
        engine.tell(.screensDidWake)
        WindowScan.scanQueue.sync {}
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
        check(WindowClassification.isNonWindowRole(kAXSheetRole as String), "a sheet role is not a window role")
        check(WindowClassification.isNonWindowRole(kAXDrawerRole as String), "a drawer role is not a window role")
        check(WindowClassification.isNonWindowRole(kAXUnknownRole as String), "an unknown role is not a window role")
        check(!WindowClassification.isNonWindowRole(kAXWindowRole as String), "the window role is a window role")
        check(!WindowClassification.isNonWindowRole(""), "a role that could not be read is not judged yet")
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
        engine.tell(.minimized(WindowId(1)))
        WindowScan.scanQueue.sync {}
        Self.drainMainQueue()
        check(scans.value == 1, "one minimize reads the window list once")
        for id in 2 ... 9 {
            engine.tell(.minimized(WindowId(id)))
        }
        WindowScan.scanQueue.sync {}
        Self.drainMainQueue()
        // The follow-up scan is queued on the main queue as the second one lands; wait for it to run.
        WindowScan.scanQueue.sync {}
        check(
            scans.value == 3,
            "eight minimize events during one scan add one follow-up scan, not eight (scans \(scans.value))"
        )
    }

    /// A scan that waited behind another was superseded meanwhile: it does not run. Its
    /// window-list copy and probes were the whole of a scan, spent on a result dropped at the end.
    mutating func aSupersededScanQueuedBehindAnotherDoesNotRun() {
        let monitor = Self.isolatedDisplay(903, x: 100_000)
        let scans = SelfTestCounter()
        let engine = Self.engineFixture(monitors: [monitor], windowList: { known in
            _ = scans.next()
            return Self.fixtureWindowList(known)
        })
        var applied: [Bool] = []
        // The queue is held while the three are queued, so none starts before the last is asked.
        let held = DispatchSemaphore(value: 0)
        WindowScan.scanQueue.async { held.wait() }
        engine.catalog.refreshAsync { applied.append($0) }
        engine.catalog.refreshAsync { applied.append($0) }
        engine.catalog.refreshAsync { applied.append($0) }
        held.signal()
        WindowScan.scanQueue.sync {}
        Self.drainMainQueue()
        check(scans.value == 1, "of three scans queued at once the first two are superseded and only the last runs (scans \(scans.value))")
        check(applied == [false, false, true],
              "each scan still answers, the superseded two as not applied (\(applied))")
    }

    mutating func scanReplyRespectsWindowLifetimes() {
        let monitor = Self.isolatedDisplay(903, x: 100_000)
        let platform = ScriptedPlatform()
        let catalog = WindowCatalog(platform: platform)
        let old = Self.isolatedRecord(903_101, on: monitor, space: 1, createdAt: 10)
        let stable = Self.isolatedRecord(903_102, on: monitor, space: 1, createdAt: 10)
        for record in [old, stable] {
            record.offScreen = false
            catalog.register(record)
        }
        platform.readScan = { known, _ in
            .init(knownAtScanStart: known, seen: known, frameUpdates: [:], discovered: [],
                  observedAt: CFAbsoluteTimeGetCurrent(), offScreen: known, listed: known)
        }
        catalog.refreshAsync { _ in }
        WindowScan.scanQueue.sync {}
        catalog.forget(old.windowID)
        let replacement = Self.isolatedRecord(old.windowID, on: monitor, space: 1)
        replacement.offScreen = false
        catalog.register(replacement)
        Self.drainMainQueue()
        check(!replacement.offScreen, "a late scan cannot minimize a replacement with the same window ID")
        check(stable.offScreen, "the same scan still applies to a window that did not change owners")
        catalog.refresh()
        check(replacement.offScreen, "the replacement accepts its own scan")

        let transient = Self.isolatedRecord(903_103, on: monitor, space: 1)
        let other = Self.isolatedRecord(903_104, on: monitor, space: 1)
        let id = transient.windowID
        platform.readScan = { known, _ in
            let listed = known.union([id, other.windowID])
            return .init(knownAtScanStart: known, seen: listed, frameUpdates: [:],
                         discovered: [transient, other], observedAt: CFAbsoluteTimeGetCurrent(),
                         offScreen: [], listed: listed)
        }
        catalog.refreshAsync { _ in }
        WindowScan.scanQueue.sync {}
        catalog.register(transient)
        catalog.forget(id)
        Self.drainMainQueue()
        check(catalog.records[id] == nil && catalog.windowServerIDs?.contains(id) == false,
              "a queued discovery cannot resurrect a window registered and forgotten during the scan")
        check(catalog.records[other.windowID] === other, "unrelated discoveries still apply")
        catalog.refresh()
        check(catalog.records[id] === transient, "a fresh scan can discover a reused ID")
    }

    mutating func discardedReconcileScanStillFollowsUp() {
        let monitor = Self.isolatedDisplay(903, x: 100_000)
        let scans = SelfTestCounter()
        let engine = Self.engineFixture(monitors: [monitor], windowList: { known in
            _ = scans.next()
            return Self.fixtureWindowList(known)
        })
        // The queue is held while both are queued, so the reconcile's scan cannot start before
        // the newer one is asked for.
        let held = DispatchSemaphore(value: 0)
        WindowScan.scanQueue.async { held.wait() }
        engine.tell(.deminiaturized(WindowId(1)))
        engine.catalog.refreshAsync { _ in }
        held.signal()
        WindowScan.scanQueue.sync {}
        Self.drainMainQueue()
        // The reconcile's scan was superseded before it ran and did not: the newer scan and the
        // reconcile's follow-up are the two that did.
        WindowScan.scanQueue.sync {}
        check(
            scans.value == 2,
            "a reconcile whose scan a newer scan discards scans again instead of stopping (scans \(scans.value))"
        )
        Self.drainMainQueue()
        engine.tell(.deminiaturized(WindowId(2)))
        WindowScan.scanQueue.sync {}
        Self.drainMainQueue()
        check(scans.value == 3, "the engine still reconciles after a discarded scan (scans \(scans.value))")
    }

    mutating func aWindowTheFrontmostApplicationOpensTakesTheFocusFromTheWindowFocusedBefore() {
        let a = Self.isolatedDisplay(977, x: 977_000)
        let engine = Self.engineFixture(monitors: [a])
        let first = Self.isolatedRecord(977_001, on: a, space: 0)
        first.offScreen = false
        engine.catalog.register(first)
        let workspace = engine.store.activeWorkspace(for: a.id)!
        workspace.state = WorkspaceState(columns: [[first.windowID]], focused: first.windowID)
        engine.focusedWindowID = first.windowID
        let platform = SelfTest.scriptedPlatform(of: engine)
        platform.frontmost = { first.pid }
        let created = WindowId(977_002)
        platform.focusedWindow = { $0.windowID == created ? created : nil }
        Self.open(created, from: first, at: Box(x: a.frame.x + 100, y: 100, width: 400, height: 300), in: engine)
        platform.lane.sync {}
        Self.drainMainQueue()
        check(engine.focusedWindowID == created && workspace.state.focused == created,
              "a window the frontmost application reports as its focused one takes the model's focus from the window focused before (focus \(String(describing: engine.focusedWindowID)), before \(first.windowID), opened \(created))")
        engine.focusController.cancelPendingFocus()
    }
}

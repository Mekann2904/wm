import Foundation
import WmCore
import WmKernel

private final class RecordedInbox: KernelInbox {
    var events: [PlatformEvent] = []
    var arrivedOnMain: [Bool] = []
    var echoAnswer = false

    func tell(_ event: PlatformEvent) {
        events.append(event)
        arrivedOnMain.append(Thread.isMainThread)
    }

    func isWriteEcho(_ id: WindowId) -> Bool {
        echoAnswer
    }
}

extension SelfTest {
    mutating func inboxWiringAndObservationLifecycle() {
        let monitor = Self.isolatedDisplay(911, x: 100_000)
        var config = Config()
        config.animationDurationMs = 0
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let watch = Self.scriptedWatch(of: engine)

        check(
            watch.starts == 0 && watch.stops == 0 && watch.observed.isEmpty,
            "a kit engine attaches nothing and observes nothing before it starts"
        )
        check(watch.inbox === engine, "the engine installs itself as the watch's inbox at init")

        Self.scriptedPlatform(of: engine).trust = false
        let startedUntrusted = engine.start(promptForAccessibility: false)
        check(
            !startedUntrusted && watch.starts == 0,
            "an untrusted start refuses to attach observation"
        )

        engine.stopObservation()
        check(
            watch.stops == 0 && watch.inbox === engine,
            "stopping observation before it started asks nothing and keeps the inbox"
        )

        engine.attachObservation()
        engine.attachObservation()
        check(
            watch.starts == 1,
            "repeated attachObservation asks the watch to start once"
        )

        engine.stopObservation()
        engine.stopObservation()
        check(
            watch.stops == 1 && watch.inbox == nil,
            "stopping observation asks the watch once and detaches the inbox"
        )
    }

    mutating func inboxRoutesEventsAndAsksWatch() {
        let monitor = Self.isolatedDisplay(912, x: 100_000)
        let idA = WindowId(912_001)
        let idB = WindowId(912_002)
        let world = CatalogWorld(monitor: monitor, live: [idA, idB], basePID: 1_912_000)
        let pidA = world.pid(for: idA)
        let pidB = world.pid(for: idB)

        let engine = Self.catalogEngine(world)
        let watch = Self.scriptedWatch(of: engine)
        defer {
            engine.focusController.cancelPendingFocus()
            ApplicationLane.retire(pid: pidA)
            ApplicationLane.retire(pid: pidB)
        }

        watch.deliver(.created(idA, draft: world.draft(idA)))
        watch.deliver(.created(idB, draft: world.draft(idB)))
        check(
            engine.catalog.records[idA] != nil && engine.catalog.records[idB] != nil,
            "created events delivered through the watch enter the catalog"
        )
        check(
            watch.observedWindows[pidA] == [idA] && watch.observedWindows[pidB] == [idB],
            "each application's observation ask lists only that application's windows"
        )

        // Confirmed destroy while the window is still listed in WindowServer is ignored.
        watch.deliver(.windowGone(idA))
        check(
            engine.catalog.records[idA] != nil,
            "windowGone while the window is still listed keeps the record"
        )

        // Once the window leaves WindowServer, windowGone forgets it and asks the watch.
        world.kill([idA])
        watch.deliver(.windowGone(idA))
        check(
            engine.catalog.records[idA] == nil && watch.forgotten == [idA],
            "confirmed windowGone forgets the record and asks the watch to forget the window"
        )

        // Activity policy: window events stamp lastExternalActivityAt; session/lifecycle do not.
        engine.lastExternalActivityAt = nil
        watch.deliver(.screensDidSleep)
        check(
            engine.sessionSuspended && engine.lastExternalActivityAt == nil,
            "session events suspend scans without stamping external window activity"
        )
        watch.deliver(.didWake)
        check(
            !engine.sessionSuspended && engine.lastExternalActivityAt == nil,
            "wake events resume scans without stamping external window activity"
        )
        watch.deliver(.applicationLaunched(pidA))
        watch.deliver(.applicationTerminated(pidA))
        check(
            engine.lastExternalActivityAt == nil,
            "lifecycle events do not stamp external window activity"
        )
        watch.deliver(.titleChanged(idB))
        check(
            engine.lastExternalActivityAt != nil,
            "window events stamp external window activity"
        )
    }

    mutating func inboxLaunchProbeRearmsAndTerminationCancels() {
        let monitor = Self.isolatedDisplay(913, x: 100_000)
        var config = Config()
        config.animationDurationMs = 0
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let watch = Self.scriptedWatch(of: engine)
        let pid: pid_t = 1_913_101
        defer {
            engine.focusController.cancelPendingFocus()
            ApplicationLane.retire(pid: pid)
        }

        let probeCount = SelfTestCounter()
        Self.scriptedPlatform(of: engine).launchedWindows = { _ in
            probeCount.next()
            return LaunchScanResult(drafts: [], needsAnotherProbe: true)
        }
        watch.deliver(.applicationLaunched(pid))
        for _ in 0 ..< 400 where watch.rearms.isEmpty {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        check(
            watch.rearms == [pid],
            "a launch probe that still needs windows asks the watch to rearm the application"
        )

        watch.deliver(.applicationTerminated(pid))
        Self.scriptedPlatform(of: engine).lane.sync {}
        Self.drainMainQueue(ticks: 4)
        let probesAfterTerminate = probeCount.value
        let rearmsAfterTerminate = watch.rearms.count
        Self.drainMainQueue(ticks: 30)
        Self.scriptedPlatform(of: engine).lane.sync {}
        check(
            probeCount.value == probesAfterTerminate && watch.rearms.count == rearmsAfterTerminate,
            "applicationTerminated cancels pending launch probes for that pid"
        )
    }

    mutating func inboxAnswersEchoAndDarwinObserverStopsCleanly() {
        let monitor = Self.isolatedDisplay(914, x: 100_000)
        let id = WindowId(914_001)
        let world = CatalogWorld(monitor: monitor, live: [id], basePID: 1_914_000)
        let pid = world.pid(for: id)
        let engine = Self.catalogEngine(world)
        let watch = Self.scriptedWatch(of: engine)
        defer {
            engine.focusController.cancelPendingFocus()
            ApplicationLane.retire(pid: pid)
        }

        check(
            !watch.askEcho(id),
            "a frame change before any kernel write is not an echo"
        )
        watch.deliver(.created(id, draft: world.draft(id)))
        engine.applyFrame(id, Box(x: 0, y: 0, width: 400, height: 300))
        Self.scriptedWriter(of: engine).lane(for: pid).sync {}
        Self.drainMainQueue(ticks: 10)
        check(
            watch.askEcho(id) && watch.askEcho(id),
            "a frame change inside the write echo window is reported as an echo"
        )
        check(
            !watch.askEcho(WindowId(914_999)),
            "a window the kernel never wrote is not an echo"
        )
        check(watch.echoesAsked == 4, "every echo question reaches the kernel through the inbox")

        // Machine-side WindowObserver checks without calling start() (never spawns axRunLoop).
        let observer = WindowObserver()
        let recorded = RecordedInbox()
        observer.inbox = recorded
        DispatchQueue.global().async {
            observer.emit(.didWake)
        }
        for _ in 0 ..< 400 where recorded.events.isEmpty {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        check(
            recorded.events.count == 1 && recorded.arrivedOnMain == [true],
            "WindowObserver.emit lands on the main queue regardless of caller queue"
        )

        observer.stop()
        check(observer.inbox == nil, "WindowObserver.stop releases its inbox")
        observer.emit(.titleChanged(id))
        Self.drainMainQueue(ticks: 10)
        check(
            recorded.events.count == 1,
            "a stopped WindowObserver delivers no further events"
        )
    }
}

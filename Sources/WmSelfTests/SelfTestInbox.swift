import ApplicationServices
import Foundation
import WmCore
import WmDarwin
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

    /// What is registered with the machine is counted by its owner and read by the kernel: the
    /// watch counts its observers, the pictures their streams; a stop leaves none, the status says
    /// the counts, and the daemon's line names what a stop left behind.
    mutating func registrationsAreCountedAndReleased() {
        typealias RegistrationCounts = Engine.RegistrationCounts
        let monitor = Self.isolatedDisplay(913, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let watch = Self.scriptedWatch(of: engine)
        let pictures = Self.scriptedPictures(of: engine)
        check(engine.registrationCounts == RegistrationCounts(observers: 0, streams: 0),
              "a kernel that observes nothing is registered with nothing")

        engine.attachObservation()
        check(engine.registrationCounts.observers == 1,
              "an attached watch counts its system-wide observer (\(engine.registrationCounts.observers))")
        watch.observeApplication(424_242, windowIDs: [913_801])
        watch.observeApplication(424_243, windowIDs: [913_802])
        watch.observeApplication(424_242, windowIDs: [913_803])
        check(engine.registrationCounts.observers == 3,
              "each application the watch is asked to observe is one registration, asked once (\(engine.registrationCounts.observers))")
        engine.stopObservation()
        check(engine.registrationCounts.observers == 0, "a detached watch is registered with nothing")
        let real = WindowObserver()
        check(real.registrationCount == 0, "a watch that never started is registered with nothing")
        check(WindowObserver.counted(systemWide: true, applications: 2, launches: 2, sessions: 3, apps: 1, destroyProbes: 4) == 13,
              "the machine's watch counts each thing it attached")

        let outlet = RecordingOutlet()
        _ = engine.serving("recorder") { engine.claim(overview: outlet) }
        outlet.isOpen = true
        let id = Self.isolatedRecord(913_801, on: monitor, space: 1).windowID
        engine.setOverview(open: true, monitorID: monitor.id)
        check(engine.registrationCounts.streams == 0 && pictures.opens.count == 1,
              "an open over an empty layout holds no stream (\(engine.registrationCounts.streams))")
        pictures.want(PictureWant(cards: [id: PictureCard()], order: [id], frameIntervalMs: 50))
        check(engine.registrationCounts.streams == 1, "a card the kernel wants is one stream (\(engine.registrationCounts.streams))")
        let reported = Self.statusField(engine, "registrations") as? [String: Any]
        check((reported?["observers"] as? Int) == 0 && (reported?["streams"] as? Int) == 1,
              "a status reply carries the counts (\(String(describing: reported)))")
        engine.setOverview(open: false, monitorID: nil)
        check(engine.registrationCounts == RegistrationCounts(observers: 0, streams: 0),
              "a close leaves no stream (\(engine.registrationCounts.streams))")
        engine.serving("recorder") { engine.release(overview: outlet) }

        check(RegistrationCounts(observers: 1, streams: 0).leakLine
              == "[wm] stopped with observers=1 streams=0 still registered",
              "a stop that leaves an observer registered names it")
        check(RegistrationCounts(observers: 0, streams: 2).leakLine
              == "[wm] stopped with observers=0 streams=2 still registered",
              "a stop that leaves a stream live names it")
        check(RegistrationCounts(observers: 0, streams: 0).leakLine == nil, "nothing registered is no leak")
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

        // A background-verified destroy skips any synchronous WindowServer query on the main thread.
        let platform = Self.scriptedPlatform(of: engine)
        let originalInfo = platform.info
        var mainInfoQueries = 0
        platform.info = { id in
            mainInfoQueries += 1
            return originalInfo(id)
        }
        watch.deliver(.windowGoneVerified(idB, listedOwnerPID: pidB))
        check(
            engine.catalog.records[idB] != nil && mainInfoQueries == 0,
            "verified windowGone with same listed owner keeps the record without querying WindowServer on main"
        )
        watch.deliver(.windowGoneVerified(idB, listedOwnerPID: nil))
        check(
            engine.catalog.records[idB] == nil && mainInfoQueries == 0,
            "verified windowGone with absent window forgets the record without querying WindowServer on main"
        )
        platform.info = originalInfo
        // Restore idB for the activity checks below.
        watch.deliver(.created(idB, draft: world.draft(idB)))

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
        watch.deliver(.activeSpaceDidChange)
        watch.deliver(.screensDidChange)
        check(
            engine.lastExternalActivityAt == nil,
            "lifecycle, Space and screen events do not stamp external window activity"
        )
        watch.deliver(.titleChanged(idB))
        check(
            engine.lastExternalActivityAt == nil,
            "title changes alone do not stamp external activity or reset quiet-scan backoff"
        )
        watch.deliver(.moved(idB))
        check(
            engine.lastExternalActivityAt != nil,
            "window geometry events stamp external window activity"
        )
    }

    /// A created window asks the watch for its own application, once. (Dec 18: every creation
    /// re-observed every application, and on the machine each ask read the running-application
    /// list again.)
    mutating func aCreatedWindowAsksForItsOwnApplicationOnly() {
        let monitor = Self.isolatedDisplay(913, x: 100_000)
        var config = Config()
        config.animationDurationMs = 0
        let world = CatalogWorld(monitor: monitor, live: [1_913_001, 1_913_002], basePID: 1_913_000)
        let idA = WindowId(1_913_001), idB = WindowId(1_913_002)
        let engine = Self.catalogEngine(world)
        let watch = Self.scriptedWatch(of: engine)
        defer {
            engine.focusController.cancelPendingFocus()
            ApplicationLane.retire(pid: world.pid(for: idA))
            ApplicationLane.retire(pid: world.pid(for: idB))
        }
        watch.deliver(.created(idA, draft: world.draft(idA)))
        check(
            watch.observed.count == 1 && watch.observed[0].pid == world.pid(for: idA)
                && watch.observed[0].windowIDs == [idA],
            "a created window asks for its own application and itself (asks \(watch.observed))"
        )
        watch.deliver(.created(idB, draft: world.draft(idB)))
        check(
            watch.observed.count == 2 && watch.observed[1].pid == world.pid(for: idB)
                && watch.observed[1].windowIDs == [idB],
            "the next created window asks for its own application too, not for every one (asks \(watch.observed))"
        )
        let asksBefore = watch.observed.count
        engine.observeKnownApps()
        check(
            watch.observed.count == asksBefore + 2,
            "an observe-known pass asks once per application (asks \(watch.observed.count - asksBefore))"
        )
    }

    mutating func inboxLaunchProbeRearmsAndTerminationCancels() {
        let monitor = Self.isolatedDisplay(913, x: 100_000)
        var config = Config()
        config.animationDurationMs = 0
        let deadlines = RecordingDeadlines()
        let engine = Self.isolatedEngine(
            config: config, monitors: [monitor], deadlines: deadlines.scheduler
        )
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
        check(
            deadlines.armedDelays == [InteractionLatencyPolicy.launchProbeDelay(afterAttempt: 0)],
            "a launch probe arms its first deadline through the engine's scheduler (\(deadlines.armedDelays))"
        )
        deadlines.fireOldest()
        Self.scriptedPlatform(of: engine).lane.sync {}
        Self.drainMainQueue()
        check(
            watch.rearms == [pid],
            "a launch probe that still needs windows asks the watch to rearm the application"
        )
        check(
            deadlines.armedDelays.count == 2
                && deadlines.armedDelays.last == InteractionLatencyPolicy.launchProbeDelay(afterAttempt: 1),
            "a probe that still needs windows arms the next launch deadline (\(deadlines.armedDelays))"
        )

        watch.deliver(.applicationTerminated(pid))
        deadlines.fireOldest()
        Self.scriptedPlatform(of: engine).lane.sync {}
        Self.drainMainQueue()
        check(
            probeCount.value == 1 && watch.rearms == [pid] && deadlines.armedDelays.count == 2,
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
        Self.drainMainQueue()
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
        DispatchQueue.global().sync {
            observer.emit(.didWake)
        }
        Self.drainMainQueue()
        check(
            recorded.events.count == 1 && recorded.arrivedOnMain == [true],
            "WindowObserver.emit lands on the main queue regardless of caller queue"
        )

        observer.stop()
        check(observer.inbox == nil, "WindowObserver.stop releases its inbox")
        observer.emit(.titleChanged(id))
        Self.drainMainQueue()
        check(
            recorded.events.count == 1,
            "a stopped WindowObserver delivers no further events"
        )

        // Status permissions and display/Space events flow through the ports.
        let statusPlatform = Self.scriptedPlatform(of: engine)
        statusPlatform.trust = false
        statusPlatform.brokerPath = "/Applications/Broker.app"
        statusPlatform.missingPermissionLine = { "missing \($0.rawValue) via broker" }
        let status = engine.statusJSON().data(using: .utf8)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let permissions = status?["permissions"] as? [String: Any]
        check(
            (permissions?["brokerApp"] as? String) == "/Applications/Broker.app"
                && (permissions?["accessibility"] as? Bool) == false
                && (permissions?["missing"] as? [String]) == [
                    "missing accessibility via broker", "missing screenRecording via broker"
                ],
            "status permissions read the broker path and missing lines through PlatformPort"
        )

        let promptID = WindowId(914_555)
        let promptPID: pid_t = 1_914_555
        var promptAsked: [pid_t] = []
        statusPlatform.systemPrompt = { asked in
            promptAsked.append(asked)
            return asked == promptPID
        }
        statusPlatform.onScreen = {
            [
                CGWindowSnapshot(
                    id: promptID, pid: promptPID, layer: 0, ownerName: "Prompt",
                    bounds: monitor.frame, onScreen: true),
                CGWindowSnapshot(
                    id: id, pid: pid, layer: 0, ownerName: "AppE",
                    bounds: monitor.frame, onScreen: true),
            ]
        }
        statusPlatform.runningApplication = { _ in true }
        statusPlatform.nativeFullscreen = { _ in false }
        engine.focusController.focusAsync(engine.catalog.records[id]!, raise: false)
        engine.focusController.hopQueue.sync {}
        Self.scriptedWriter(of: engine).lane(for: pid).sync {}
        Self.drainMainQueue()
        StackingPass.queryQueue.sync {}
        Self.drainMainQueue()
        check(
            promptAsked == [promptPID],
            "stacking restoral asks PlatformPort.isSystemPrompt once per unknown on-screen owner (\(promptAsked))"
        )
        ApplicationLane.retire(pid: promptPID)

        let secondMonitor = Self.isolatedDisplay(915, x: 102_000)
        statusPlatform.monitorList = [monitor, secondMonitor]
        watch.deliver(.screensDidChange)
        check(
            engine.store.monitors.map(\.id) == [monitor.id, secondMonitor.id],
            "screensDidChange delivered through the inbox updates engine display contexts"
        )

        var spaceAsks = 0
        statusPlatform.spaces = { _ in
            spaceAsks += 1
            return SpaceSight.Snapshot(
                displays: [
                    monitor.id: SpaceSight.DisplaySpace(id: 42, isUserSpace: true),
                    secondMonitor.id: SpaceSight.DisplaySpace(id: 43, isUserSpace: true),
                ],
                focusedSpace: 42, separateSpaces: false)
        }
        let asksBefore = spaceAsks
        watch.deliver(.activeSpaceDidChange)
        check(
            spaceAsks > asksBefore
                && engine.suspendedDisplays.cause(of: monitor.id) == .awaitingConfirmation,
            "activeSpaceDidChange delivered through the inbox re-reads the Space topology"
        )
        engine.spaceChangeConfirmTimer?.fire()
        check(
            engine.activeSpaceID == 42 && engine.suspendedDisplays.cause(of: monitor.id) == nil,
            "a Space change the machine confirms twice commits through the kernel's own rule"
        )
    }

    mutating func aFocusReportForAWindowTheKernelHoldsNoRecordOfAsksItsApplication() {
        let monitor = Self.isolatedDisplay(979_901, x: 979_000)
        let engine = Self.engineFixture(monitors: [monitor])
        let first = Self.isolatedRecord(979_801, on: monitor, space: 0)
        first.offScreen = false
        engine.catalog.register(first)
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[first.windowID]], focused: first.windowID)
        engine.focusedWindowID = first.windowID
        let missed = Self.record(
            windowID: 979_802, pid: 993_889, ownerName: "Missed fixture", title: "missed",
            classification: .tiled, frame: Box(x: monitor.frame.x + 100, y: 100, width: 400, height: 300))
        let platform = SelfTest.scriptedPlatform(of: engine)
        platform.frontmost = { missed.pid }
        platform.focusedWindow = { _ in missed.windowID }
        platform.launchedWindows = { pid in
            LaunchScanResult(
                drafts: pid == missed.pid ? [Self.draft(
                    windowID: missed.windowID, pid: missed.pid, ownerName: missed.ownerName, title: nil,
                    classification: .tiled, frame: missed.frame)] : [],
                needsAnotherProbe: false)
        }
        defer { engine.focusController.cancelPendingFocus() }
        engine.tell(.focused(missed.windowID, missed.pid))
        Self.pumpRunLoop(until: {
            engine.catalog.records[missed.windowID] != nil && engine.focusedWindowID == missed.windowID
        })
        check(engine.catalog.records[missed.windowID] != nil,
              "a focus report for a window the kernel holds no record of asks its application for the window and adopts it (record \(engine.catalog.records[missed.windowID] != nil))")
        check(engine.focusedWindowID == missed.windowID,
              "the adopted window takes the focus as the frontmost application's focused one (focus \(String(describing: engine.focusedWindowID)))")

        engine.tell(.focused(first.windowID, missed.pid))
        check(engine.focusedWindowID == missed.windowID,
              "a late focus notification from a previous owner cannot select a reused window ID")
        engine.tell(.focused(missed.windowID, missed.pid))
        engine.tell(.mainChanged(first.windowID, missed.pid))
        check(engine.focusedWindowID == missed.windowID,
              "a late main-window notification must match the current owner")
        engine.tell(.focused(first.windowID, first.pid))
        check(engine.focusedWindowID == first.windowID,
              "the current owner can still report focus for the same window ID")
    }

    mutating func anApplicationWithoutRecordsThatTakesFocusGetsALaunchProbe() {
        let engine = Self.engineFixture(monitors: [Self.isolatedDisplay(979_903, x: 979_000)])
        let pid: pid_t = 993_890
        defer { ApplicationLane.retire(pid: pid) }
        engine.tell(.focusedAppChanged(pid))
        check(engine.launchProbes[pid] != nil,
              "an application the kernel holds no record of gets a launch probe when it takes the focus (probes \(engine.launchProbes.keys.sorted()))")
        engine.launchProbes[pid] = nil
        engine.tell(.focusedAppChanged(getpid()))
        check(engine.launchProbes[getpid()] == nil,
              "the daemon's own process gets no probe (probes \(engine.launchProbes.keys.sorted()))")
    }
}

extension SelfTest {
    mutating func createdWindowsAreClassifiedOffTheRunLoop() {
        // The run loop that reads the AX notifications reads them for every application: a
        // classification on it waits for the creating application's answers before the next
        // notification of any application is read.
        #if DEBUG
        let observer = WindowObserver()
        let notifying = Thread.current
        let classified = DispatchSemaphore(value: 0)
        var classifyingThread: Thread?
        WindowObserver.createdUnmanaged = { _ in
            classifyingThread = Thread.current
            classified.signal()
            return true
        }
        defer { WindowObserver.createdUnmanaged = nil }
        observer.handle(appNotification: kAXWindowCreatedNotification, element: AXUIElementCreateApplication(getpid()))
        check(classified.wait(timeout: .now() + 5) == .success, "a created notification is classified")
        check(classifyingThread !== notifying, "a created window is classified off the thread that read the notification")
        observer.stop()
        #endif
    }
}

extension SelfTest {
    mutating func aCreatedWindowIsClassifiedOnItsApplicationsLane() {
        // The probe queue is one serial queue for every application and for the destroy probes. A
        // created window of an application slow to answer was classified behind one of another
        // application, and held its own there (Dec 19).
        #if DEBUG
        let slow: pid_t = 999_991, quick: pid_t = 999_992
        let held = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        ApplicationLane.of(pid: slow).async { held.signal(); release.wait() }
        held.wait()
        defer {
            release.signal()
            ApplicationLane.retire(pid: slow)
            ApplicationLane.retire(pid: quick)
        }
        let observer = WindowObserver()
        defer { observer.stop() }
        let lock = NSLock()
        var classified: [pid_t] = []
        WindowObserver.createdUnmanaged = { element in
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            lock.lock()
            classified.append(pid)
            lock.unlock()
            return true
        }
        defer { WindowObserver.createdUnmanaged = nil }
        observer.handle(appNotification: kAXWindowCreatedNotification, element: AXUIElementCreateApplication(slow))
        observer.handle(appNotification: kAXWindowCreatedNotification, element: AXUIElementCreateApplication(quick))
        Self.pumpRunLoop(5) {
            lock.lock()
            let done = classified.contains(quick)
            lock.unlock()
            return done
        }
        check(classified == [quick],
              "a created window of another application is classified while one application's lane is held (classified \(classified.map(String.init).joined(separator: ",")))")
        release.signal()
        Self.pumpRunLoop(5) {
            lock.lock()
            let done = classified.count == 2
            lock.unlock()
            return done
        }
        check(classified.sorted() == [slow, quick],
              "the held application's created window is classified once its lane is free (classified \(classified.map(String.init).joined(separator: ",")))")
        #endif
    }
}

extension SelfTest {
    mutating func aCreatedWindowIsAskedInOneMessage() {
        // The classification of a created window reads its role, subrole and title in one AX
        // message so both tiled windows (for immediate panel-title decisions) and dialogs avoid
        // a second AX round trip, and skips the Window Server query when subrole is empty or
        // unmanageable.
        #if DEBUG
        let expectedAttributes = [
            kAXRoleAttribute as String,
            kAXSubroleAttribute as String,
            kAXTitleAttribute as String,
        ]
        var subrole = kAXStandardWindowSubrole as String
        var asks: [[String]] = []
        WindowClassification.axReader = { _, attributes in
            asks.append(attributes)
            return attributes.map { attribute in
                switch attribute {
                case (kAXRoleAttribute): kAXWindowRole as String
                case (kAXSubroleAttribute): subrole
                case (kAXTitleAttribute): "a title"
                default: nil
                }
            }
        }
        WindowClassification.windowIDReader = { _ in WindowId(77) }
        defer {
            WindowClassification.axReader = nil
            WindowClassification.windowIDReader = nil
        }
        var windowServerQueries = 0
        func classify() -> WindowClassification.CreatedWindowOutcome {
            WindowClassification.classifyCreated(
                AXUIElementCreateApplication(999_999),
                windowInfo: { _ in
                    windowServerQueries += 1
                    return (bounds: Box(x: 0, y: 0, width: 800, height: 600), ownerName: "app", layer: 0, ownerPID: 999_999)
                }
            )
        }
        guard case .draft(let tiled) = classify() else {
            check(false, "fixture: a standard window classifies as a draft")
            return
        }
        check(tiled.windowID == 77 && tiled.title == "a title",
              "fixture: the tiled draft carries the id and title from the single read")
        check(asks == [expectedAttributes],
              "a tiled window's element is asked once, for role, subrole and title together (asks \(asks))")
        asks = []
        subrole = kAXDialogSubrole as String
        guard case .draft(let dialog) = classify() else {
            check(false, "fixture: a dialog classifies as a draft")
            return
        }
        check(dialog.title == "a title" && asks == [expectedAttributes],
              "a dialog also gets its title in the same single message (asks \(asks))")

        windowServerQueries = 0
        subrole = ""
        if case .warmup = classify() {
            check(windowServerQueries == 0,
                  "an empty subrole returns warmup without querying the Window Server (queries \(windowServerQueries))")
        } else {
            check(false, "an empty subrole classifies as warmup")
        }

        windowServerQueries = 0
        subrole = "AXUnknown"
        if case .unmanaged = classify() {
            check(windowServerQueries == 0,
                  "a non-candidate subrole returns unmanaged without querying the Window Server (queries \(windowServerQueries))")
        } else {
            check(false, "a non-candidate subrole classifies as unmanaged")
        }
        #endif
    }

    mutating func closingRequiresACompleteWindowList() {
        #if DEBUG
        let pid: pid_t = 999_999
        let platform = DarwinPlatform()
        var role: String? = kAXWindowRole as String
        var id: WindowId? = 77
        DarwinPlatform.launchWindowsReader = { _ in [AXUIElementCreateApplication(pid)] }
        WindowClassification.axReader = { _, attributes in
            attributes.map { $0 == kAXRoleAttribute as String ? role : nil }
        }
        WindowClassification.windowIDReader = { _ in id }
        defer {
            DarwinPlatform.launchWindowsReader = nil
            WindowClassification.axReader = nil
            WindowClassification.windowIDReader = nil
        }
        check(platform.applicationWindowIDs(ofApplication: pid) == [77],
              "an AX window without a layout subrole still prevents quitting the app")
        id = nil
        check(platform.applicationWindowIDs(ofApplication: pid) == nil,
              "a missing window ID is not an empty application")
        role = nil
        check(platform.applicationWindowIDs(ofApplication: pid) == nil,
              "an unreadable role is not an empty application")
        role = kAXButtonRole as String
        check(platform.applicationWindowIDs(ofApplication: pid) == [],
              "known non-window elements do not count as application windows")
        #endif
    }

    mutating func aLaunchProbeAsksEachWindowOnce() {
        // The probe of a launching application reads each window's role, subrole and title in one
        // message. The Window Server stays asked per window: its query costs 110 to 180 us warm,
        // and a listing of every window costs 3.8 to 4.6 ms (Dec 18).
        #if DEBUG
        let expectedAttributes = [
            kAXRoleAttribute as String,
            kAXSubroleAttribute as String,
            kAXTitleAttribute as String,
        ]
        let pid: pid_t = 999_999
        var ids: [WindowId] = [77, 78]
        var asks: [[String]] = []
        WindowClassification.axReader = { _, attributes in
            asks.append(attributes)
            return attributes.map { attribute in
                switch attribute {
                case (kAXRoleAttribute): kAXWindowRole as String
                case (kAXSubroleAttribute): kAXStandardWindowSubrole as String
                case (kAXTitleAttribute): "launched"
                default: nil
                }
            }
        }
        WindowClassification.windowIDReader = { _ in ids.isEmpty ? nil : ids.removeFirst() }
        DarwinPlatform.launchWindowsReader = { _ in
            [AXUIElementCreateApplication(pid), AXUIElementCreateApplication(pid)]
        }
        defer {
            WindowClassification.axReader = nil
            WindowClassification.windowIDReader = nil
            DarwinPlatform.launchWindowsReader = nil
        }
        var answered = false
        DarwinPlatform().launchedWindows(ofApplication: pid) { _ in answered = true }
        Self.pumpRunLoop(5) { answered }
        check(answered, "the probe answers")
        check(asks == [expectedAttributes, expectedAttributes],
              "each window's element is asked once, for role, subrole and title together (asks \(asks))")
        #endif
    }

    mutating func newWindowOpeningOptimizations() {
        // 1. positionBeforeSize prevents AppKit bottom/right clamping when growing into a tile.
        let workArea = Box(x: 0, y: 57, width: 2560, height: 1607)
        check(
            FrameApplier.positionBeforeSize(
                reference: Box(x: 400, y: 178, width: 800, height: 600),
                target: Box(x: 1284, y: 65, width: 1268, height: 1591),
                workArea: workArea
            ),
            "opening a mid-screen window into a full-height tile writes position before size"
        )
        check(
            FrameApplier.positionBeforeSize(
                reference: Box(x: 1284, y: 65, width: 1268, height: 1591),
                target: Box(x: 8, y: 65, width: 2544, height: 1591),
                workArea: workArea
            ),
            "expanding a right-column window to full width writes position before size"
        )
        check(
            FrameApplier.positionBeforeSize(
                reference: Box(x: 8, y: 865, width: 1268, height: 791),
                target: Box(x: 8, y: 65, width: 1268, height: 1591),
                workArea: workArea
            ),
            "expanding a bottom-half window to full height writes position before size"
        )
        check(
            !FrameApplier.positionBeforeSize(
                reference: Box(x: 8, y: 65, width: 2544, height: 1591),
                target: Box(x: 1284, y: 65, width: 1268, height: 1591),
                workArea: workArea
            ),
            "shrinking a full-width window into the right column keeps size before position"
        )
        check(
            !FrameApplier.positionBeforeSize(
                reference: Box(x: 100, y: 100, width: 800, height: 600),
                target: Box(x: 200, y: 200, width: 800, height: 600),
                workArea: workArea
            ),
            "a pure move without a size change needs no position-first override"
        )

        // 2. A titled draft bypasses regionHold and queues no extra platform.title read,
        //    and a duplicate created event for an already-adopted window arms no second reassert.
        let monitor = Self.isolatedDisplay(982, x: 100_000)
        var config = Config()
        config.border.cornerRadiusOverrides = ["com.example.FastApp": 6]
        let deadlines = RecordingDeadlines()
        let engine = Self.isolatedEngine(config: config, monitors: [monitor], deadlines: deadlines.scheduler)
        _ = Self.claimScriptedRegion(engine, monitor: monitor.id, width: 250, open: false)
        Self.scriptedRegion(of: engine).waitsForTitles = true
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let platform = SelfTest.scriptedPlatform(of: engine)
        let titleReads = SelfTestCounter()
        platform.title = { _ in
            titleReads.next()
            return "late"
        }
        var cornerQueries = 0
        platform.radius = { _ in
            cornerQueries += 1
            return 14
        }
        let pid: pid_t = 998_820
        let id = WindowId(998_821)
        let draft = NewWindowDraft(
            windowID: id, pid: pid, ownerName: "FastApp", title: "Ready Title",
            classification: .tiled,
            frame: Box(x: monitor.frame.x + 200, y: 150, width: 400, height: 300),
            bundleIdentifier: "com.example.FastApp"
        )
        engine.windowCreated(id, draft: draft)
        platform.lane.sync {}
        Self.drainMainQueue()
        check(
            !engine.regionHolds(id) && engine.assignment(of: id) != nil,
            "a created draft carrying its title places immediately without a region hold"
        )
        check(
            titleReads.value == 0,
            "a created draft carrying its title triggers no follow-up title IPC (reads \(titleReads.value))"
        )
        check(
            deadlines.armedDelays == [0.6],
            "the first adoption arms one 0.6 s reassert (armed \(deadlines.armedDelays))"
        )
        engine.windowCreated(id, draft: draft)
        check(
            deadlines.armedDelays == [0.6],
            "a duplicate created event for an adopted window arms no second reassert (armed \(deadlines.armedDelays))"
        )
        check(
            engine.cornerRadius(for: id) == 6 && cornerQueries == 0,
            "a configured bundle-id corner-radius override skips the window-server corner query (queries \(cornerQueries))"
        )

        // 3. Simultaneous focused + mainChanged for an unknown window deduplicates adoptMissedWindow.
        let missedID = WindowId(998_822)
        let missedPID: pid_t = 998_825
        let launchQueries = SelfTestCounter()
        let probeStarted = DispatchSemaphore(value: 0)
        let probeRelease = DispatchSemaphore(value: 0)
        platform.launchedWindows = { asked in
            if asked == missedPID {
                launchQueries.next()
                probeStarted.signal()
                probeRelease.wait()
            }
            return LaunchScanResult(drafts: [], needsAnotherProbe: false)
        }
        engine.tell(.focused(missedID, missedPID))
        check(probeStarted.wait(timeout: .now() + 2) == .success, "first unknown focus starts missed-window probe")
        engine.tell(.mainChanged(missedID, missedPID))
        probeRelease.signal()
        platform.lane.sync {}
        Self.drainMainQueue()
        check(
            launchQueries.value == 1,
            "concurrent focused and mainChanged for an unknown window coalesce to one missed-window probe (queries \(launchQueries.value))"
        )
        engine.focusController.cancelPendingFocus()
        engine.applier.forget(pid: pid)
        ApplicationLane.retire(pid: pid)
        ApplicationLane.retire(pid: missedPID)
    }
}

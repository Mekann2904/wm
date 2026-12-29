import AppKit
import ApplicationServices
import Foundation
import WmCore
import WmKernel

let kAXFocusedApplicationChangedNotification = "AXFocusedApplicationChanged" as CFString

package final class WindowObserver: WindowWatch {
    private weak var storedInbox: (any KernelInbox)?
    private let inboxLock = UnfairLock()

    /// The kernel's inbox. The AX observer thread reads it to tell a window notification from
    /// the echo of a write while the main thread clears it at a stop, so the slot is read and
    /// written under the lock.
    package var inbox: (any KernelInbox)? {
        get { inboxLock.withLock { storedInbox } }
        set { inboxLock.withLock { storedInbox = newValue } }
    }
    private var observers: [pid_t: AXObserver] = [:]
    private var observedWindowKinds: [WindowId: Set<String>] = [:]
    private var observedPidWindows: [pid_t: Set<WindowId>] = [:]
    private var observedWindowPids: [WindowId: [pid_t]] = [:]
    private var appObservedKinds: [pid_t: Set<String>] = [:]
    private var registrationFailures: [pid_t: Int] = [:]
    private var registrationNextAttemptAt: [pid_t: CFAbsoluteTime] = [:]
    /// The same patience for a window's own notifications: an application that cannot answer is
    /// not asked for each of its windows at every reconcile, only as its backoff allows.
    private var windowRegistrationFailures: [WindowId: Int] = [:]
    private var windowRegistrationNextAttemptAt: [WindowId: CFAbsoluteTime] = [:]
    package static func registrationRetryDelay(afterFailures failures: Int) -> CFTimeInterval {
        guard failures > 0 else { return 0 }
        return min(30, 2 * pow(2, Double(failures - 1)))
    }
    private var pendingAppPids: Set<pid_t> = []
    private var pendingWindowIds: Set<WindowId> = []
    private var systemObserver: AXObserver?
    private var destroyTimers: [WindowId: DispatchSourceTimer] = [:]
    /// The destroy check under way for each window, by a token: a check that comes back from
    /// the window server after its window was forgotten or the observer stopped ends there.
    private var destroyProbes: [WindowId: UUID] = [:]
    private var stopped = false
    private var forgottenPids: Set<pid_t> = []
    private let destroyTimersLock = UnfairLock()

    package enum DestroyProbeOutcome {
        case confirmedClose
        case stillListed
    }

    package static func destroyProbeOutcome(listedOwnerPID: pid_t?, destroyedOwnerPID: pid_t) -> DestroyProbeOutcome {
        guard let listedOwnerPID else { return .confirmedClose }
        guard destroyedOwnerPID >= 0 else { return .stillListed }
        return listedOwnerPID == destroyedOwnerPID ? .stillListed : .confirmedClose
    }

    private static let probeQueue = DispatchQueue(
        label: "wm.window-probe", qos: .userInteractive
    )
    /// Concurrent queue for per-window WindowServer info lookups during window creation, keeping
    /// occasional 500 ms WindowServer fence stalls off the application's serial AX lane.
    private static let windowInfoQueue = DispatchQueue(
        label: "wm.window-info", qos: .userInteractive, attributes: .concurrent
    )

    package init() {}

    private static let registryLock = UnfairLock()
    private static var registry: [UnsafeMutableRawPointer: WindowObserver] = [:]

    private static func register(_ instance: WindowObserver, observer: AXObserver) {
        let key = Unmanaged.passUnretained(observer).toOpaque()
        registryLock.lock()
        registry[key] = instance
        registryLock.unlock()
    }

    private static func lookup(_ observer: AXObserver) -> WindowObserver? {
        let key = Unmanaged.passUnretained(observer).toOpaque()
        registryLock.lock()
        defer { registryLock.unlock() }
        return registry[key]
    }

    private static func unregister(_ observer: AXObserver) {
        let key = Unmanaged.passUnretained(observer).toOpaque()
        registryLock.lock()
        registry[key] = nil
        registryLock.unlock()
    }

    private static let callback: @convention(c) (
        AXObserver, AXUIElement, CFString, UnsafeMutableRawPointer?
    ) -> Void = { observer, element, notification, refcon in
        guard let owner = WindowObserver.lookup(observer) else { return }
        let name = notification as NSString

        if CFEqual(notification, kAXFocusedApplicationChangedNotification) {
            owner.handleSystemNotification(element: element)
            return
        }

        if let refcon {
            let id = WindowId(UInt(bitPattern: refcon))
            owner.handleWindowNotification(id: id, notification: name, element: element)
        } else {
            owner.handleAppNotification(element: element, notification: name)
        }
    }

    private static let axRunLoop: CFRunLoop = {
        final class RunLoopBox {
            let lock = NSLock()
            var loop: CFRunLoop?
        }
        let box = RunLoopBox()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            let runLoop = RunLoop.current
            box.lock.lock()
            box.loop = runLoop.getCFRunLoop()
            box.lock.unlock()
            ready.signal()
            let keepAlive = CFRunLoopTimerCreateWithHandler(
                kCFAllocatorDefault, .infinity, 600, 0, 0, { _ in }
            )
            if let keepAlive {
                CFRunLoopAddTimer(runLoop.getCFRunLoop(), keepAlive, CFRunLoopMode.defaultMode)
            }
            while true {
                RunLoop.current.run(mode: .default, before: .distantFuture)
            }
        }
        thread.name = "wm.ax-observer"
        thread.qualityOfService = .userInteractive
        thread.start()
        _ = ready.wait(timeout: .now() + 2)
        box.lock.lock()
        defer { box.lock.unlock() }
        if box.loop == nil {
            FileHandle.standardError.write("[wm] ax-observer thread failed to start; AX notifications are on the MAIN run loop\n".data(using: .utf8)!)
        }
        return box.loop ?? CFRunLoopGetMain()
    }()

    package func emit(_ event: PlatformEvent) {
        DispatchQueue.main.async { [weak self] in
            self?.inbox?.tell(event)
        }
    }

    package func start() {
        destroyTimersLock.lock()
        stopped = false
        forgottenPids.removeAll()
        destroyTimersLock.unlock()
        let systemWide = AXUIElementCreateSystemWide()
        var observer: AXObserver?
        if AXObserverCreate(getpid(), WindowObserver.callback, &observer) == .success, let observer {
            systemObserver = observer
            WindowObserver.register(self, observer: observer)
            AXObserverAddNotification(
                observer,
                systemWide,
                kAXFocusedApplicationChangedNotification,
                nil
            )
            CFRunLoopAddSource(
                WindowObserver.axRunLoop,
                AXObserverGetRunLoopSource(observer),
                .commonModes
            )
        }
        observeLaunches()
        observeSession()
    }

    package var registrationCount: Int {
        destroyTimersLock.lock()
        defer { destroyTimersLock.unlock() }
        return Self.counted(
            systemWide: systemObserver != nil, applications: observers.count, launches: launchObservers.count,
            sessions: sessionObservers.count, apps: appObservers.count, destroyProbes: destroyTimers.count
        )
    }

    /// The registrations of one read, each a thing `stop` removes.
    package static func counted(
        systemWide: Bool, applications: Int, launches: Int, sessions: Int, apps: Int, destroyProbes: Int
    ) -> Int {
        (systemWide ? 1 : 0) + applications + launches + sessions + apps + destroyProbes
    }

    package func stop() {
        let center = NSWorkspace.shared.notificationCenter
        for token in launchObservers { center.removeObserver(token) }
        for token in sessionObservers { center.removeObserver(token) }
        launchObservers.removeAll()
        sessionObservers.removeAll()
        for token in appObservers { NotificationCenter.default.removeObserver(token) }
        appObservers.removeAll()

        var leaving: [AXObserver] = []
        if let systemObserver {
            leaving.append(systemObserver)
            self.systemObserver = nil
        }
        leaving.append(contentsOf: observers.values)
        observers.removeAll()
        for observer in leaving {
            WindowObserver.unregister(observer)
        }
        if !leaving.isEmpty {
            let loop = WindowObserver.axRunLoop
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
                for observer in leaving {
                    CFRunLoopRemoveSource(loop, AXObserverGetRunLoopSource(observer), .commonModes)
                }
            }
            CFRunLoopWakeUp(loop)
        }

        destroyTimersLock.lock()
        stopped = true
        for timer in destroyTimers.values { timer.cancel() }
        destroyTimers.removeAll()
        destroyProbes.removeAll()
        forgottenPids.removeAll()
        destroyTimersLock.unlock()

        pendingAppPids.removeAll()
        pendingWindowIds.removeAll()
        observedWindowKinds.removeAll()
        observedPidWindows.removeAll()
        observedWindowPids.removeAll()
        appObservedKinds.removeAll()
        registrationFailures.removeAll()
        registrationNextAttemptAt.removeAll()
        windowRegistrationFailures.removeAll()
        windowRegistrationNextAttemptAt.removeAll()
        creationCacheLock.lock()
        recentCreated.removeAll()
        recentUnmanaged.removeAll()
        creationCacheLock.unlock()
        WindowClassification.clearProcessCache()
        DarwinWindowWriter.clearMainFallbackCache()
        inbox = nil
    }

    private var launchObservers: [NSObjectProtocol] = []
    private var sessionObservers: [NSObjectProtocol] = []
    private var appObservers: [NSObjectProtocol] = []

    /// The observer's one reference to the trace: the layer matrix counts each name a file
    /// gives the layer above, and this file's are held at its baseline.
    private func trace(_ message: @autoclosure () -> String) {
        Trace.log(message())
    }

    private func observeSession() {
        let center = NSWorkspace.shared.notificationCenter
        let names: [(Notification.Name, PlatformEvent)] = [
            (NSWorkspace.willSleepNotification, .willSleep),
            (NSWorkspace.didWakeNotification, .didWake),
            (NSWorkspace.screensDidSleepNotification, .screensDidSleep),
            (NSWorkspace.screensDidWakeNotification, .screensDidWake),
            (NSWorkspace.willPowerOffNotification, .willPowerOff),
            (NSWorkspace.sessionDidBecomeActiveNotification, .sessionDidBecomeActive),
            (NSWorkspace.sessionDidResignActiveNotification, .sessionDidResignActive),
        ]
        for (name, event) in names {
            sessionObservers.append(center.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                DarwinPlatform.invalidateSessionMemo()
                AXKernel.invalidateOnScreenWindowListCache()
                self?.emit(event)
            })
        }
        sessionObservers.append(center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            SpaceSight.invalidateSnapshotMemo()
            AXKernel.invalidateOnScreenWindowListCache()
            self?.emit(.activeSpaceDidChange)
        })
        appObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            AXKernel.invalidateOnScreenWindowListCache()
            self?.emit(.screensDidChange)
        })
    }

    private func observeLaunches() {
        let center = NSWorkspace.shared.notificationCenter
        launchObservers.append(center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                app.processIdentifier != getpid()
            else { return }
            let pid = app.processIdentifier
            self?.ensureAppObserved(pid: pid, appElement: WindowElements.applicationElement(pid: pid))
            self?.emit(.applicationLaunched(pid))
        })
        launchObservers.append(center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.forgetApp(pid: app.processIdentifier)
        })
        launchObservers.append(center.addObserver(
            forName: NSWorkspace.didHideApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let pid = WindowObserver.applicationPID(note) else { return }
            self?.emit(.appHidden(pid))
        })
        launchObservers.append(center.addObserver(
            forName: NSWorkspace.didUnhideApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let pid = WindowObserver.applicationPID(note) else { return }
            self?.emit(.appShown(pid))
        })
        launchObservers.append(center.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let pid = WindowObserver.applicationPID(note) else { return }
            self?.emit(.appDeactivated(pid))
        })
    }

    static func applicationPID(_ note: Notification) -> pid_t? {
        (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
            .processIdentifier
    }

    package func rearmApp(pid: pid_t) {
        guard let observer = observers[pid], !pendingAppPids.contains(pid) else { return }
        guard CFAbsoluteTimeGetCurrent() >= registrationNextAttemptAt[pid] ?? 0 else { return }
        let appElement = WindowElements.applicationElement(pid: pid)
        appObservedKinds[pid] = nil
        pendingAppPids.insert(pid)
        ApplicationLane.of(pid: pid).async { [weak self] in
            var succeeded: Set<String> = []
            var failures = 0
            for name in WindowObserver.appNotificationNames {
                AXObserverRemoveNotification(observer, appElement, name as CFString)
                if Self.settled(AXObserverAddNotification(observer, appElement, name as CFString, nil)) {
                    succeeded.insert(name)
                } else {
                    failures += 1
                }
            }
            DispatchQueue.main.async {
                guard let self, self.observers[pid] === observer else { return }
                self.pendingAppPids.remove(pid)
                self.commitAppRegistration(pid: pid, succeeded: succeeded, failures: failures)
            }
        }
    }

    private func forgetApp(pid: pid_t) {
        destroyTimersLock.lock()
        forgottenPids.insert(pid)
        destroyTimersLock.unlock()
        WindowElements.shared.forget(pid: pid)
        WindowClassification.forgetProcess(pid: pid)
        DarwinWindowWriter.forgetProcess(pid: pid)
        creationCacheLock.lock()
        if !recentCreated.isEmpty { recentCreated = recentCreated.filter { $0.value.pid != pid } }
        if !recentUnmanaged.isEmpty { recentUnmanaged = recentUnmanaged.filter { $0.value.pid != pid } }
        creationCacheLock.unlock()
        pendingAppPids.remove(pid)
        appObservedKinds[pid] = nil
        registrationFailures[pid] = nil
        registrationNextAttemptAt[pid] = nil
        for id in observedPidWindows.removeValue(forKey: pid) ?? [] {
            pendingWindowIds.remove(id)
            observedWindowKinds[id] = nil
            observedWindowPids[id]?.removeAll { $0 == pid }
            if observedWindowPids[id]?.isEmpty == true { observedWindowPids[id] = nil }
            windowRegistrationFailures[id] = nil
            windowRegistrationNextAttemptAt[id] = nil
            endDestroyProbe(id)
        }
        emit(.applicationTerminated(pid))
        ApplicationLane.retire(pid: pid)
        guard let observer = observers.removeValue(forKey: pid) else { return }
        WindowObserver.unregister(observer)
        let loop = WindowObserver.axRunLoop
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
            CFRunLoopRemoveSource(loop, AXObserverGetRunLoopSource(observer), .commonModes)
        }
        CFRunLoopWakeUp(loop)
    }

    package static let windowNotificationNames: [String] = [
        kAXUIElementDestroyedNotification as String,
        kAXMovedNotification as String,
        kAXResizedNotification as String,
        kAXWindowMiniaturizedNotification as String,
        kAXWindowDeminiaturizedNotification as String,
        kAXTitleChangedNotification as String,
        kAXWindowMovedNotification as String,
        kAXWindowResizedNotification as String,
    ]

    package static func windowNotificationEvent(
        notification: String,
        id: WindowId,
        echo: (WindowId) -> Bool
    ) -> PlatformEvent? {
        switch notification {
        case kAXWindowMiniaturizedNotification:
            return .minimized(id)
        case kAXWindowDeminiaturizedNotification:
            return .deminiaturized(id)
        case kAXTitleChangedNotification:
            return .titleChanged(id)
        case kAXWindowMovedNotification, kAXMovedNotification:
            return echo(id) ? nil : .moved(id)
        case kAXWindowResizedNotification, kAXResizedNotification:
            return echo(id) ? nil : .resized(id)
        default:
            return nil
        }
    }

    package static let appNotificationNames: [String] = [
        kAXWindowCreatedNotification as String,
        kAXFocusedWindowChangedNotification as String,
        kAXMainWindowChangedNotification as String,
        kAXApplicationActivatedNotification as String,
        kAXApplicationDeactivatedNotification as String,
        kAXApplicationHiddenNotification as String,
        kAXApplicationShownNotification as String,
        kAXSheetCreatedNotification as String,
        kAXDrawerCreatedNotification as String,
    ]

    /// `success`, and the two answers that leave nothing to retry: the observer is registered for
    /// the notification already, or the element does not support it.
    package static func settled(_ answer: AXError) -> Bool {
        answer == .success || answer == .notificationAlreadyRegistered || answer == .notificationUnsupported
    }

    package static func missingAppNotifications(registered: Set<String>) -> [String] {
        appNotificationNames.filter { !registered.contains($0) }
    }

    package static func appNotificationEvent(
        notification: String,
        windowID: () -> WindowId?,
        pid: pid_t
    ) -> PlatformEvent? {
        switch notification {
        case kAXFocusedWindowChangedNotification:
            return windowID().map { .focused($0, pid) }
        case kAXMainWindowChangedNotification:
            return windowID().map { .mainChanged($0, pid) }
        case kAXApplicationActivatedNotification:
            return .appActivated(pid)
        case kAXApplicationDeactivatedNotification:
            return .appDeactivated(pid)
        case kAXApplicationHiddenNotification:
            return .appHidden(pid)
        case kAXApplicationShownNotification:
            return .appShown(pid)
        default:
            return nil
        }
    }

    /// The observed applications that are no longer running, the daemon's own aside. NSWorkspace
    /// tells nothing of agent-policy applications, so without this their observer, lane and
    /// bookkeeping would stay for the daemon's life (v-discovery-report.md, U5).
    package static func deadObservedApplications(observed: Set<pid_t>, running: Set<pid_t>) -> Set<pid_t> {
        observed.subtracting(running).subtracting([getpid()])
    }

    /// Filters `observed` down to PIDs that are no longer alive according to `isAlive`, never
    /// including our own process. Checking only our observed PIDs (typically 5-20) via `kill(pid, 0)`
    /// avoids a ~10 ms synchronous `NSWorkspace.shared.runningApplications` LaunchServices IPC on
    /// the main thread during every reconcile.
    package static func deadObservedApplications(
        observed: Set<pid_t>,
        isAlive: (pid_t) -> Bool
    ) -> Set<pid_t> {
        let own = getpid()
        var dead: Set<pid_t> = []
        for pid in observed where pid != own {
            if !isAlive(pid) { dead.insert(pid) }
        }
        return dead
    }

    package static func isProcessAlive(_ pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        if Darwin.kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    private func forgetDeadApplications() {
        guard !observers.isEmpty else { return }
        for pid in Self.deadObservedApplications(observed: Set(observers.keys), isAlive: Self.isProcessAlive) {
            forgetApp(pid: pid)
        }
    }

    /// Dead applications are forgotten at most this often; normal applications already report
    /// termination immediately via `didTerminateApplicationNotification`, so this sweep only reaps
    /// agent-policy processes that exit silently.
    private static let pruneInterval: CFTimeInterval = 10
    private var lastPruneAt: CFTimeInterval = 0

    package func needsObservationSweep(at now: CFAbsoluteTime) -> Bool {
        if !observers.isEmpty && now - lastPruneAt >= Self.pruneInterval {
            return true
        }
        for pid in observers.keys {
            if (appObservedKinds[pid]?.count ?? 0) < Self.appNotificationNames.count,
                !pendingAppPids.contains(pid),
                now >= (registrationNextAttemptAt[pid] ?? 0)
            {
                return true
            }
        }
        for id in observedWindowPids.keys {
            if (observedWindowKinds[id]?.count ?? 0) < Self.windowNotificationNames.count,
                !pendingWindowIds.contains(id),
                now >= (windowRegistrationNextAttemptAt[id] ?? 0)
            {
                return true
            }
        }
        return false
    }

    private func isRegistrationActive(pid: pid_t) -> Bool {
        destroyTimersLock.lock()
        let active = !stopped && !forgottenPids.contains(pid)
        destroyTimersLock.unlock()
        return active
    }

    package func observeApplication(_ pid: pid_t, windowIDs: [WindowId]) {
        let t0 = CFAbsoluteTimeGetCurrent()
        destroyTimersLock.lock()
        forgottenPids.remove(pid)
        destroyTimersLock.unlock()
        if t0 - lastPruneAt >= Self.pruneInterval {
            lastPruneAt = t0
            forgetDeadApplications()
        }
        let tPrune = CFAbsoluteTimeGetCurrent()
        guard !windowIDs.isEmpty else { return }
        let appAlreadyComplete = observers[pid] != nil
            && (appObservedKinds[pid]?.count ?? 0) == Self.appNotificationNames.count
        if !appAlreadyComplete {
            ensureAppObserved(pid: pid, appElement: WindowElements.applicationElement(pid: pid))
        }
        let tApp = CFAbsoluteTimeGetCurrent()
        guard let observer = observers[pid] else { return }

        for id in windowIDs {
            let registered = observedWindowKinds[id] ?? []
            if registered.count == Self.windowNotificationNames.count { continue }
            let missing = Self.windowNotificationNames.filter { !registered.contains($0) }
            guard !missing.isEmpty, !pendingWindowIds.contains(id),
                t0 >= (windowRegistrationNextAttemptAt[id] ?? 0) else { continue }
            let refcon = UnsafeMutableRawPointer(bitPattern: UInt(truncatingIfNeeded: id))
            pendingWindowIds.insert(id)
            if observedPidWindows[pid, default: []].insert(id).inserted {
                observedWindowPids[id, default: []].append(pid)
            }
            ApplicationLane.of(pid: pid).async { [weak self] in
                guard let self, self.isRegistrationActive(pid: pid) else { return }
                guard let element = WindowElements.shared.element(windowID: id, pid: pid) else {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        let current = self.observers[pid] === observer
                        let wasPending = self.pendingWindowIds.remove(id) != nil
                        guard current, wasPending else { return }
                        self.commitWindowRegistration(id, succeeded: [], failures: missing.count)
                    }
                    return
                }
                var succeeded: Set<String> = []
                for name in missing {
                    guard self.isRegistrationActive(pid: pid) else { return }
                    if Self.settled(AXObserverAddNotification(observer, element, name as CFString, refcon)) {
                        succeeded.insert(name)
                    }
                }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let current = self.observers[pid] === observer
                    let wasPending = self.pendingWindowIds.remove(id) != nil
                    guard current, wasPending else { return }
                    self.commitWindowRegistration(
                        id, succeeded: succeeded, failures: missing.count - succeeded.count)
                    if !succeeded.isEmpty {
                        self.observedWindowKinds[id, default: []].formUnion(succeeded)
                    }
                }
            }
        }
        let tEnd = CFAbsoluteTimeGetCurrent()
        if tEnd - t0 > 0.002 {
            trace(
                "observe slow pid=\(pid) windows=\(windowIDs.count) total=\(Trace.ms(t0, tEnd))"
                    + " prune=\(Trace.ms(t0, tPrune)) app=\(Trace.ms(tPrune, tApp)) win=\(Trace.ms(tApp, tEnd))"
            )
        }
    }

    func ensureAppObserved(pid: pid_t, appElement: AXUIElement) {
        if observers[pid] == nil {
            var observer: AXObserver?
            if AXObserverCreate(pid, WindowObserver.callback, &observer) == .success, let observer {
                observers[pid] = observer
                WindowObserver.register(self, observer: observer)
                CFRunLoopAddSource(
                    WindowObserver.axRunLoop,
                    AXObserverGetRunLoopSource(observer),
                    .commonModes
                )
            }
        }
        let registeredApp = appObservedKinds[pid] ?? []
        if registeredApp.count == Self.appNotificationNames.count { return }
        let missing = Self.missingAppNotifications(registered: registeredApp)
        guard let observer = observers[pid],
            !pendingAppPids.contains(pid),
            CFAbsoluteTimeGetCurrent() >= (registrationNextAttemptAt[pid] ?? 0),
            !missing.isEmpty
        else { return }
        pendingAppPids.insert(pid)
        ApplicationLane.of(pid: pid).async { [weak self] in
            guard let self, self.isRegistrationActive(pid: pid) else { return }
            var succeeded: Set<String> = []
            var failures = 0
            for name in missing {
                guard self.isRegistrationActive(pid: pid) else { return }
                if Self.settled(AXObserverAddNotification(observer, appElement, name as CFString, nil)) {
                    succeeded.insert(name)
                } else {
                    failures += 1
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self,
                    self.observers[pid] === observer
                else {
                    self?.pendingAppPids.remove(pid)
                    return
                }
                self.pendingAppPids.remove(pid)
                self.commitAppRegistration(pid: pid, succeeded: succeeded, failures: failures)
            }
        }
    }

    private func commitAppRegistration(pid: pid_t, succeeded: Set<String>, failures: Int) {
        if !succeeded.isEmpty {
            appObservedKinds[pid, default: []].formUnion(succeeded)
        }
        if failures == 0 {
            registrationFailures[pid] = nil
            registrationNextAttemptAt[pid] = nil
            return
        }
        let failureCount = (registrationFailures[pid] ?? 0) + 1
        registrationFailures[pid] = failureCount
        registrationNextAttemptAt[pid] = CFAbsoluteTimeGetCurrent()
            + WindowObserver.registrationRetryDelay(afterFailures: failureCount)
        trace(
            "observer add failed pid=\(pid) ok=\(succeeded.count) failed=\(failures) "
                + "retry=\(String(format: "%.1fs", WindowObserver.registrationRetryDelay(afterFailures: failureCount)))"
        )
    }

    private func commitWindowRegistration(_ id: WindowId, succeeded: Set<String>, failures: Int) {
        if failures == 0 {
            windowRegistrationFailures[id] = nil
            windowRegistrationNextAttemptAt[id] = nil
            return
        }
        let failureCount = (windowRegistrationFailures[id] ?? 0) + 1
        windowRegistrationFailures[id] = failureCount
        windowRegistrationNextAttemptAt[id] = CFAbsoluteTimeGetCurrent()
            + WindowObserver.registrationRetryDelay(afterFailures: failureCount)
        trace(
            "observer window add failed id=\(id) ok=\(succeeded.count) failed=\(failures) "
                + "retry=\(String(format: "%.1fs", WindowObserver.registrationRetryDelay(afterFailures: failureCount)))"
        )
    }

    private func handleSystemNotification(element: AXUIElement) {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        emit(.focusedAppChanged(pid))
    }

    package func handle(appNotification notification: String, element: AXUIElement) {
        handleAppNotification(element: element, notification: notification as NSString)
    }

    private func handleAppNotification(element: AXUIElement, notification: NSString) {
        let name = notification as String
        if name == kAXWindowCreatedNotification || name == kAXSheetCreatedNotification
            || name == kAXDrawerCreatedNotification
        {
            // The run loop reads the notifications of every application (Dec 18): the created
            // element is classified on its own application's lane (Dec 19), where its retries run,
            // so a slow application's answers delay its own window alone. An element that names
            // no application shares the lane of pid 0.
            var pid: pid_t = 0
            AXUIElementGetPid(element, &pid)
            let lane = ApplicationLane.of(pid: pid)
            lane.async { [weak self] in self?.emitCreated(from: element, on: lane) }
            return
        }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        if name == kAXFocusedWindowChangedNotification || name == kAXMainWindowChangedNotification {
            let lane = ApplicationLane.of(pid: pid)
            lane.async { [weak self] in
                guard let self else { return }
                AXKernel.applyMessagingTimeout(
                    element, seconds: InteractionLatencyPolicy.axMessagingTimeoutSeconds
                )
                self.handleFocusOrMainNotification(name: name, element: element, pid: pid)
            }
            return
        }
        if let event = WindowObserver.appNotificationEvent(
            notification: name,
            windowID: { AXKernel.windowIDIfWindow(element) },
            pid: pid
        ) {
            emit(event)
        }
    }

    private let creationCacheLock = NSLock()
    private var recentCreated: [WindowId: (pid: pid_t, at: CFAbsoluteTime)] = [:]
    private var recentUnmanaged: [WindowId: (pid: pid_t, at: CFAbsoluteTime)] = [:]
    private static let recentCreatedTTL: CFTimeInterval = 1.0
    private static let recentUnmanagedTTL: CFTimeInterval = 2.0

    private func wasRecentlyCreated(_ id: WindowId, pid: pid_t, now: CFAbsoluteTime) -> Bool {
        creationCacheLock.lock()
        defer { creationCacheLock.unlock() }
        guard let entry = recentCreated[id], entry.pid == pid else { return false }
        if now - entry.at < Self.recentCreatedTTL { return true }
        recentCreated[id] = nil
        return false
    }

    private func noteRecentlyCreated(_ id: WindowId, pid: pid_t, now: CFAbsoluteTime) {
        creationCacheLock.lock()
        if recentCreated.count >= 256 { recentCreated.removeAll(keepingCapacity: true) }
        recentCreated[id] = (pid: pid, at: now)
        recentUnmanaged[id] = nil
        creationCacheLock.unlock()
    }

    private func isRecentlyUnmanaged(_ id: WindowId, pid: pid_t, now: CFAbsoluteTime) -> Bool {
        creationCacheLock.lock()
        defer { creationCacheLock.unlock() }
        guard let entry = recentUnmanaged[id], entry.pid == pid else { return false }
        if now - entry.at < Self.recentUnmanagedTTL { return true }
        recentUnmanaged[id] = nil
        return false
    }

    private func noteRecentlyUnmanaged(_ id: WindowId, pid: pid_t, now: CFAbsoluteTime) {
        creationCacheLock.lock()
        if recentUnmanaged.count >= 256 { recentUnmanaged.removeAll(keepingCapacity: true) }
        recentUnmanaged[id] = (pid: pid, at: now)
        creationCacheLock.unlock()
    }

    private func handleFocusOrMainNotification(name: String, element: AXUIElement, pid: pid_t) {
        let isFocus = name == kAXFocusedWindowChangedNotification
        if let id = AXKernel.windowID(element) {
            if WindowElements.shared.cached(windowID: id, pid: pid) != nil {
                emit(isFocus ? .focused(id, pid) : .mainChanged(id, pid))
                return
            }
            if pid > 0, pid != getpid() {
                let now = CFAbsoluteTimeGetCurrent()
                if isRecentlyUnmanaged(id, pid: pid, now: now) {
                    return
                }
                if wasRecentlyCreated(id, pid: pid, now: now) {
                    emit(isFocus ? .focused(id, pid) : .mainChanged(id, pid))
                    return
                }
                switch WindowClassification.classifyCreated(element, knownID: id) {
                case .draft(let draft):
                    noteRecentlyCreated(draft.windowID, pid: draft.pid, now: CFAbsoluteTimeGetCurrent())
                    trace("created focus-path id=\(draft.windowID) pid=\(draft.pid)")
                    let followUp: PlatformEvent = isFocus
                        ? .focused(draft.windowID, pid) : .mainChanged(draft.windowID, pid)
                    DispatchQueue.main.async { [weak self] in
                        guard let inbox = self?.inbox else { return }
                        inbox.tell(.created(draft.windowID, draft: draft))
                        inbox.tell(followUp)
                    }
                    return
                case .unmanaged:
                    noteRecentlyUnmanaged(id, pid: pid, now: CFAbsoluteTimeGetCurrent())
                    return
                case .warmup:
                    break
                }
            }
        }
        if let event = WindowObserver.appNotificationEvent(
            notification: name,
            windowID: { AXKernel.windowIDIfWindow(element) },
            pid: pid
        ) {
            emit(event)
        }
    }

    #if DEBUG
    /// Asked of a created element in a suite in place of the AX reads; answers that the element is unmanaged.
    package nonisolated(unsafe) static var createdUnmanaged: ((AXUIElement) -> Bool)?
    #endif

    private func emitCreated(from element: AXUIElement, on lane: ApplicationLane, attempt: Int = 0) {
        let receivedAt = CFAbsoluteTimeGetCurrent()
        var knownID: WindowId?
        var knownPID: pid_t = 0
        #if DEBUG
        let useHook = WindowObserver.createdUnmanaged != nil
        #else
        let useHook = false
        #endif
        if !useHook {
            AXUIElementGetPid(element, &knownPID)
            if knownPID > 0, let id = AXKernel.windowID(element) {
                knownID = id
                if attempt == 0, wasRecentlyCreated(id, pid: knownPID, now: receivedAt) {
                    return
                }
            }
        }
        #if DEBUG
        if WindowObserver.createdUnmanaged?(element) == true {
            if let knownID, knownPID > 0 {
                noteRecentlyUnmanaged(knownID, pid: knownPID, now: CFAbsoluteTimeGetCurrent())
            }
            return
        }
        #endif
        switch WindowClassification.precheckCreated(element, knownID: knownID) {
        case .unmanaged(let id, let pid):
            let resolvedID = id ?? knownID
            let resolvedPID = pid > 0 ? pid : knownPID
            if let resolvedID, resolvedPID > 0 {
                noteRecentlyUnmanaged(resolvedID, pid: resolvedPID, now: CFAbsoluteTimeGetCurrent())
            }
        case .warmup:
            handleCreatedWarmup(element: element, on: lane, attempt: attempt)
        case .ready(let precheck):
            // Query WindowServer off the application's serial lane so a 500 ms WindowServer fence
            // cannot stall focus changes or frame writes for other windows of the same app.
            Self.windowInfoQueue.async { [weak self] in
                guard let self else { return }
                let info = AXKernel.windowServerInfo(precheck.windowID)
                if let info,
                    WindowClassification.creationReadiness(subrole: precheck.subrole, frame: info.bounds),
                    WindowClassification.fastPathTiled(subrole: precheck.subrole, layer: info.layer)
                {
                    let outcome = WindowClassification.finishCreated(element, precheck: precheck, info: info)
                    self.completeCreated(outcome, element: element, knownID: precheck.windowID, knownPID: precheck.pid, receivedAt: receivedAt, on: lane, attempt: attempt)
                    return
                }
                lane.async { [weak self] in
                    guard let self else { return }
                    let outcome = WindowClassification.finishCreated(element, precheck: precheck, info: info)
                    self.completeCreated(outcome, element: element, knownID: precheck.windowID, knownPID: precheck.pid, receivedAt: receivedAt, on: lane, attempt: attempt)
                }
            }
        }
    }

    private func completeCreated(
        _ outcome: WindowClassification.CreatedWindowOutcome,
        element: AXUIElement,
        knownID: WindowId?,
        knownPID: pid_t,
        receivedAt: CFAbsoluteTime,
        on lane: ApplicationLane,
        attempt: Int
    ) {
        switch outcome {
        case .draft(let draft):
            noteRecentlyCreated(draft.windowID, pid: draft.pid, now: CFAbsoluteTimeGetCurrent())
            trace(
                "created notify id=\(draft.windowID) pid=\(draft.pid) subrole-classified gate-reads=\(Trace.ms(receivedAt))"
            )
            emit(.created(draft.windowID, draft: draft))
        case .unmanaged:
            if let knownID, knownPID > 0 {
                noteRecentlyUnmanaged(knownID, pid: knownPID, now: CFAbsoluteTimeGetCurrent())
            }
        case .warmup:
            handleCreatedWarmup(element: element, on: lane, attempt: attempt)
        }
    }

    private func handleCreatedWarmup(element: AXUIElement, on lane: ApplicationLane, attempt: Int) {
        guard let delay = InteractionLatencyPolicy.warmupRetryDelay(afterAttempt: attempt) else {
            guard let id = AXKernel.windowIDIfWindow(element) else {
                trace("created unclassifiable (role read failed after ladder)")
                return
            }
            trace("created warmup exhausted id=\(id) → engine fallback")
            emit(.created(id, draft: nil))
            return
        }
        lane.asyncAfter(deadline: .now() + delay, execute: DispatchWorkItem { [weak self] in
            self?.emitCreated(from: element, on: lane, attempt: attempt + 1)
        })
    }

    private func handleWindowNotification(id: WindowId, notification: NSString, element: AXUIElement) {
        if notification.isEqual(to: kAXUIElementDestroyedNotification as String) {
            var ownerPID: pid_t = -1
            AXUIElementGetPid(element, &ownerPID)
            scheduleDestroyCheck(id, ownerPID: ownerPID)
            return
        }
        if let event = WindowObserver.windowNotificationEvent(
            notification: notification as String,
            id: id,
            echo: { self.inbox?.isWriteEcho($0) ?? false }
        ) {
            emit(event)
        }
    }

    private func scheduleDestroyCheck(_ id: WindowId, ownerPID: pid_t) {
        trace("destroy notify id=\(id) pid=\(ownerPID)")
        let token = UUID()
        destroyTimersLock.lock()
        guard !stopped, ownerPID <= 0 || !forgottenPids.contains(ownerPID) else {
            destroyTimersLock.unlock()
            return
        }
        destroyTimers[id]?.cancel()
        destroyTimers[id] = nil
        destroyProbes[id] = token
        destroyTimersLock.unlock()
        WindowObserver.probeQueue.async { [weak self] in
            self?.probeDestroy(id, attempt: 0, ownerPID: ownerPID, token: token)
        }
    }

    /// Ends the destroy check of a window: its timer is cancelled and a check in flight ends
    /// when it comes back.
    private func endDestroyProbe(_ id: WindowId) {
        destroyTimersLock.lock()
        if !destroyTimers.isEmpty {
            destroyTimers.removeValue(forKey: id)?.cancel()
        }
        if !destroyProbes.isEmpty {
            destroyProbes[id] = nil
        }
        destroyTimersLock.unlock()
    }

    private func probeDestroy(_ id: WindowId, attempt: Int, ownerPID: pid_t, token: UUID) {
        destroyTimersLock.lock()
        let current = destroyProbes[id] == token
        destroyTimersLock.unlock()
        // Silent: the window was forgotten or the observer stopped meanwhile, and a line here
        // would be the file's one reference to the trace past the layer matrix's count.
        guard current else { return }
        let listedOwnerPID = AXKernel.windowServerInfo(id)?.ownerPID
        if Self.destroyProbeOutcome(listedOwnerPID: listedOwnerPID, destroyedOwnerPID: ownerPID) == .confirmedClose {
            let idReused = listedOwnerPID != nil && ownerPID >= 0 && listedOwnerPID != ownerPID
            trace("destroy confirmed id=\(id) attempt=\(attempt) reused=\(idReused)")
            endDestroyProbe(id)
            self.emit(.windowGoneVerified(id, listedOwnerPID: listedOwnerPID))
            return
        }
        guard let delay = InteractionLatencyPolicy.destroyRecheckDelay(afterAttempt: attempt) else {
            trace("destroy spurious id=\(id) (window alive after ladder)")
            endDestroyProbe(id)
            return
        }
        destroyTimersLock.lock()
        guard destroyProbes[id] == token else {
            destroyTimersLock.unlock()
            return
        }
        destroyTimers[id]?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: WindowObserver.probeQueue)
        timer.schedule(deadline: .now() + delay)
        timer.setEventHandler { [weak self] in
            self?.probeDestroy(id, attempt: attempt + 1, ownerPID: ownerPID, token: token)
        }
        destroyTimers[id] = timer
        timer.resume()
        destroyTimersLock.unlock()
    }

    package func forget(window id: WindowId) {
        WindowElements.shared.forget(window: id)
        creationCacheLock.lock()
        recentCreated[id] = nil
        recentUnmanaged[id] = nil
        creationCacheLock.unlock()
        if !pendingWindowIds.isEmpty { pendingWindowIds.remove(id) }
        if !observedWindowKinds.isEmpty { observedWindowKinds[id] = nil }
        if !windowRegistrationFailures.isEmpty { windowRegistrationFailures[id] = nil }
        if !windowRegistrationNextAttemptAt.isEmpty { windowRegistrationNextAttemptAt[id] = nil }
        if let pids = observedWindowPids.removeValue(forKey: id) {
            for pid in pids {
                observedPidWindows[pid]?.remove(id)
            }
        }
        endDestroyProbe(id)
    }
}

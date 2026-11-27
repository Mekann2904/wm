import AppKit
import ApplicationServices
import Foundation

let kAXFocusedApplicationChangedNotification = "AXFocusedApplicationChanged" as CFString

public enum WindowEvent {
    case created(WindowId, draft: NewWindowDraft?)
    case destroyed(WindowId)
    case focused(WindowId)
    case moved(WindowId)
    case resized(WindowId)
    case focusedAppChanged(pid_t)
    case minimized(WindowId)
    case deminiaturized(WindowId)
    case titleChanged(WindowId)
}

public final class WindowObserver {
    private var handlers: [(WindowEvent) -> Void] = []
    private let handlersLock = NSLock()
    private var observers: [pid_t: AXObserver] = [:]
    private var observedWindowKinds: [WindowId: Set<String>] = [:]
    private var observedPidWindows: [pid_t: Set<WindowId>] = [:]
    private var createdObserved: Set<pid_t> = []
    private var focusedObserved: Set<pid_t> = []
    private var registrationFailures: [pid_t: Int] = [:]
    private var registrationNextAttemptAt: [pid_t: CFAbsoluteTime] = [:]
    static func registrationRetryDelay(afterFailures failures: Int) -> CFTimeInterval {
        guard failures > 0 else { return 0 }
        return min(30, 2 * pow(2, Double(failures - 1)))
    }
    private var pendingAppPids: Set<pid_t> = []
    private var pendingWindowIds: Set<WindowId> = []
    private var systemObserver: AXObserver?
    private var destroyTimers: [WindowId: DispatchSourceTimer] = [:]
    private let destroyTimersLock = NSLock()

    enum DestroyProbeOutcome {
        case confirmedClose
        case stillListed
    }

    static func destroyProbeOutcome(listedOwnerPID: pid_t?, destroyedOwnerPID: pid_t) -> DestroyProbeOutcome {
        guard let listedOwnerPID else { return .confirmedClose }
        guard destroyedOwnerPID >= 0 else { return .stillListed }
        return listedOwnerPID == destroyedOwnerPID ? .stillListed : .confirmedClose
    }

    private static let probeQueue = DispatchQueue(
        label: "mac-overflow-overview.window-probe", qos: .userInteractive
    )

    public var echoCheck: ((WindowId) -> Bool)?

    public var destroyCheck: ((WindowId) -> Void)?

    public var onAppLaunched: ((pid_t) -> Void)?
    public var onAppTerminated: ((pid_t) -> Void)?

    public init() {}

    private static let registryLock = NSLock()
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

        if name.isEqual(to: kAXFocusedApplicationChangedNotification as String) {
            owner.handleSystemNotification(element: element)
            return
        }

        if let refcon {
            let id = WindowId(Int(bitPattern: refcon))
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
        thread.name = "mac-overflow-overview.ax-observer"
        thread.start()
        _ = ready.wait(timeout: .now() + 2)
        box.lock.lock()
        defer { box.lock.unlock() }
        if box.loop == nil {
            FileHandle.standardError.write("[mac-overflow-overview] ax-observer thread failed to start; AX notifications are on the MAIN run loop\n".data(using: .utf8)!)
        }
        return box.loop ?? CFRunLoopGetMain()
    }()

    public func addHandler(_ handler: @escaping (WindowEvent) -> Void) {
        handlersLock.lock()
        handlers.append(handler)
        handlersLock.unlock()
    }

    private func emit(_ event: WindowEvent) {
        handlersLock.lock()
        let currentHandlers = handlers
        handlersLock.unlock()
        DispatchQueue.main.async {
            for handler in currentHandlers {
                handler(event)
            }
        }
    }

    public func start() {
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
    }

    private var launchObservers: [NSObjectProtocol] = []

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
            let appElement = AXUIElementCreateApplication(pid)
            AXKernel.applyMessagingTimeout(appElement)
            self?.ensureAppObserved(pid: pid, appElement: appElement)
            self?.onAppLaunched?(pid)
        })
        launchObservers.append(center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.forgetApp(pid: app.processIdentifier)
        })
    }

    func rearmApp(pid: pid_t) {
        guard let observer = observers[pid], !pendingAppPids.contains(pid) else { return }
        guard CFAbsoluteTimeGetCurrent() >= registrationNextAttemptAt[pid] ?? 0 else { return }
        let appElement = AXUIElementCreateApplication(pid)
        AXKernel.applyMessagingTimeout(appElement)
        createdObserved.remove(pid)
        focusedObserved.remove(pid)
        pendingAppPids.insert(pid)
        AXKernel.lane(for: pid).async { [weak self] in
            AXObserverRemoveNotification(
                observer, appElement, kAXWindowCreatedNotification as CFString
            )
            AXObserverRemoveNotification(
                observer, appElement, kAXFocusedWindowChangedNotification as CFString
            )
            let created = AXObserverAddNotification(
                observer, appElement, kAXWindowCreatedNotification as CFString, nil
            )
            let focused = AXObserverAddNotification(
                observer, appElement, kAXFocusedWindowChangedNotification as CFString, nil
            )
            DispatchQueue.main.async {
                guard let self, self.observers[pid] === observer else { return }
                self.pendingAppPids.remove(pid)
                self.commitRegistration(
                    pid: pid, created: created, focused: focused, rearm: true
                )
            }
        }
    }

    private func forgetApp(pid: pid_t) {
        pendingAppPids.remove(pid)
        createdObserved.remove(pid)
        focusedObserved.remove(pid)
        registrationFailures[pid] = nil
        registrationNextAttemptAt[pid] = nil
        for id in observedPidWindows.removeValue(forKey: pid) ?? [] {
            pendingWindowIds.remove(id)
            observedWindowKinds[id] = nil
            destroyTimersLock.lock()
            destroyTimers[id]?.cancel()
            destroyTimers[id] = nil
            destroyTimersLock.unlock()
        }
        onAppTerminated?(pid)
        AXKernel.retireLane(for: pid)
        guard let observer = observers.removeValue(forKey: pid) else { return }
        WindowObserver.unregister(observer)
        let loop = WindowObserver.axRunLoop
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
            CFRunLoopRemoveSource(loop, AXObserverGetRunLoopSource(observer), .commonModes)
        }
        CFRunLoopWakeUp(loop)
    }

    static let windowNotificationNames: [String] = [
        kAXUIElementDestroyedNotification as String,
        kAXMovedNotification as String,
        kAXResizedNotification as String,
        kAXWindowMiniaturizedNotification as String,
        kAXWindowDeminiaturizedNotification as String,
        kAXTitleChangedNotification as String,
        kAXWindowMovedNotification as String,
        kAXWindowResizedNotification as String,
    ]

    static func windowNotificationEvent(
        notification: String,
        id: WindowId,
        echo: (WindowId) -> Bool
    ) -> WindowEvent? {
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

    public func observeApp(pid: pid_t, appElement: AXUIElement, windowIDs: [WindowId], catalog: WindowCatalog) {
        ensureAppObserved(pid: pid, appElement: appElement)
        guard let observer = observers[pid] else { return }

        for id in windowIDs {
            let registered = observedWindowKinds[id] ?? []
            let missing = Self.windowNotificationNames.filter { !registered.contains($0) }
            guard !missing.isEmpty, !pendingWindowIds.contains(id) else { continue }
            guard let record = catalog.records[id] else { continue }
            let refcon = UnsafeMutableRawPointer(bitPattern: Int(id))
            pendingWindowIds.insert(id)
            observedPidWindows[record.pid, default: []].insert(id)
            AXKernel.lane(for: record.pid).async { [weak self] in
                var succeeded: Set<String> = []
                for name in missing {
                    if AXObserverAddNotification(observer, record.element, name as CFString, refcon) == .success {
                        succeeded.insert(name)
                    }
                }
                DispatchQueue.main.async {
                    guard let self, self.pendingWindowIds.remove(id) != nil else { return }
                    guard !succeeded.isEmpty else { return }
                    self.observedWindowKinds[id] = registered.union(succeeded)
                }
            }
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
        let needsCreated = !createdObserved.contains(pid)
        let needsFocused = !focusedObserved.contains(pid)
        guard let observer = observers[pid],
            !pendingAppPids.contains(pid),
            CFAbsoluteTimeGetCurrent() >= (registrationNextAttemptAt[pid] ?? 0),
            needsCreated || needsFocused
        else { return }
        pendingAppPids.insert(pid)
        AXKernel.lane(for: pid).async { [weak self] in
            let created = needsCreated
                ? AXObserverAddNotification(
                    observer,
                    appElement,
                    kAXWindowCreatedNotification as CFString,
                    nil
                )
                : .success
            let focused = needsFocused
                ? AXObserverAddNotification(
                    observer,
                    appElement,
                    kAXFocusedWindowChangedNotification as CFString,
                    nil
                )
                : .success
            DispatchQueue.main.async {
                guard let self,
                    self.observers[pid] === observer
                else {
                    self?.pendingAppPids.remove(pid)
                    return
                }
                self.pendingAppPids.remove(pid)
                self.commitRegistration(pid: pid, created: created, focused: focused)
            }
        }
    }

    private func commitRegistration(
        pid: pid_t,
        created: AXError,
        focused: AXError,
        rearm: Bool = false
    ) {
        if created == .success { createdObserved.insert(pid) }
        else if rearm { createdObserved.remove(pid) }
        if focused == .success { focusedObserved.insert(pid) }
        else if rearm { focusedObserved.remove(pid) }
        if created == .success && focused == .success {
            registrationFailures[pid] = nil
            registrationNextAttemptAt[pid] = nil
            return
        }
        let failures = (registrationFailures[pid] ?? 0) + 1
        registrationFailures[pid] = failures
        registrationNextAttemptAt[pid] = CFAbsoluteTimeGetCurrent()
            + WindowObserver.registrationRetryDelay(afterFailures: failures)
        Trace.log(
            "observer add failed pid=\(pid) created=\(created.rawValue) focused=\(focused.rawValue) "
                + "retry=\(String(format: "%.1fs", WindowObserver.registrationRetryDelay(afterFailures: failures)))"
        )
    }

    private func handleSystemNotification(element: AXUIElement) {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        emit(.focusedAppChanged(pid))
    }

    private func handleAppNotification(element: AXUIElement, notification: NSString) {
        if notification.isEqual(to: kAXWindowCreatedNotification as String) {
            emitCreated(from: element)
        } else if notification.isEqual(to: kAXFocusedWindowChangedNotification as String) {
            if let id = AXKernel.windowIDIfWindow(element) {
                emit(.focused(id))
            }
        }
    }

    private func emitCreated(from element: AXUIElement, attempt: Int = 0) {
        let receivedAt = CFAbsoluteTimeGetCurrent()
        switch WindowCatalog.classifyCreated(element) {
        case .draft(let draft):
            Trace.log(
                "created notify id=\(draft.windowID) pid=\(draft.pid) subrole-classified gate-reads=\(Trace.ms(receivedAt))"
            )
            emit(.created(draft.windowID, draft: draft))
        case .unmanaged:
            break
        case .warmup:
            guard let delay = InteractionLatencyPolicy.warmupRetryDelay(afterAttempt: attempt) else {
                guard let id = AXKernel.windowIDIfWindow(element) else {
                    Trace.log("created unclassifiable (role read failed after ladder)")
                    return
                }
                Trace.log("created warmup exhausted id=\(id) → engine fallback")
                emit(.created(id, draft: nil))
                return
            }
            WindowObserver.probeQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.emitCreated(from: element, attempt: attempt + 1)
            }
        }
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
            echo: { self.echoCheck?($0) ?? false }
        ) {
            emit(event)
        }
    }

    private func scheduleDestroyCheck(_ id: WindowId, ownerPID: pid_t) {
        Trace.log("destroy notify id=\(id) pid=\(ownerPID)")
        WindowObserver.probeQueue.async { [weak self] in
            self?.probeDestroy(id, attempt: 0, ownerPID: ownerPID)
        }
    }

    private func probeDestroy(_ id: WindowId, attempt: Int, ownerPID: pid_t) {
        let listedOwnerPID = AXKernel.windowServerInfo(id)?.ownerPID
        if Self.destroyProbeOutcome(listedOwnerPID: listedOwnerPID, destroyedOwnerPID: ownerPID) == .confirmedClose {
            let idReused = listedOwnerPID != nil && ownerPID >= 0 && listedOwnerPID != ownerPID
            Trace.log("destroy confirmed id=\(id) attempt=\(attempt) reused=\(idReused)")
            destroyTimersLock.lock()
            destroyTimers[id]?.cancel()
            destroyTimers[id] = nil
            destroyTimersLock.unlock()
            DispatchQueue.main.async { [weak self] in
                self?.destroyCheck?(id)
            }
            return
        }
        guard let delay = InteractionLatencyPolicy.destroyRecheckDelay(afterAttempt: attempt) else {
            Trace.log("destroy spurious id=\(id) (window alive after ladder)")
            destroyTimersLock.lock()
            destroyTimers[id]?.cancel()
            destroyTimers[id] = nil
            destroyTimersLock.unlock()
            return
        }
        destroyTimersLock.lock()
        destroyTimers[id]?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: WindowObserver.probeQueue)
        timer.schedule(deadline: .now() + delay)
        timer.setEventHandler { [weak self] in
            self?.probeDestroy(id, attempt: attempt + 1, ownerPID: ownerPID)
        }
        destroyTimers[id] = timer
        destroyTimersLock.unlock()
        timer.resume()
    }

    public func forget(window id: WindowId) {
        pendingWindowIds.remove(id)
        observedWindowKinds[id] = nil
        for pid in observedPidWindows.keys {
            observedPidWindows[pid]?.remove(id)
        }
        destroyTimersLock.lock()
        destroyTimers[id]?.cancel()
        destroyTimers[id] = nil
        destroyTimersLock.unlock()
    }
}

import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import IOKit
import WmCore
import WmKernel

@_silgen_name("IOHIDSetModifierLockState")
private func ioHIDSetModifierLockState(
    _ handle: io_connect_t, _ selector: Int32, _ state: Bool
) -> kern_return_t

package final class InputController: InputExtensionClaiming {
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var mainStallObserver: CFRunLoopObserver?
    private var mainTurnStartedAt: CFAbsoluteTime = 0
    private var pointerTimer: Timer?
    private var pointerIdleTicks = 0
    private var expectedPointerInterval: TimeInterval? = 0.5
    private var lastTrackedPoint: Point?
    private var lastTrackedFocus: WindowId?
    private var lastTrackedLayoutGeneration: UInt = 0
    private var keyboardOwnsFocus = false
    private var optionTapTimer: Timer?
    private var tapRecovery = TapRecovery()
    private var previousTick: DispatchTime?
    private var optionWatch = OptionTapWatch()
    private var eisuHeld = false
    private var eisuPressedAt: CFAbsoluteTime?
    private var eisuChordUsed = false
    private var overviewZoneArmed = true
    /// The top-edge zone toggles the overview only while the kernel has an outlet to one; the
    /// daemon says so before the tap starts.
    package var overviewLinked = false
    private var systemGestureOverlayActive = false
    private var standaloneLauncherActive = false
    private var keyPanelInput: (any InputExtension)? { NSApp?.keyWindow?.delegate as? any InputExtension }
    private var launcherHoldsFocus: Bool {
        standaloneLauncherActive || keyPanelInput?.holdsFocus() == true || inputExtension?.holdsFocus() == true
    }

    package func noteFrontmostApplication(bundleIdentifier: String?, executableName: String?) {
        let wasOverlay = systemGestureOverlayActive
        let wasLauncher = standaloneLauncherActive
        systemGestureOverlayActive = bundleIdentifier == "com.apple.dock"
        standaloneLauncherActive = executableName == "mac-launcher"
        if (wasOverlay && !systemGestureOverlayActive) || (wasLauncher && !standaloneLauncherActive) {
            wakePointerTracking()
        }
    }
    private var activationObserver: NSObjectProtocol?
    package weak var engine: Engine?
    package var keyHandler: ((Ipc.Request) -> Void)?
    package var inputExtension: (any InputExtension)?
    package var keyMap = KeyMap(plugins: PluginChords())
    var holds = PluginHolds()

    public init() {}

    package func claim(inputExtension entry: any InputExtension) -> Bool {
        guard inputExtension == nil else {
            let line = "[wm] \(type(of: entry)) cannot claim the input extension; it has an owner\n"
            FileHandle.standardError.write(Data(line.utf8))
            return false
        }
        inputExtension = entry
        return true
    }

    /// Ends the claim of `entry` while it is the owner; false when another holds the extension.
    @discardableResult package func release(inputExtension entry: any InputExtension) -> Bool {
        guard inputExtension === entry else { return false }
        inputExtension = nil
        return true
    }

    static let eisuResendTag: Int64 = 0xEA150001

    package static func eisuDecision(
        keyDown: Bool,
        eisuHeld: Bool,
        flags: CGEventFlags,
        keyCode: UInt16,
        spec: PluginHoldSpec?
    ) -> (eisuHeld: Bool, consume: Bool, request: Ipc.Request?) {
        guard let spec else { return (false, false, nil) }
        if keyCode == spec.keyCode { return (keyDown, keyDown, nil) }
        guard eisuHeld, keyDown else { return (eisuHeld, false, nil) }
        let relevant: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        guard flags.intersection(relevant).isEmpty else { return (true, false, nil) }
        guard let request = spec.request(keyCode) else { return (true, false, nil) }
        return (true, true, request)
    }

    package static func eisuResendDecision(
        duration: Double?,
        chordUsed: Bool,
        window: Double
    ) -> Bool {
        guard let duration, !chordUsed, duration <= window else { return false }
        return true
    }

    static func resendEisuTap(keyCode: UInt16) {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return }
        source.userData = eisuResendTag
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        down?.post(tap: .cgSessionEventTap)
        up?.post(tap: .cgSessionEventTap)
    }

    static let capsLockKeyCode = UInt16(kVK_CapsLock)
    static let capsResendTag: Int64 = 0x6370_7332

    public static func capsCorrectionFlags(_ flags: CGEventFlags) -> CGEventFlags {
        flags.subtracting(.maskAlphaShift)
    }

    public static func capsLockDecision(chord: Ipc.Request?) -> (toggle: Bool, consume: Bool) {
        chord != nil ? (true, true) : (false, false)
    }

    package static func overviewZoneTransition(
        point: Point,
        monitorFrames: [Box],
        armed: Bool,
        active: Bool = true,
        width: Double = 600,
        margin: Double = 8
    ) -> (armed: Bool, trigger: Bool) {
        guard active else { return (true, false) }
        let halfWidth = width / 2
        var inside = false
        for frame in monitorFrames {
            let centerX = frame.x + frame.width / 2
            if point.x >= centerX - halfWidth
                && point.x < centerX + halfWidth
                && point.y >= frame.y + frame.height - margin
                && point.y < frame.y + frame.height
            {
                inside = true
                break
            }
        }
        if armed && inside { return (false, true) }
        if !inside { return (true, false) }
        return (false, false)
    }

    /// Whether the zone's trigger reaches the overview: only while the kernel has an outlet
    /// to one. The zone arms the same either way.
    package static func overviewZoneAsk(_ zone: (armed: Bool, trigger: Bool), overviewLinked: Bool) -> (armed: Bool, ask: Bool) {
        (zone.armed, zone.trigger && overviewLinked)
    }

    @discardableResult
    public func start(engine: Engine, keyHandler: @escaping (Ipc.Request) -> Void) -> Bool {
        guard tap == nil else { return true }
        self.engine = engine
        self.keyHandler = keyHandler

        var mask: CGEventMask = 0
        for eventType: CGEventType in [
            .keyDown, .keyUp, .flagsChanged, .scrollWheel,
            .leftMouseDown, .leftMouseDragged,
            .rightMouseDown, .mouseMoved,
        ] {
            mask |= CGEventMask(1) << CGEventMask(eventType.rawValue)
        }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, userInfo in
                InputController.relay(type: type, event: event, userInfo: userInfo)
            },
            userInfo: refcon
        ) else {
            FileHandle.standardError.write(
                Data(
                    "[wm] event tap unavailable; wheel/click chords inactive — grant Accessibility (or Input Monitoring) to the daemon\n"
                        .utf8
                )
            )
            return false
        }
        tap = port
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            self.tap = nil
            return false
        }
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.noteFrontmostApplication(bundleIdentifier: app?.bundleIdentifier, executableName: app?.executableURL?.lastPathComponent)
        }
        let front = NSWorkspace.shared.frontmostApplication
        noteFrontmostApplication(bundleIdentifier: front?.bundleIdentifier, executableName: front?.executableURL?.lastPathComponent)
        startPointerTracking(engine: engine)
        startMainStallObserver()
        return true
    }

    private func startMainStallObserver() {
        stopMainStallObserver()
        let activities: CFRunLoopActivity = [.afterWaiting, .beforeWaiting]
        let observer = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault, activities.rawValue, true, 0
        ) { [weak self] _, activity in
            guard let self else { return }
            let now = CFAbsoluteTimeGetCurrent()
            if activity == .afterWaiting {
                self.mainTurnStartedAt = now
            } else if activity == .beforeWaiting, self.mainTurnStartedAt > 0 {
                let elapsed = now - self.mainTurnStartedAt
                self.mainTurnStartedAt = 0
                if elapsed > 0.008 {
                    Trace.Metrics.record(.mainStalls)
                    Trace.log("main stall \(Trace.ms(now - elapsed, now))")
                }
            }
        }
        if let observer {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            mainStallObserver = observer
        }
    }

    private func stopMainStallObserver() {
        if let observer = mainStallObserver {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            mainStallObserver = nil
        }
        mainTurnStartedAt = 0
    }

    package static func pointerTrackingInterval(
        keyboardOwnsFocus: Bool,
        tapRecoveryPending: Bool,
        idleTicks: Int
    ) -> TimeInterval? {
        if tapRecoveryPending { return 0.5 }
        if keyboardOwnsFocus { return nil }
        if idleTicks < 4 { return 0.5 }
        if idleTicks < 8 { return 1.0 }
        if idleTicks < 14 { return 2.0 }
        return 4.0
    }

    private func applyPointerSchedule(interval: TimeInterval?) {
        expectedPointerInterval = interval
        guard let timer = pointerTimer, timer.isValid else { return }
        if let interval {
            timer.tolerance = min(1.0, interval * 0.25)
            timer.fireDate = Date(timeIntervalSinceNow: interval)
        } else {
            previousTick = nil
            timer.fireDate = .distantFuture
        }
    }

    private func wakePointerTracking() {
        pointerIdleTicks = 0
        guard expectedPointerInterval != 0.5 else { return }
        previousTick = nil
        applyPointerSchedule(interval: 0.5)
    }

    private func suspendPointerTrackingIfKeyboardOwnsFocus() {
        guard keyboardOwnsFocus, !tapRecovery.isPending, expectedPointerInterval != nil else { return }
        applyPointerSchedule(interval: nil)
    }

    /// The daemon's stationary pointer tracking: a tick focuses the window under the pointer
    /// unless a button is down, a drag runs or the arbitration holds the focus.
    @discardableResult
    package func startPointerTracking(engine: Engine) -> Timer {
        pointerTimer?.invalidate()
        previousTick = nil
        pointerIdleTicks = 0
        lastTrackedPoint = nil
        lastTrackedFocus = nil
        lastTrackedLayoutGeneration = 0
        expectedPointerInterval = 0.5
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self, weak engine] _ in
            guard let self else { return }
            let now = DispatchTime.now()
            if self.expectedPointerInterval == 0.5,
                let previous = self.previousTick,
                now >= previous + .milliseconds(1000)
            {
                let gap = (now.uptimeNanoseconds - previous.uptimeNanoseconds) / 1_000_000
                let line = "[wm] input timer gap=\(gap)ms at \(Self.tapTimestamp())\n"
                FileHandle.standardError.write(Data(line.utf8))
            }
            self.previousTick = now
            self.attemptTapRecovery()
            var active = self.tapRecovery.isPending
            if let engine,
                !self.keyboardOwnsFocus,
                !self.systemGestureOverlayActive,
                !engine.focusArbiter.shouldSuppressPointerTracking(),
                !self.launcherHoldsFocus,
                !engine.platform.mouseButtonDown,
                !engine.changes.hasActiveDrags,
                let point = engine.pointerLocation()
            {
                let focusedBefore = engine.focusedWindowID
                let layoutBefore = engine.layoutGeneration
                let changed = point != self.lastTrackedPoint
                    || focusedBefore != self.lastTrackedFocus
                    || layoutBefore != self.lastTrackedLayoutGeneration
                let refocused = engine.focusWindow(at: point) != nil
                self.lastTrackedPoint = point
                self.lastTrackedFocus = engine.focusedWindowID
                self.lastTrackedLayoutGeneration = engine.layoutGeneration
                if changed || refocused { active = true }
            } else if let engine, !self.keyboardOwnsFocus,
                engine.focusArbiter.shouldSuppressPointerTracking()
                    || engine.platform.mouseButtonDown
                    || engine.changes.hasActiveDrags
            {
                active = true
            }
            self.pointerIdleTicks = active ? 0 : self.pointerIdleTicks + 1
            let next = Self.pointerTrackingInterval(
                keyboardOwnsFocus: self.keyboardOwnsFocus,
                tapRecoveryPending: self.tapRecovery.isPending,
                idleTicks: self.pointerIdleTicks
            )
            if next == nil || next != self.expectedPointerInterval || next != 0.5 {
                self.applyPointerSchedule(interval: next)
            }
        }
        timer.tolerance = 0.15
        pointerTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    deinit {
        stop()
    }

    public func stop() {
        stopMainStallObserver()
        pointerTimer?.invalidate()
        pointerTimer = nil
        pointerIdleTicks = 0
        expectedPointerInterval = nil
        lastTrackedPoint = nil
        lastTrackedFocus = nil
        lastTrackedLayoutGeneration = 0
        tapRecovery.cancel()
        forgetChords()
        overviewZoneArmed = true
        noteFrontmostApplication(bundleIdentifier: nil, executableName: nil)
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil
        keyHandler = nil
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap {
            CFMachPortInvalidate(tap)
        }
        tap = nil
    }

    private static func repeatsWhileHeld(_ request: Ipc.Request) -> Bool {
        switch CoreCommand(rawValue: request.command) {
        case .close, .prepareRestart, .reloadConfig: return false
        case .focus: return request.args.first != "game"
        default: return request.args.first != "toggle"
        }
    }

    /// The tap lends the callback its event (+0). Returning it retained leaked one
    /// CGEvent per key, click and pointer sample: 428,376 of them, 435 MB, in a daemon
    /// that had run for a day.
    package static func relay(
        type: CGEventType,
        event: CGEvent,
        userInfo: UnsafeMutableRawPointer?
    ) -> Unmanaged<CGEvent>? {
        guard let userInfo else { return nil }
        let controller = Unmanaged<InputController>.fromOpaque(userInfo).takeUnretainedValue()
        return controller.handle(type: type, event: event) ? Unmanaged.passUnretained(event) : nil
    }

    /// The chords the controller follows start over. A stopped controller keeps none, and a tap
    /// the system disabled lost the events of the gap, the releases included.
    private func forgetChords() {
        keyboardOwnsFocus = false
        optionTapTimer?.invalidate()
        optionTapTimer = nil
        optionWatch = OptionTapWatch()
        eisuHeld = false
        eisuPressedAt = nil
        eisuChordUsed = false
    }

    /// True passes the event on to the session; false swallows it.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            let reason = type == .tapDisabledByTimeout ? "timeout" : "user input"
            let now = Date()
            FileHandle.standardError.write(
                Data("[wm] event tap DISABLED (\(reason)) at \(Self.tapTimestamp(now)) — re-enabling\n".utf8)
            )
            // The events of the gap are lost, a release of Option among them.
            forgetChords()
            if tap != nil {
                tapRecovery.begin()
                wakePointerTracking()
                attemptTapRecovery()
            }
            return true
        case .flagsChanged:
            if event.getIntegerValueField(.eventSourceUserData) == Self.capsResendTag {
                handleOptionTap(event: event)
                return true
            }
            if UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)) == Self.capsLockKeyCode {
                let chord = keyMap.request(keyCode: Self.capsLockKeyCode, modifiers: ChordModifiers(flags: event.flags))
                let caps = Self.capsLockDecision(chord: chord)
                if caps.consume {
                    Self.resendCapsCorrection()
                    Self.scheduleCapsLatchReset()
                }
                if caps.toggle, event.flags.contains(.maskAlphaShift) || !Self.capsLatchResetWorks, let chord {
                    keyHandler?(chord)
                }
                if caps.consume { return false }
            }
            handleOptionTap(event: event)
            return true
        case .keyUp:
            if let hold = holds.spec,
                UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)) == hold.keyCode,
                event.getIntegerValueField(.eventSourceUserData) != Self.eisuResendTag
            {
                eisuHeld = false
                let duration = eisuPressedAt.map { CFAbsoluteTimeGetCurrent() - $0 }
                eisuPressedAt = nil
                let chordUsed = eisuChordUsed
                eisuChordUsed = false
                if Self.eisuResendDecision(duration: duration, chordUsed: chordUsed, window: hold.window) {
                    Self.resendEisuTap(keyCode: hold.keyCode)
                }
            }
            return true
        case .keyDown:
            keyboardOwnsFocus = true
            suspendPointerTrackingIfKeyboardOwnsFocus()
            let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            let flags = event.flags
            if flags.contains(.maskCommand), !flags.contains(.maskAlternate),
                !flags.contains(.maskControl) {
                if keyCode == 48 {
                    engine?.focusArbiter.noteUserInteraction(selection: .systemPicker)
                } else if keyCode == 50, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
                    engine?.focusArbiter.noteUserInteraction(selection: .application(pid))
                } else {
                    engine?.focusArbiter.cancelSelection()
                }
            }
            let hold = holds.spec
            if let hold, keyCode == hold.keyCode,
                event.getIntegerValueField(.eventSourceUserData) == Self.eisuResendTag
            {
                return true
            }
            let wasHeld = eisuHeld
            let eisu = Self.eisuDecision(
                keyDown: true,
                eisuHeld: eisuHeld,
                flags: flags,
                keyCode: keyCode,
                spec: hold
            )
            eisuHeld = eisu.eisuHeld
            if let hold, keyCode == hold.keyCode, !wasHeld {
                eisuPressedAt = CFAbsoluteTimeGetCurrent()
                eisuChordUsed = false
            }
            if eisuHeld, keyCode != hold?.keyCode { eisuChordUsed = true }
            if let request = eisu.request {
                if event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                    hold?.singlePressKeys.contains(keyCode) == true || !Self.repeatsWhileHeld(request)
                {
                    return false
                }
                keyHandler?(request)
                return false
            }
            if eisu.consume { return false }
            noteOptionChordActivity()
            guard let request = keyMap.request(keyCode: keyCode, modifiers: ChordModifiers(flags: flags)) else {
                return true
            }
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0, !Self.repeatsWhileHeld(request) {
                return false
            }
            FileHandle.standardError.write(
                Data("[wm] key chord: \(request.command) \(request.args.joined(separator: " "))\n".utf8)
            )
            keyHandler?(request)
            return false
        case .scrollWheel:
            noteOptionChordActivity()
            return true
        case .leftMouseDown, .rightMouseDown:
            noteOptionChordActivity()
            noteClick(at: Point(x: event.location.x, y: event.location.y))
            return true
        case .leftMouseDragged:
            keyboardOwnsFocus = false
            wakePointerTracking()
            let dragged = event.location
            engine?.notePointerEvent(Point(x: dragged.x, y: dragged.y), dragged: true)
            return true
        case .mouseMoved:
            keyboardOwnsFocus = false
            wakePointerTracking()
            let location = event.location
            let point = Point(x: location.x, y: location.y)
            engine?.notePointerEvent(point)
            if launcherHoldsFocus { return true }
            if let engine {
                // The store keeps the frames; a move maps nothing. (Dec 18)
                let zone = Self.overviewZoneTransition(
                    point: point,
                    monitorFrames: engine.store.monitorFrames,
                    armed: overviewZoneArmed,
                    active: !systemGestureOverlayActive
                )
                let ask = Self.overviewZoneAsk(zone, overviewLinked: overviewLinked)
                overviewZoneArmed = ask.armed
                if ask.ask {
                    keyHandler?(Ipc.Request(command: "overview", args: ["toggle"]))
                    return true
                }
            }
            if systemGestureOverlayActive {
                return true
            }
            engine?.focusWindow(at: point)
            return true
        default:
            return true
        }
    }

    private func attemptTapRecovery() {
        guard tapRecovery.isPending, let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
        switch tapRecovery.record(enabled: CGEvent.tapIsEnabled(tap: tap)) {
        case .idle, .retry:
            return
        case .recovered(let attempts):
            let line = "[wm] event tap re-enabled at \(Self.tapTimestamp()) attempts=\(attempts)\n"
            FileHandle.standardError.write(Data(line.utf8))
        case .failed(let attempts):
            let line = "[wm] event tap recovery FAILED at \(Self.tapTimestamp()) attempts=\(attempts)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
    }

    private static func tapTimestamp(_ date: Date = Date()) -> String {
        date.ISO8601Format(.init(includingFractionalSeconds: true))
    }

    static func resendCapsCorrection() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let event = CGEvent(
            keyboardEventSource: source,
            virtualKey: capsLockKeyCode,
            keyDown: false
        )
        event?.type = .flagsChanged
        event?.flags = capsCorrectionFlags(CGEventSource.flagsState(.combinedSessionState))
        event?.setIntegerValueField(.eventSourceUserData, value: capsResendTag)
        event?.post(tap: .cgSessionEventTap)
    }

    private static let capsLatchQueue = DispatchQueue(label: "wm.caps-latch", qos: .userInteractive)
    private static let capsLatchFlagLock = UnfairLock()
    private static var capsLatchResetWorksStorage = true

    static var capsLatchResetWorks: Bool {
        get {
            capsLatchFlagLock.lock()
            defer { capsLatchFlagLock.unlock() }
            return capsLatchResetWorksStorage
        }
        set {
            capsLatchFlagLock.lock()
            capsLatchResetWorksStorage = newValue
            capsLatchFlagLock.unlock()
        }
    }

    @discardableResult
    static func resetCapsLockLatch() -> Bool {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != IO_OBJECT_NULL else {
            capsLatchResetWorks = false
            return false
        }
        defer { IOObjectRelease(service) }
        var connect: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 1, &connect) == KERN_SUCCESS else {
            capsLatchResetWorks = false
            return false
        }
        defer { IOServiceClose(connect) }
        let ok = ioHIDSetModifierLockState(connect, 0x1, false) == KERN_SUCCESS
        capsLatchResetWorks = ok
        return ok
    }

    private static func scheduleCapsLatchReset() {
        capsLatchQueue.async { _ = resetCapsLockLatch() }
    }

    /// A mouse button went down at `point`: the kernel notes where, and the input extension
    /// lets go of the focus it held.
    package func noteClick(at point: Point) {
        keyboardOwnsFocus = false
        wakePointerTracking()
        engine?.notePointerEvent(point)
        engine?.notePointerSelection(at: point, systemPicker: systemGestureOverlayActive)
        keyPanelInput?.releaseFocusHold()
        inputExtension?.releaseFocusHold()
    }

    private func noteOptionChordActivity() {
        optionWatch.chordUsed()
        if !optionWatch.isPressed {
            optionTapTimer?.invalidate()
            optionTapTimer = nil
        }
    }

    private func handleOptionTap(event: CGEvent) {
        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        guard keyCode == 58 || keyCode == 61 else {
            noteOptionChordActivity()
            return
        }
        let relevant: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        let modifiers = event.flags.intersection(relevant)
        if modifiers == .maskAlternate {
            optionWatch.optionPressed(at: CFAbsoluteTimeGetCurrent())
            return
        }
        let awaitThird = engine?.optionTaps.request(count: 3) != nil
        apply(optionWatch.optionReleased(at: CFAbsoluteTimeGetCurrent(), awaitThird: awaitThird))
    }

    private func apply(_ step: OptionTapWatch.Step) {
        optionTapTimer?.invalidate()
        optionTapTimer = nil
        switch step {
        case .idle:
            return
        case .wait(let seconds):
            let timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.optionTapTimer = nil
                self.apply(self.optionWatch.timerFired(at: CFAbsoluteTimeGetCurrent()))
            }
            optionTapTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        case .fire(let count):
            guard let request = engine?.optionTaps.request(count: count) else { return }
            keyHandler?(request)
        }
    }

}

package struct TapRecovery {
    package init() {}

    package static let maxAttempts = 5

    package enum Outcome: Equatable {
        case idle
        case retry
        case recovered(attempts: Int)
        case failed(attempts: Int)
    }

    package private(set) var isPending = false
    package private(set) var attempts = 0

    package mutating func begin() {
        attempts = 0
        isPending = true
    }

    package mutating func record(enabled: Bool) -> Outcome {
        guard isPending else { return .idle }
        attempts += 1
        if enabled {
            isPending = false
            return .recovered(attempts: attempts)
        }
        if attempts >= Self.maxAttempts {
            isPending = false
            return .failed(attempts: attempts)
        }
        return .retry
    }

    package mutating func cancel() {
        isPending = false
        attempts = 0
    }
}

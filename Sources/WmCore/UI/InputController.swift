import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import IOKit

@_silgen_name("IOHIDSetModifierLockState")
private func ioHIDSetModifierLockState(
    _ handle: io_connect_t, _ selector: Int32, _ state: Bool
) -> kern_return_t

final class InputController: InputExtensionClaiming {
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var pendingSteps = 0
    private var pointerTimer: Timer?
    private var flushTimer: Timer?
    private var optionTapTimer: Timer?
    private var optionWatch = OptionTapWatch()
    private var eisuHeld = false
    private var eisuPressedAt: CFAbsoluteTime?
    private var eisuChordUsed = false
    private var overviewZoneArmed = true
    /// The top-edge zone toggles the overview only while the kernel has an outlet to one; the
    /// daemon says so before the tap starts.
    var overviewLinked = false
    private var systemGestureOverlayActive = false
    private var activationObserver: NSObjectProtocol?
    private weak var engine: Engine?
    var keyHandler: ((Ipc.Request) -> Void)?
    var inputExtension: (any InputExtension)?
    var keyMap = KeyMap(plugins: PluginChords())
    var holds = PluginHolds()
    var pointers = PluginPointers()

    public init() {}

    func claim(inputExtension entry: any InputExtension) -> Bool {
        guard inputExtension == nil else {
            let line = "[wm] \(type(of: entry)) cannot claim the input extension; it has an owner\n"
            FileHandle.standardError.write(Data(line.utf8))
            return false
        }
        inputExtension = entry
        return true
    }

    static let eisuResendTag: Int64 = 0xEA150001

    static func eisuDecision(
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

    static func eisuResendDecision(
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

    public static func wheelStep(dx: Int, dy: Int) -> Int {
        let delta = dx != 0 ? dx : dy
        if delta == 0 { return 0 }
        return delta < 0 ? 1 : -1
    }

    static func modifiersMatch(_ flags: CGEventFlags, _ modifiers: ChordModifiers, allowShift: Bool) -> Bool {
        guard !flags.contains(.maskSecondaryFn) else { return false }
        let active = ChordModifiers(flags: flags)
        guard active.intersection(modifiers) == modifiers else { return false }
        let extra = active.subtracting(modifiers)
        return extra.isEmpty || (allowShift && extra == .shift)
    }

    static func wheelConsumes(_ spec: PluginPointerSpec?, flags: CGEventFlags) -> Bool {
        guard let spec else { return false }
        return modifiersMatch(flags, spec.modifiers, allowShift: spec.wheelAllowsShift)
    }

    static func clickConsumes(_ spec: PluginPointerSpec?, flags: CGEventFlags) -> Bool {
        guard let spec else { return false }
        return modifiersMatch(flags, spec.modifiers, allowShift: spec.clickAllowsShift)
    }

    static func overviewZoneTransition(
        point: Point,
        monitorFrames: [Box],
        armed: Bool,
        active: Bool = true,
        width: Double = 600,
        margin: Double = 8
    ) -> (armed: Bool, trigger: Bool) {
        guard active else { return (true, false) }
        let inside = monitorFrames.contains { frame in
            let centerX = frame.x + frame.width / 2
            return point.x >= centerX - width / 2
                && point.x < centerX + width / 2
                && point.y >= frame.y + frame.height - margin
                && point.y < frame.y + frame.height
        }
        if armed && inside { return (false, true) }
        if !inside { return (true, false) }
        return (false, false)
    }

    /// Whether the zone's trigger reaches the overview: only while the kernel has an outlet
    /// to one. The zone arms the same either way.
    static func overviewZoneAsk(_ zone: (armed: Bool, trigger: Bool), overviewLinked: Bool) -> (armed: Bool, ask: Bool) {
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
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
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
            self?.systemGestureOverlayActive = app?.bundleIdentifier == "com.apple.dock"
        }
        startPointerTracking(
            engine: engine,
            pointer: { [weak engine] in engine?.pointerLocation() },
            buttonsDown: { NSEvent.pressedMouseButtons != 0 },
            surfaces: AXKernel.onScreenSurfacesFrontToBack
        )
        return true
    }

    @discardableResult
    func startPointerTracking(
        engine: Engine,
        pointer: @escaping () -> Point?,
        buttonsDown: @escaping () -> Bool,
        surfaces: @escaping () -> [AXKernel.ScreenSurface]
    ) -> Timer {
        pointerTimer?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self, weak engine] _ in
            guard let self, let engine,
                !self.systemGestureOverlayActive,
                !engine.focusArbiter.shouldSuppressPointerTracking(),
                self.inputExtension?.holdsFocus() != true,
                !buttonsDown(),
                !engine.changes.hasActiveDrags,
                let point = pointer()
            else { return }
            engine.focusWindow(at: point, surfaces: surfaces)
        }
        pointerTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    public func stop() {
        pointerTimer?.invalidate()
        pointerTimer = nil
        flushTimer?.invalidate()
        flushTimer = nil
        optionTapTimer?.invalidate()
        optionTapTimer = nil
        optionWatch = OptionTapWatch()
        pendingSteps = 0
        eisuHeld = false
        eisuPressedAt = nil
        eisuChordUsed = false
        overviewZoneArmed = true
        systemGestureOverlayActive = false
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

    /// The tap lends the callback its event (+0). Returning it retained leaked one
    /// CGEvent per key, click and pointer sample: 428,376 of them, 435 MB, in a daemon
    /// that had run for a day.
    static func repeatsWhileHeld(_ request: Ipc.Request) -> Bool {
        request.args.first != "toggle"
    }

    static func relay(
        type: CGEventType,
        event: CGEvent,
        userInfo: UnsafeMutableRawPointer?
    ) -> Unmanaged<CGEvent>? {
        guard let userInfo else { return nil }
        let controller = Unmanaged<InputController>.fromOpaque(userInfo).takeUnretainedValue()
        return controller.handle(type: type, event: event) ? Unmanaged.passUnretained(event) : nil
    }

    /// True passes the event on to the session; false swallows it.
    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            FileHandle.standardError.write(
                Data("[wm] event tap DISABLED (\(type == .tapDisabledByTimeout ? "timeout" : "user input")) — re-enabling\n".utf8)
            )
            eisuHeld = false
            eisuPressedAt = nil
            eisuChordUsed = false
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        case .flagsChanged:
            if event.getIntegerValueField(.eventSourceUserData) == Self.capsResendTag {
                handleOptionTap(event: event)
                return true
            }
            if UInt16(event.getIntegerValueField(.keyboardEventKeycode)) == Self.capsLockKeyCode {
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
                UInt16(event.getIntegerValueField(.keyboardEventKeycode)) == hold.keyCode,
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
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            if event.flags.contains(.maskCommand), !event.flags.contains(.maskAlternate),
                !event.flags.contains(.maskControl) {
                if keyCode == 48 {
                    engine?.focusArbiter.noteUserInteraction(selection: .systemPicker)
                } else if keyCode == 50, let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
                    engine?.focusArbiter.noteUserInteraction(selection: .application(pid))
                } else {
                    engine?.focusArbiter.cancelSelection()
                }
            }
            if let hold = holds.spec, keyCode == hold.keyCode,
                event.getIntegerValueField(.eventSourceUserData) == Self.eisuResendTag
            {
                return true
            }
            let wasHeld = eisuHeld
            let eisu = Self.eisuDecision(
                keyDown: true,
                eisuHeld: eisuHeld,
                flags: event.flags,
                keyCode: keyCode,
                spec: holds.spec
            )
            eisuHeld = eisu.eisuHeld
            if let hold = holds.spec, keyCode == hold.keyCode, !wasHeld {
                eisuPressedAt = CFAbsoluteTimeGetCurrent()
                eisuChordUsed = false
            }
            if eisuHeld, keyCode != holds.spec?.keyCode { eisuChordUsed = true }
            if let request = eisu.request {
                // A held key repeats; a toggle must fire once per press, or the
                // repeats would toggle it back.
                if event.getIntegerValueField(.keyboardEventAutorepeat) != 0, !Self.repeatsWhileHeld(request) {
                    return false
                }
                keyHandler?(request)
                return false
            }
            if eisu.consume { return false }
            optionWatch.chordUsed()
            guard let request = keyMap.request(keyCode: keyCode, modifiers: ChordModifiers(flags: event.flags)) else {
                return true
            }
            // A held key repeats; a chord that toggles fires once per press, or the repeats would
            // toggle it back. The repeat is swallowed like the press.
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0, !Self.repeatsWhileHeld(request) {
                return false
            }
            FileHandle.standardError.write(
                Data("[wm] key chord: \(request.command) \(request.args.joined(separator: " "))\n".utf8)
            )
            keyHandler?(request)
            return false
        case .scrollWheel:
            optionWatch.chordUsed()
            guard Self.wheelConsumes(pointers.spec, flags: event.flags) else {
                return true
            }
            let step = Self.wheelStep(
                dx: Int(event.getIntegerValueField(.scrollWheelEventDeltaAxis2)),
                dy: Int(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
            )
            if step != 0 {
                pendingSteps += step
                scheduleFlush()
            }
            return false
        case .leftMouseDown, .rightMouseDown:
            optionWatch.chordUsed()
            let point = Point(x: event.location.x, y: event.location.y)
            engine?.notePointerEvent(point)
            engine?.notePointerSelection(at: point, systemPicker: systemGestureOverlayActive)
            inputExtension?.releaseFocusHold()
            guard Self.clickConsumes(pointers.spec, flags: event.flags), let pointer = pointers.spec else {
                return true
            }
            if let request = pointer.click(type == .rightMouseDown, event.flags.contains(.maskShift)) {
                keyHandler?(request)
            }
            return false
        case .leftMouseDragged:
            let dragged = event.location
            engine?.notePointerEvent(Point(x: dragged.x, y: dragged.y))
            return true
        case .leftMouseUp:
            return true
        case .mouseMoved:
            let location = event.location
            let point = Point(x: location.x, y: location.y)
            engine?.notePointerEvent(point)
            if let engine {
                let zone = Self.overviewZoneTransition(
                    point: point,
                    monitorFrames: engine.store.monitors.map(\.frame),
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
            if systemGestureOverlayActive || inputExtension?.holdsFocus() == true {
                return true
            }
            engine?.focusWindow(at: point)
            return true
        default:
            return true
        }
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

    private static let capsLatchQueue = DispatchQueue(label: "wm.caps-latch")
    private static let capsLatchFlagLock = NSLock()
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
        let kr = ioHIDSetModifierLockState(connect, 0x1, false)
        capsLatchResetWorks = kr == KERN_SUCCESS
        return capsLatchResetWorks
    }

    private static func scheduleCapsLatchReset() {
        capsLatchQueue.async { _ = resetCapsLockLatch() }
    }

    private func handleOptionTap(event: CGEvent) {
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        guard keyCode == 58 || keyCode == 61 else {
            optionWatch.chordUsed()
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

    private func scheduleFlush() {
        guard flushTimer == nil else { return }
        flushTimer = Timer.scheduledTimer(
            withTimeInterval: InteractionLatencyPolicy.inputBatchInterval,
            repeats: false
        ) { [weak self] _ in
            guard let self else { return }
            self.flushTimer = nil
            let steps = self.pendingSteps
            self.pendingSteps = 0
            guard steps != 0, let request = self.pointers.spec?.wheel(steps) else { return }
            self.keyHandler?(request)
        }
        RunLoop.main.add(flushTimer!, forMode: .common)
    }
}

import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import IOKit

@_silgen_name("IOHIDSetModifierLockState")
private func ioHIDSetModifierLockState(
    _ handle: io_connect_t, _ selector: Int32, _ state: Bool
) -> kern_return_t

public final class InputController {
    public enum ClickAction: Equatable {
        case workspace(next: Bool)
        case moveNode(next: Bool, follow: Bool)
    }

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var pendingSteps = 0
    private var pointerTimer: Timer?
    private var flushTimer: Timer?
    private var optionTapTimer: Timer?
    private var optionPressed = false
    private var optionTapCount = 0
    private var optionPressedAt: CFAbsoluteTime?
    private var optionChordUsed = false
    private var eisuHeld = false
    private var eisuPressedAt: CFAbsoluteTime?
    private var eisuChordUsed = false
    private var overviewZoneArmed = true
    private var systemGestureOverlayActive = false
    private var activationObserver: NSObjectProtocol?
    private weak var engine: Engine?
    private var keyHandler: ((Ipc.Request) -> Void)?
    var onFreshKittyLaunch: (() -> Void)?
    var capsOverlayHoldsFocus: (() -> Bool)?
    var onCapsOverlayFocusRelease: (() -> Void)?
    private var config = Config()

    public init() {}

    public static func keyRequest(flags: CGEventFlags, keyCode: UInt16) -> Ipc.Request? {
        let relevant: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        let modifiers = flags.intersection(relevant)
        func request(_ command: String, _ args: [String] = []) -> Ipc.Request {
            Ipc.Request(command: command, args: args)
        }

        let direction: [UInt16: String] = [4: "left", 37: "right", 40: "up", 38: "down", 123: "left", 124: "right", 126: "up", 125: "down"]
        if modifiers == .maskCommand, let direction = direction[keyCode] { return request("focus", [direction]) }
        if modifiers == [.maskCommand, .maskShift], let direction = direction[keyCode] { return request("move", [direction]) }
        if modifiers == .maskAlternate, keyCode == 123 { return request("workspace", ["prev"]) }
        if modifiers == .maskAlternate, keyCode == 124 { return request("workspace", ["next"]) }
        if modifiers == [.maskAlternate, .maskShift], keyCode == 123 { return request("move-node-to-workspace", ["prev", "--follow"]) }
        if modifiers == [.maskAlternate, .maskShift], keyCode == 124 { return request("move-node-to-workspace", ["next", "--follow"]) }
        if modifiers == .maskCommand, keyCode == 48 { return request("overview", ["toggle"]) }
        if modifiers == .maskCommand, keyCode == 12 { return request("close") }
        if modifiers == .maskAlternate, keyCode == 3 { return request("fullscreen", ["toggle"]) }
        if modifiers == .maskAlternate, keyCode == 6 { return request("zen", ["toggle"]) }
        let workspaces: [UInt16: String] = [18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "10"]
        if let workspace = workspaces[keyCode] {
            if modifiers == .maskCommand || modifiers == .maskAlternate { return request("workspace", [workspace]) }
            if modifiers == [.maskCommand, .maskControl] || modifiers == [.maskAlternate, .maskControl] { return request("move-node-to-workspace", [workspace]) }
            if modifiers == [.maskCommand, .maskAlternate], ["2", "3", "4"].contains(workspace) { return request("columns", [workspace]) }
        }
        return nil
    }

    static let eisuKeyCode: UInt16 = 102
    static let eisuResendTag: Int64 = 0xEA150001
    public static let eisuTapWindow: Double = 0.3
    static let eisuMoveKeys: [UInt16: String] = [12: "left", 13: "up", 14: "down", 15: "right"]
    static let eisuPanKeys: [UInt16: String] = [0: "-1", 3: "+1"]
    static let eisuWorkspaceKeys: [UInt16: String] = [1: "prev", 2: "next"]

    public static func eisuDecision(
        keyDown: Bool,
        eisuHeld: Bool,
        flags: CGEventFlags,
        keyCode: UInt16
    ) -> (eisuHeld: Bool, consume: Bool, request: Ipc.Request?) {
        if keyCode == eisuKeyCode { return (keyDown, keyDown, nil) }
        guard eisuHeld, keyDown else { return (eisuHeld, false, nil) }
        let relevant: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        guard flags.intersection(relevant).isEmpty else { return (true, false, nil) }
        if let direction = eisuMoveKeys[keyCode] {
            return (true, true, Ipc.Request(command: "move", args: [direction]))
        }
        if let pan = eisuPanKeys[keyCode] {
            return (true, true, Ipc.Request(command: "pan", args: [pan]))
        }
        if let workspace = eisuWorkspaceKeys[keyCode] {
            return (true, true, Ipc.Request(command: "workspace", args: [workspace]))
        }
        return (true, false, nil)
    }

    public static func eisuResendDecision(
        duration: Double?,
        chordUsed: Bool,
        window: Double = eisuTapWindow
    ) -> Bool {
        guard let duration, !chordUsed, duration <= window else { return false }
        return true
    }

    static func resendEisuTap() {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return }
        source.userData = eisuResendTag
        let down = CGEvent(keyboardEventSource: source, virtualKey: eisuKeyCode, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: eisuKeyCode, keyDown: false)
        down?.post(tap: .cgSessionEventTap)
        up?.post(tap: .cgSessionEventTap)
    }

    static let capsLockKeyCode: UInt16 = 57
    static let capsResendTag: Int64 = 0x6370_7332

    public static func capsCorrectionFlags(_ flags: CGEventFlags) -> CGEventFlags {
        flags.subtracting(.maskAlphaShift)
    }

    public static func capsOverlayKeyDecision(enabled: Bool) -> (toggle: Bool, consume: Bool) {
        CapsOverlayRules.keyDecision(enabled: enabled)
    }

    public static func wheelDecision(
        flags: CGEventFlags,
        dx: Int,
        dy: Int
    ) -> (consume: Bool, step: Int) {
        guard chordActive(flags, allowShift: false) else { return (false, 0) }
        let delta = dx != 0 ? dx : dy
        if delta == 0 { return (true, 0) }
        return (true, delta < 0 ? 1 : -1)
    }

    public static func clickDecision(
        flags: CGEventFlags,
        right: Bool
    ) -> (consume: Bool, action: ClickAction?) {
        guard chordActive(flags, allowShift: true) else { return (false, nil) }
        if flags.contains(.maskShift) {
            return (true, .moveNode(next: right, follow: true))
        }
        return (true, .workspace(next: right))
    }

    private static func chordActive(_ flags: CGEventFlags, allowShift: Bool) -> Bool {
        guard flags.contains(.maskAlternate),
            !flags.contains(.maskCommand),
            !flags.contains(.maskControl),
            !flags.contains(.maskSecondaryFn)
        else { return false }
        return allowShift || !flags.contains(.maskShift)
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

    @discardableResult
    public func start(engine: Engine, config: Config, keyHandler: @escaping (Ipc.Request) -> Void) -> Bool {
        guard tap == nil else { return true }
        self.engine = engine
        self.config = config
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
                guard let userInfo else { return nil }
                let controller = Unmanaged<InputController>
                    .fromOpaque(userInfo)
                    .takeUnretainedValue()
                return controller.handle(type: type, event: event)
            },
            userInfo: refcon
        ) else {
            FileHandle.standardError.write(
                Data(
                    "[mac-overflow-overview] event tap unavailable; wheel/click chords inactive — grant Accessibility (or Input Monitoring) to the daemon\n"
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
                self.capsOverlayHoldsFocus?() != true,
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

    public func updateConfig(_ config: Config) {
        self.config = config
    }

    public func stop() {
        pointerTimer?.invalidate()
        pointerTimer = nil
        flushTimer?.invalidate()
        flushTimer = nil
        optionTapTimer?.invalidate()
        optionTapTimer = nil
        pendingSteps = 0
        optionTapCount = 0
        optionPressedAt = nil
        optionChordUsed = false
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

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            FileHandle.standardError.write(
                Data("[mac-overflow-overview] event tap DISABLED (\(type == .tapDisabledByTimeout ? "timeout" : "user input")) — re-enabling\n".utf8)
            )
            eisuHeld = false
            eisuPressedAt = nil
            eisuChordUsed = false
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passRetained(event)
        case .flagsChanged:
            if event.getIntegerValueField(.eventSourceUserData) == Self.capsResendTag {
                handleOptionTap(event: event)
                return Unmanaged.passRetained(event)
            }
            let caps = Self.capsOverlayKeyDecision(enabled: config.capsOverlay.enabled)
            if caps.toggle,
                UInt16(event.getIntegerValueField(.keyboardEventKeycode)) == Self.capsLockKeyCode
            {
                let alphaSet = event.flags.contains(.maskAlphaShift)
                if alphaSet || !Self.capsLatchResetWorks {
                    keyHandler?(Ipc.Request(command: "caps-overlay", args: ["toggle"]))
                }
                if caps.consume {
                    Self.resendCapsCorrection()
                    Self.scheduleCapsLatchReset()
                    return nil
                }
            }
            handleOptionTap(event: event)
            return Unmanaged.passRetained(event)
        case .keyUp:
            if UInt16(event.getIntegerValueField(.keyboardEventKeycode)) == Self.eisuKeyCode,
                event.getIntegerValueField(.eventSourceUserData) != Self.eisuResendTag
            {
                eisuHeld = false
                let duration = eisuPressedAt.map { CFAbsoluteTimeGetCurrent() - $0 }
                eisuPressedAt = nil
                let chordUsed = eisuChordUsed
                eisuChordUsed = false
                if Self.eisuResendDecision(duration: duration, chordUsed: chordUsed) {
                    Self.resendEisuTap()
                }
            }
            return Unmanaged.passRetained(event)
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
            if keyCode == Self.eisuKeyCode,
                event.getIntegerValueField(.eventSourceUserData) == Self.eisuResendTag
            {
                return Unmanaged.passRetained(event)
            }
            let wasHeld = eisuHeld
            let eisu = Self.eisuDecision(
                keyDown: true,
                eisuHeld: eisuHeld,
                flags: event.flags,
                keyCode: keyCode
            )
            eisuHeld = eisu.eisuHeld
            if keyCode == Self.eisuKeyCode, !wasHeld {
                eisuPressedAt = CFAbsoluteTimeGetCurrent()
                eisuChordUsed = false
            }
            if eisuHeld, keyCode != Self.eisuKeyCode { eisuChordUsed = true }
            if let request = eisu.request {
                keyHandler?(request)
                return nil
            }
            if eisu.consume { return nil }
            if optionPressed { optionChordUsed = true }
            guard let request = Self.keyRequest(
                flags: event.flags,
                keyCode: keyCode
            ) else { return Unmanaged.passRetained(event) }
            FileHandle.standardError.write(
                Data("[mac-overflow-overview] key chord: \(request.command) \(request.args.joined(separator: " "))\n".utf8)
            )
            keyHandler?(request)
            return nil
        case .scrollWheel:
            if optionPressed { optionChordUsed = true }
            let decision = InputController.wheelDecision(
                flags: event.flags,
                dx: Int(event.getIntegerValueField(.scrollWheelEventDeltaAxis2)),
                dy: Int(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
            )
            if decision.step != 0 {
                pendingSteps += decision.step
                scheduleFlush()
            }
            return decision.consume ? nil : Unmanaged.passRetained(event)
        case .leftMouseDown, .rightMouseDown:
            if optionPressed { optionChordUsed = true }
            let point = Point(x: event.location.x, y: event.location.y)
            engine?.notePointerSelection(at: point, systemPicker: systemGestureOverlayActive)
            onCapsOverlayFocusRelease?()
            let decision = InputController.clickDecision(
                flags: event.flags,
                right: type == .rightMouseDown
            )
            if let action = decision.action { perform(action) }
            return decision.consume ? nil : Unmanaged.passRetained(event)
        case .leftMouseDragged:
            return Unmanaged.passRetained(event)
        case .leftMouseUp:
            return Unmanaged.passRetained(event)
        case .mouseMoved:
            let location = event.location
            let point = Point(x: location.x, y: location.y)
            if let engine {
                let zone = Self.overviewZoneTransition(
                    point: point,
                    monitorFrames: engine.store.monitors.map(\.frame),
                    armed: overviewZoneArmed,
                    active: !systemGestureOverlayActive
                )
                overviewZoneArmed = zone.armed
                if zone.trigger {
                    keyHandler?(Ipc.Request(command: "overview", args: ["toggle"]))
                    return Unmanaged.passRetained(event)
                }
            }
            if systemGestureOverlayActive || capsOverlayHoldsFocus?() == true {
                return Unmanaged.passRetained(event)
            }
            engine?.focusWindow(at: point)
            return Unmanaged.passRetained(event)
        default:
            return Unmanaged.passRetained(event)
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

    private static let capsLatchQueue = DispatchQueue(label: "mac-overflow-overview.caps-latch")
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
            if optionPressed { optionChordUsed = true }
            return
        }
        let relevant: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        let modifiers = event.flags.intersection(relevant)
        if modifiers == .maskAlternate {
            optionPressed = true
            optionPressedAt = CFAbsoluteTimeGetCurrent()
            optionChordUsed = false
            return
        }
        guard optionPressed else { return }
        optionPressed = false
        let duration = optionPressedAt.map { CFAbsoluteTimeGetCurrent() - $0 } ?? .infinity
        optionPressedAt = nil
        guard !optionChordUsed, duration <= 0.3 else {
            optionChordUsed = false
            optionTapCount = 0
            optionTapTimer?.invalidate()
            optionTapTimer = nil
            return
        }
        optionTapCount += 1
        if optionTapCount == 2, config.optionTapAction(tapCount: 3) == nil {
            let count = optionTapCount
            optionTapCount = 0
            optionTapTimer?.invalidate()
            optionTapTimer = nil
            if let action = config.optionTapAction(tapCount: count) {
                launchNewWindow(action)
            }
            return
        }
        optionTapTimer?.invalidate()
        optionTapTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { [weak self] _ in
            guard let self else { return }
            let count = self.optionTapCount
            self.optionTapCount = 0
            guard let action = self.config.optionTapAction(tapCount: count) else { return }
            self.launchNewWindow(action)
        }
        RunLoop.main.add(optionTapTimer!, forMode: .common)
    }

    static func launchArguments(
        _ argument: String,
        kittySockets: [String]? = nil
    ) -> [String] {
        var arguments = argument.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let index = arguments.firstIndex(of: "unix:/tmp/mykitty-*") else {
            return arguments
        }
        let sockets = kittySockets ?? recentKittySockets()
        guard let socket = sockets.first else {
            return ["--single-instance"]
        }
        arguments[index] = "unix:\(socket)"
        return arguments
    }

    static func recentKittySockets(directory: String = "/tmp") -> [String] {
        let directory = URL(fileURLWithPath: directory, isDirectory: true)
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls
            .filter { $0.lastPathComponent.hasPrefix("mykitty-") }
            .sorted {
                let lhs = (try? $0.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                let rhs = (try? $1.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                return lhs > rhs
            }
            .map(\.path)
    }

    static func launchWorkingDirectory(homeDirectory: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: homeDirectory, isDirectory: true)
    }

    private func launchNewWindow(_ action: Config.LaunchAction) {
        guard let appURL = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: action.bundleIdentifier
        ), let executableURL = Bundle(url: appURL)?.executableURL else {
            FileHandle.standardError.write(
                Data("[mac-overflow-overview] launch action app not found: \(action.bundleIdentifier)\n".utf8)
            )
            return
        }

        FileHandle.standardError.write(
            Data("[mac-overflow-overview] launch action: new window \(action.bundleIdentifier)\n".utf8)
        )
        engine?.focusArbiter.noteUserInteraction()
        let process = Process()
        process.executableURL = executableURL
        process.arguments = Self.launchArguments(action.argument)
        process.currentDirectoryURL = Self.launchWorkingDirectory()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            if process.arguments?.first == "--single-instance" {
                onFreshKittyLaunch?()
            }
        } catch {
            FileHandle.standardError.write(
                Data("[mac-overflow-overview] Option tap launch failed: \(error)\n".utf8)
            )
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
            guard steps != 0, let engine = self.engine else { return }
            engine.pan(
                monitorID: engine.inputMonitorID(),
                direction: steps > 0 ? 1 : -1,
                steps: abs(steps)
            )
        }
        RunLoop.main.add(flushTimer!, forMode: .common)
    }

    private func perform(_ action: ClickAction) {
        guard let engine else { return }
        switch action {
        case .workspace(let next):
            engine.switchToWorkspace(target: next ? .next : .previous, monitorID: nil)
        case .moveNode(let next, let follow):
            engine.moveNodeToWorkspace(target: next ? .next : .previous, follow: follow)
        }
    }
}

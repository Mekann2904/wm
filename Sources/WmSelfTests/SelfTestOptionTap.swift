import CoreGraphics
import Foundation
import WmCore
import WmKernel
import WmRuntime

extension SelfTest {
    mutating func optionTaps() {
        let registry = PluginTaps()
        var doubleEnabled = true
        let double = PluginTapSpec(
            count: 2,
            request: Ipc.Request(command: "launcher:double-tap"),
            isEnabled: { doubleEnabled }
        )
        let triple = PluginTapSpec(
            count: 3,
            request: Ipc.Request(command: "launcher:triple-tap"),
            isEnabled: { true }
        )
        var acceptedDouble = true
        var acceptedTriple = true
        let lines = capturedStderr {
            acceptedDouble = registry.add(double, owner: "launcher")
            acceptedTriple = registry.add(triple, owner: "launcher")
        }
        check(
            acceptedDouble && acceptedTriple && lines.isEmpty,
            "a plugin registers an option tap for 2 and for 3 without a line"
        )
        check(
            registry.request(count: 2) == double.request && registry.request(count: 3) == triple.request,
            "a registered tap count answers the request of the plugin that registered it"
        )
        doubleEnabled = false
        check(
            registry.request(count: 2) == nil && registry.request(count: 3) == triple.request,
            "a tap whose plugin reports it disabled answers nothing while the other count keeps answering"
        )
        doubleEnabled = true
        check(
            registry.request(count: 1) == nil && registry.request(count: 4) == nil,
            "an unregistered tap count answers nothing"
        )

        var acceptedZero = true
        var acceptedFour = true
        let countLines = capturedStderr {
            acceptedZero = registry.add(
                PluginTapSpec(count: 0, request: double.request, isEnabled: { true }), owner: "wallpaper"
            )
            acceptedFour = registry.add(
                PluginTapSpec(count: 4, request: double.request, isEnabled: { true }), owner: "wallpaper"
            )
        }
        check(
            !acceptedZero && !acceptedFour && registry.request(count: 1) == nil,
            "a tap count outside 2 or 3 is refused and leaves the table as it was"
        )
        check(
            countLines == [
                "[wm] plugin wallpaper: option tap count 0 refused: tap counts are 2 or 3",
                "[wm] plugin wallpaper: option tap count 4 refused: tap counts are 2 or 3",
            ],
            "that refusal names the owner, the count and the two counts a plugin may take"
        )

        var tookTwice = true
        let second = PluginTapSpec(
            count: 3,
            request: Ipc.Request(command: "wallpaper:toggle"),
            isEnabled: { true }
        )
        let twiceLines = capturedStderr { tookTwice = registry.add(second, owner: "wallpaper") }
        check(
            !tookTwice && registry.request(count: 3) == triple.request,
            "a second owner of a tap count is refused and the first owner keeps it"
        )
        check(
            twiceLines == [
                "[wm] plugin wallpaper: option tap 3 refused: "
                    + "plugin launcher registered it first (launcher:triple-tap)",
            ],
            "that refusal names both owners and the first owner's command"
        )

        let engine = Self.isolatedEngine(config: Config(), monitors: [])
        var outside = false
        let outsideLines = capturedStderr { outside = engine.add(optionTap: double) }
        check(
            !outside && outsideLines == [
                "[wm] option tap 2 refused: a plugin registers its taps while it is constructed",
            ],
            "a tap added outside the plugin's construction is refused with one line"
        )
        var inside = false
        let served = engine.serving("launcher") { () -> String? in
            inside = engine.add(optionTap: double)
            return engine.pluginBeingServed
        }
        check(
            inside && served == "launcher" && engine.pluginBeingServed == nil
                && engine.optionTaps.request(count: 2) == double.request,
            "inside engine.serving the tap is registered for that plugin, and no plugin is served afterwards"
        )
    }
}

extension SelfTest {
    /// The system disables a tap whose callback fell behind and the events of that time are
    /// lost. What the controller remembers of the option chord spans no such gap: a tap before
    /// it and one after it are not a double tap.
    mutating func aReenabledTapForgetsTheOptionTapsBeforeIt() {
        let engine = Self.isolatedEngine(config: Config(), monitors: [])
        let double = PluginTapSpec(count: 2, request: Ipc.Request(command: "double:tap"), isEnabled: { true })
        _ = engine.serving("doubler") { engine.add(optionTap: double) }
        let input = InputController()
        input.engine = engine
        var fired: [Ipc.Request] = []
        input.keyHandler = { fired.append($0) }
        let userInfo = Unmanaged.passUnretained(input).toOpaque()
        func option(_ flags: CGEventFlags) {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 58, keyDown: true) else { return }
            event.flags = flags
            _ = InputController.relay(type: .flagsChanged, event: event, userInfo: userInfo)
        }
        func tap() {
            option([.maskAlternate])
            option([])
        }
        tap()
        tap()
        check(fired == [double.request], "fixture: two taps in a row fire the double tap (\(fired.map(\.command)))")
        fired.removeAll()

        tap()
        let lines = capturedStderr {
            if let event = CGEvent(source: nil) {
                _ = InputController.relay(type: .tapDisabledByTimeout, event: event, userInfo: userInfo)
            }
        }
        check(lines.count == 1, "fixture: the re-enabling is announced once (\(lines))")
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let timeoutStamp = lines.first?.components(separatedBy: " at ").dropFirst().first?
            .split(separator: " ").first.map(String.init)
        check(
            timeoutStamp.flatMap { formatter.date(from: $0) } != nil,
            "the timeout line records the time of the timeout (\(lines))"
        )
        tap()
        check(fired.isEmpty,
              "a tap before the gap and one after it do not fire the double tap (\(fired.map(\.command)))")
        tap()
        check(fired == [double.request], "two taps after the gap fire the double tap again")

        var recovery = TapRecovery()
        recovery.begin()
        for attempt in 1..<TapRecovery.maxAttempts {
            check(
                recovery.record(enabled: false) == .retry && recovery.isPending,
                "failed enable \(attempt) keeps a bounded retry pending"
            )
        }
        check(
            recovery.record(enabled: false) == .failed(attempts: TapRecovery.maxAttempts) && !recovery.isPending,
            "recovery gives up after \(TapRecovery.maxAttempts) failed attempts instead of retrying forever"
        )
        recovery.begin()
        check(
            recovery.record(enabled: true) == .recovered(attempts: 1) && !recovery.isPending,
            "a tap that reports enabled ends recovery on the first attempt"
        )
        recovery.begin()
        recovery.cancel()
        check(
            !recovery.isPending && recovery.attempts == 0,
            "stopping input cancels a pending recovery so a stale tap is not retried"
        )
    }
}

extension SelfTest {
    mutating func heldChordsRespectSinglePressActions() {
        let input = InputController()
        let chord = Chord(modifiers: .command, keyCode: 12)
        let userInfo = Unmanaged.passUnretained(input).toOpaque()
        for (request, expected) in [
            (Ipc.Request(command: "close"), 1),
            (Ipc.Request(command: "prepare-restart"), 1),
            (Ipc.Request(command: "reload-config"), 1),
            (Ipc.Request(command: "focus", args: ["game"]), 1),
            (Ipc.Request(command: "focus", args: ["left"]), 2),
            (Ipc.Request(command: "panel:show", args: ["toggle"]), 1),
        ] {
            input.keyMap = KeyMap(user: [chord: request], plugins: PluginChords())
            var fired: [Ipc.Request] = []
            input.keyHandler = { fired.append($0) }
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 12, keyDown: true) else {
                check(false, "the fixture creates a key event")
                return
            }
            event.flags = .maskCommand
            for autorepeat in [Int64(0), 1] {
                event.setIntegerValueField(.keyboardEventAutorepeat, value: autorepeat)
                let result = InputController.relay(type: .keyDown, event: event, userInfo: userInfo)
                check(result == nil, "the chord consumes both press and repeat")
            }
            check(fired == Array(repeating: request, count: expected),
                  "held chord dispatch count: \(request.command) \(request.args) fired \(fired.count)")
        }
    }

    mutating func optionTapWatch() {
        var overlapping = OptionTapWatch()
        overlapping.optionPressed(at: 0)
        overlapping.chordUsed()
        overlapping.optionPressed(at: 0.1)
        check(overlapping.optionReleased(at: 0.2, awaitThird: false) == .idle,
              "a second Option key cannot erase the chord held on the first")
        overlapping.optionPressed(at: 1)
        overlapping.optionPressed(at: 1.4)
        check(overlapping.optionReleased(at: 1.5, awaitThird: false) == .idle,
              "a second Option key cannot turn a long press into a tap")
        let window = OptionTapWatch.window
        var immediate = OptionTapWatch()
        immediate.optionPressed(at: 0)
        let firstTap = immediate.optionReleased(at: 0.1, awaitThird: false)
        immediate.optionPressed(at: 0.2)
        let secondTap = immediate.optionReleased(at: 0.3, awaitThird: false)
        check(
            firstTap == .wait(window) && secondTap == .fire(2) && immediate.timerFired(at: 0.6) == .idle,
            "two taps fire at once when no three-tap handler exists: a 0.10 s tap at 0.00 s waits, "
                + "the tap at 0.20 s releases 2 at 0.30 s, before any \(window) s wait"
        )

        var waiting = OptionTapWatch()
        waiting.optionPressed(at: 0)
        _ = waiting.optionReleased(at: 0.1, awaitThird: true)
        waiting.optionPressed(at: 0.2)
        let secondWait = waiting.optionReleased(at: 0.3, awaitThird: true)
        check(
            secondWait == .wait(window) && waiting.timerFired(at: 0.6) == .fire(2),
            "with a three-tap handler the second tap waits \(window) s and then fires 2: "
                + "the tap released at 0.30 s fires at 0.60 s"
        )

        var three = OptionTapWatch()
        three.optionPressed(at: 0)
        _ = three.optionReleased(at: 0.1, awaitThird: true)
        three.optionPressed(at: 0.2)
        let secondOfThree = three.optionReleased(at: 0.3, awaitThird: true)
        three.optionPressed(at: 0.4)
        let thirdTap = three.optionReleased(at: 0.5, awaitThird: true)
        check(
            secondOfThree == .wait(window) && thirdTap == .wait(window) && three.timerFired(at: 0.8) == .fire(3),
            "a third tap within the \(window) s wait makes three: the taps at 0.00 s, 0.20 s and 0.40 s "
                + "fire 3 at 0.80 s"
        )

        // Four taps in a row are three and one more, not a count no handler asks for: the third
        // command fires at the window's end. (Dec 18: the count went to 4 and nothing fired.)
        var four = OptionTapWatch()
        for index in 0..<4 {
            four.optionPressed(at: Double(index) * 0.2)
            _ = four.optionReleased(at: Double(index) * 0.2 + 0.1, awaitThird: true)
        }
        check(
            four.timerFired(at: 0.9) == .fire(3),
            "a fourth tap within the window does not lose the three-tap command: four taps fire 3 at the window's end"
        )

        var straddling = OptionTapWatch()
        straddling.optionPressed(at: 0)
        _ = straddling.optionReleased(at: 0.1, awaitThird: false)
        straddling.optionPressed(at: 0.35)
        let windowEnd = straddling.timerFired(at: 0.4)
        let secondTapLate = straddling.optionReleased(at: 0.45, awaitThird: false)
        check(
            windowEnd == .idle && secondTapLate == .fire(2),
            "a second tap pressed inside the \(window) s window and released after it is still a double tap: "
                + "the window's end at 0.40 s waits for the press from 0.35 s, which releases 2 at 0.45 s"
        )

        var longPress = OptionTapWatch()
        longPress.optionPressed(at: 0)
        _ = longPress.optionReleased(at: 0.1, awaitThird: true)
        longPress.optionPressed(at: 0.2)
        let held = longPress.optionReleased(at: 0.6, awaitThird: true)
        check(
            held == .idle && longPress.timerFired(at: 0.9) == .idle,
            "a press longer than \(window) s resets the sequence: the 0.40 s press from 0.20 s to 0.60 s "
                + "drops the tap before it"
        )

        var chord = OptionTapWatch()
        chord.optionPressed(at: 0)
        _ = chord.optionReleased(at: 0.1, awaitThird: true)
        chord.optionPressed(at: 0.2)
        chord.chordUsed()
        let used = chord.optionReleased(at: 0.3, awaitThird: true)
        chord.optionPressed(at: 0.4)
        let afterChord = chord.optionReleased(at: 0.5, awaitThird: true)
        check(
            used == .idle && afterChord == .wait(window) && chord.timerFired(at: 0.8) == .fire(1),
            "a chord used while Option is held resets the sequence: the Option press at 0.20 s that became "
                + "a chord drops the tap before it, and the tap at 0.40 s counts 1"
        )

        var intervening = OptionTapWatch()
        intervening.optionPressed(at: 0)
        _ = intervening.optionReleased(at: 0.1, awaitThird: false)
        intervening.chordUsed()
        intervening.optionPressed(at: 0.2)
        let afterIntervening = intervening.optionReleased(at: 0.25, awaitThird: false)
        check(
            afterIntervening == .wait(window) && intervening.timerFired(at: 0.6) == .fire(1),
            "a key press or click between two Option taps resets the tap count instead of firing a double tap"
        )
    }
}

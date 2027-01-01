import Foundation

package struct OptionTapWatch {
    package init(pressedAt: CFAbsoluteTime? = nil, chordWasUsed: Bool = false, count: Int = 0) {
        self.pressedAt = pressedAt
        self.chordWasUsed = chordWasUsed
        self.count = count
    }
    package enum Step: Equatable {
        case idle
        case wait(Double)
        case fire(Int)
    }

    package static let window: Double = 0.3

    private var pressedAt: CFAbsoluteTime?
    private var chordWasUsed = false
    private var count = 0

    var isPressed: Bool { pressedAt != nil }

    package mutating func optionPressed(at time: CFAbsoluteTime) {
        guard !isPressed else { return }
        pressedAt = time
        chordWasUsed = false
    }

    package mutating func chordUsed() {
        if isPressed {
            chordWasUsed = true
        } else {
            count = 0
        }
    }

    package mutating func optionReleased(at time: CFAbsoluteTime, awaitThird: Bool) -> Step {
        guard let press = pressedAt else { return .idle }
        pressedAt = nil
        let used = chordWasUsed
        chordWasUsed = false
        guard !used, time - press <= Self.window else {
            count = 0
            return .idle
        }
        // No handler asks for more than three: a fourth tap is one more, not a count that
        // ends the sequence with nothing fired. (Dec 18)
        count = min(count + 1, 3)
        if count == 2, !awaitThird {
            count = 0
            return .fire(2)
        }
        return .wait(Self.window)
    }

    package mutating func timerFired(at _: CFAbsoluteTime) -> Step {
        // A press that began inside the window ends it: released quickly it is the next tap of
        // the sequence, held it drops what came before, and either way the release decides.
        guard !isPressed else { return .idle }
        let pending = count
        count = 0
        return pending == 0 ? .idle : .fire(pending)
    }
}

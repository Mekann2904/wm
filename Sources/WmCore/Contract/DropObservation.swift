import Foundation

/// A plugin's observation of landing slots, the answer of `observeDropTargets`.
public final class DropObservation {
    /// What ends the reports; the kernel sets it, `end()` runs it once.
    package var ended: (() -> Void)?

    package init() {}

    /// Ends the reports to the body of this observation; a second call does nothing.
    public func end() {
        let body = ended
        ended = nil
        body?()
    }
}

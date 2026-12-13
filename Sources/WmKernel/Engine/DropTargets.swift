import Foundation
import WmCore

extension Engine {
    /// Ends the report of a drag: nothing is a landing slot until a preview reports one.
    func clearDropTarget() {
        reportDropTarget(nil)
    }

    /// Tells every body that asked where a dragged window would land. A body that comes
    /// back through a preview would report inside its own report, without end: that report
    /// is dropped.
    package func reportDropTarget(_ target: DropTarget?) {
        guard !reportingDropTarget else {
            Trace.log("indicator report dropped: a body re-entered the preview path")
            return
        }
        reportingDropTarget = true
        defer { reportingDropTarget = false }
        dropTargets.send(target)
    }
}

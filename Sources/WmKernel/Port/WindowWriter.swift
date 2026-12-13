import Foundation
import WmCore

/// The two attributes a frame is written through.
public enum WriteAttribute {
    case size
    case position
}

/// What a frame write asks of the machine, one call each. The kernel's `FrameApplier` holds the
/// policy (what is queued, retried and read back) and comes here for every call: the write itself, the
/// timeout a batch of calls runs under, the frames a read-back finds, and the lane an application's
/// calls keep order on. `DarwinWindowWriter` answers from the machine and the kit's `ScriptedWriter`
/// from tables.
package protocol WindowWriter: AnyObject {
    /// Writes `attribute` of the window `record` holds to `frame`; false when the application refused.
    func setAttribute(_ attribute: WriteAttribute, of record: WindowRecord, to frame: Box) -> Bool
    /// The messaging timeout, in seconds, that the window `record` holds takes for the calls about to
    /// follow. The kernel says which: a batch's own, then the default.
    func setCallTimeout(_ record: WindowRecord, seconds: Double)
    /// The frames the window server lists for `ids`, read where the caller stands; a write is held
    /// against them.
    func probeFrames(_ ids: Set<WindowId>) -> [WindowId: Box]
    /// The lane of the application `pid`: the calls queued on it run one at a time, in order.
    func lane(for pid: pid_t) -> ApplicationLane
}

import Foundation
import WmCore

/// The two attributes a frame is written through.
public enum WriteAttribute {
    case size
    case position
}

/// What the kernel asks of an application's windows, one call each. `FrameApplier` holds the write
/// policy (what is queued, retried and read back) and comes here for the write itself, the timeout a
/// batch of calls runs under and the frames a read-back finds; the engine comes here to raise a
/// window, to focus one and to press a window's close button; every caller asks for the lane an
/// application's calls keep order on. `DarwinWindowWriter` answers from the machine and the kit's
/// `ScriptedWriter` from tables.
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
    /// Raises `record` above the application's other windows; false when the application refused.
    func raise(_ record: WindowRecord) -> Bool
    /// Raises the window `windowID` of the application `pid`, one the kernel holds no record of; false
    /// when the application lists none such or refused.
    func raise(windowID: WindowId, pid: pid_t) -> Bool
    /// Makes `record` its application's focused window, raising it first when `raise` is set.
    func focus(_ record: WindowRecord, raise: Bool)
    /// Presses the close button of the window `windowID` of the application `pid`, and only while that
    /// application still names it focused; false when it does not, or refused.
    func pressClose(windowID: WindowId, of pid: pid_t) -> Bool
    /// Asks the application `pid` to terminate gracefully (as Cmd+Q does); false when refused or gone.
    func terminate(pid: pid_t) -> Bool
}

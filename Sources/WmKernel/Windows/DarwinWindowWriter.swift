import ApplicationServices
import CoreGraphics
import Foundation
import WmCore

/// The machine's answer to a frame write: accessibility for the write and its timeout, the window
/// server for a read-back, the lane registry for the application's lane.
package final class DarwinWindowWriter: WindowWriter {
    package init() {}

    package func setAttribute(_ attribute: WriteAttribute, of record: WindowRecord, to frame: Box) -> Bool {
        let name: CFString
        let value: AXValue?
        switch attribute {
        case .size:
            var size = CGSize(width: frame.width, height: frame.height)
            name = kAXSizeAttribute as CFString
            value = AXValueCreate(.cgSize, &size)
        case .position:
            var point = CGPoint(x: frame.x, y: frame.y)
            name = kAXPositionAttribute as CFString
            value = AXValueCreate(.cgPoint, &point)
        }
        guard let value else { return false }
        return AXUIElementSetAttributeValue(record.element, name, value) == .success
    }

    package func setCallTimeout(_ record: WindowRecord, seconds: Double) {
        AXKernel.applyMessagingTimeout(record.element, seconds: Float(seconds))
    }

    package func probeFrames(_ ids: Set<WindowId>) -> [WindowId: Box] {
        AXKernel.windowServerFrames(ids)
    }

    package func lane(for pid: pid_t) -> ApplicationLane {
        ApplicationLane.of(pid: pid)
    }
}

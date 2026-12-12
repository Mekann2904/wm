import CoreGraphics
import Foundation

/// One window as the window server lists it: an id, an owner, a layer and a frame, with no AX element.
public struct CGWindowSnapshot {
    public let id: WindowId
    public let pid: pid_t
    public let layer: Int
    public let ownerName: String?
    public let bounds: Box?
    public let onScreen: Bool
}

public enum WindowList {
    /// The decode of the window server's list; asking the server stays with the kernel.
    public static func parse(_ raw: CFArray) -> [CGWindowSnapshot] {
        var snapshots: [CGWindowSnapshot] = []
        for case let dict as NSDictionary in (raw as NSArray) {
            guard let idNumber = dict.object(forKey: kCGWindowNumber) as? NSNumber
            else { continue }
            let bounds: Box?
            if let rect = dict.object(forKey: kCGWindowBounds) as? NSDictionary,
                let x = rect.object(forKey: "X") as? NSNumber,
                let y = rect.object(forKey: "Y") as? NSNumber,
                let width = rect.object(forKey: "Width") as? NSNumber,
                let height = rect.object(forKey: "Height") as? NSNumber
            {
                bounds = Box(
                    x: x.doubleValue, y: y.doubleValue,
                    width: width.doubleValue, height: height.doubleValue
                )
            } else {
                bounds = nil
            }
            snapshots.append(
                CGWindowSnapshot(
                    id: WindowId(idNumber.uintValue),
                    pid: (dict.object(forKey: kCGWindowOwnerPID) as? NSNumber)?.int32Value ?? -1,
                    layer: (dict.object(forKey: kCGWindowLayer) as? NSNumber)?.intValue ?? 0,
                    ownerName: dict.object(forKey: kCGWindowOwnerName) as? String,
                    bounds: bounds,
                    onScreen: (dict.object(forKey: kCGWindowIsOnscreen) as? NSNumber)?.boolValue ?? false
                )
            )
        }
        return snapshots
    }
}

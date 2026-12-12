import AppKit
import CoreGraphics
import Foundation

public typealias MonitorId = CGDirectDisplayID

public struct DisplayIdentity: Hashable {
    public let value: String

    package init(uuid: String?, runtime: MonitorId) {
        value = uuid.flatMap { UUID(uuidString: $0)?.uuidString } ?? "runtime:\(runtime)"
    }

    public init(value: String) {
        self.value = value
    }
}

public struct MonitorInfo {
    package static let barHeight: Double = 57

    public let id: MonitorId
    public let uuid: String?
    public let workArea: Box
    public let frame: Box
    public let backingScale: Double
    public let display: DisplayIdentity

    public init(
        id: MonitorId,
        workArea: Box,
        frame: Box,
        backingScale: Double = 1,
        uuid: String? = nil
    ) {
        self.id = id
        self.uuid = uuid
        self.workArea = workArea
        self.frame = frame
        self.backingScale = max(backingScale, 1)
        display = DisplayIdentity(uuid: uuid, runtime: id)
    }
    /// The identity `StatePersistence` keys a monitor by: its UUID, or the runtime id.
    public var displayIdentity: String { display.value }

    public static func all() -> [MonitorInfo] {
        var result: [MonitorInfo] = []
        let primaryMaxY = NSScreen.screens.first.map { screen in
            let frame = screen.frame
            return frame.origin.y + frame.height
        } ?? 0

        struct Candidate {
            let screen: NSScreen
            let displayID: MonitorId
            let isBuiltIn: Bool
        }
        let candidates = NSScreen.screens.compactMap { screen -> Candidate? in
            let deviceID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            guard let displayID = deviceID?.uint32Value else { return nil }
            return Candidate(screen: screen, displayID: displayID, isBuiltIn: CGDisplayIsBuiltin(displayID) == 1)
        }
        let anyBuiltIn = candidates.contains { $0.isBuiltIn }

        for candidate in candidates {
            let screen = candidate.screen
            let visible = screen.visibleFrame
            let full = screen.frame
            let barReserve = MonitorInfo.showsBar(isBuiltIn: candidate.isBuiltIn, anyBuiltInPresent: anyBuiltIn)
                ? barTopReservation(
                    nativeTopInset: full.maxY - visible.maxY,
                    barHeight: MonitorInfo.barHeight
                )
                : 0
            let workArea = Box(
                x: Double(visible.origin.x),
                y: Double(primaryMaxY - (visible.origin.y + visible.height) + barReserve),
                width: Double(visible.width),
                height: Double(visible.height - barReserve)
            )
            let frame = Box(
                x: Double(full.origin.x),
                y: Double(primaryMaxY - (full.origin.y + full.height)),
                width: Double(full.width),
                height: Double(full.height)
            )
            result.append(
                MonitorInfo(
                    id: candidate.displayID,
                    workArea: workArea,
                    frame: frame,
                    backingScale: Double(screen.backingScaleFactor),
                    uuid: CGDisplayCreateUUIDFromDisplayID(candidate.displayID).map {
                        CFUUIDCreateString(nil, $0.takeRetainedValue()) as String
                    }
                )
            )
        }
        return result
    }

    public static func barTopReservation(
        nativeTopInset: Double,
        barHeight: Double
    ) -> Double {
        max(0, barHeight - nativeTopInset)
    }

    public static func showsBar(isBuiltIn: Bool, anyBuiltInPresent: Bool) -> Bool {
        isBuiltIn || !anyBuiltInPresent
    }
}

import Foundation
@testable import WmCore

/// A region owner a test writes: its fields answer the kernel, its hooks record what the
/// kernel asked and let a test act from inside an answer. Everything it leaves unset is the
/// answer of a region nobody owns.
public final class ScriptedRegion: RegionExtension {
    /// The source its claim answered; a test sets it after the claim.
    public var source: (any RegionSource)?
    public var reservation: RegionReservation?
    public var windows: Set<WindowId> = []
    /// Runs from inside `settle`, with the source.
    public var onSettle: ((any RegionSource) -> Void)?
    /// How many restores resizes of region windows armed, and how many ran.
    public private(set) var restoresArmed = 0
    public private(set) var restoresRun = 0

    public init() {}

    public var regionMonitor: MonitorId? {
        reservation?.monitor
    }

    public var regionReservation: RegionReservation? {
        reservation
    }

    public var regionWindows: Set<WindowId> {
        windows
    }

    public func regionWindow(_ id: WindowId) -> Bool {
        windows.contains(id)
    }

    public func settle(now: CFAbsoluteTime, changed: Bool, locations: WindowLocations?) {
        if let source { onSettle?(source) }
    }

    public func resizeBegan(_ id: WindowId) -> (() -> Void)? {
        restoresArmed += 1
        return { [self] in restoresRun += 1 }
    }
}

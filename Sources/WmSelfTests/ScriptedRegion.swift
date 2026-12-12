import Foundation
@testable import WmCore
@testable import WmKernel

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

    /// The region's frame on its display, nil when it holds no area.
    public var frame: Box?

    /// Whether the owner holds a window back until the kernel knows its title, as a dock
    /// with a title filter does.
    public var waitsForTitles = false

    public func disposition(of record: WindowRecord, titleKnown: Bool) -> RegionDisposition {
        guard waitsForTitles, !titleKnown else { return .unowned }
        return .pending(grace: 0.4)
    }

    /// Takes a window a test hands it, as an owner that claimed one does.
    @discardableResult public func claim(_ record: WindowRecord) -> Bool {
        windows.insert(record.windowID)
        return true
    }

    public func regionContains(_ point: Point) -> Bool {
        frame?.contains(point) ?? false
    }

    public func cover(of workArea: Box, on monitor: MonitorInfo) -> Box? {
        frame
    }

    public func regionHoverTarget(at point: Point) -> WindowId? {
        regionContains(point) ? reservation?.selected : nil
    }

    public func settle(now: CFAbsoluteTime, changed: Bool, locations: WindowLocations?) {
        if let source { onSettle?(source) }
    }

    /// Puts the region's width back before each preview of the gesture, as a dock does with its
    /// saved width; the kernel runs the restore when the gesture is cancelled.
    public func resizeBegan(_ id: WindowId) -> (() -> Void)? {
        restoresArmed += 1
        let display = source?.monitors.first { $0.id == regionMonitor }?.display
        let before = display.flatMap { source?.regionWidth(on: $0) }
        return { [self] in
            restoresRun += 1
            if let display, let before, let source { source.setRegionWidth(before, on: display) }
        }
    }

    /// What separates the region's answers to follow-mouse; a test changes it to age them.
    public var focusKey = "scripted"

    public var regionFocusKey: AnyHashable {
        focusKey
    }

    /// The displays the kernel asked a shutdown restore for.
    public private(set) var shutdownAsks: [MonitorId] = []

    /// What the owner keeps with a context, as it encodes it.
    private struct Kept: Codable {
        var windows: [WindowId] = []
    }

    /// A context state of this owner holding `windows`, for a test to file away.
    public static func contextState(windows: [WindowId]) -> RegionContextState {
        RegionContextState(encoded: (try? JSONEncoder().encode(Kept(windows: windows))) ?? Data("{}".utf8))
    }

    private static func kept(_ state: RegionContextState?) -> Kept? {
        state.flatMap { try? JSONDecoder().decode(Kept.self, from: $0.encoded) }
    }

    public func archivedWindows(in state: RegionContextState?) -> [WindowId] {
        Self.kept(state)?.windows ?? []
    }

    public func shutdownRestore(on monitor: MonitorInfo) -> (frame: Box, windows: [WindowId])? {
        shutdownAsks.append(monitor.id)
        guard reservation?.monitor == monitor.id, let frame else { return nil }
        return (frame, Array(windows))
    }
}

extension SelfTest {
    /// Claims the region of `engine` for a scripted owner keeping a reservation and
    /// `windows`, as a plugin's construction claims; nil when the standing owner keeps it.
    static func claimScriptedRegion(
        _ engine: Engine, monitor: MonitorId, width: Double, open: Bool = true,
        reserves: Bool = true, maximized: Bool = false, selected: WindowId? = nil,
        windows: [WindowId] = [], frame: Box? = nil
    ) -> ScriptedRegion? {
        let owner = ScriptedRegion()
        owner.reservation = RegionReservation(
            monitor: monitor, width: width, open: open, reserves: reserves, maximized: maximized,
            selected: selected
        )
        owner.windows = Set(windows)
        owner.frame = frame
        let claimed: Bool = engine.serving("scripted region") {
            guard let source = engine.claim(region: owner) else { return false }
            owner.source = source
            return true
        }
        return claimed ? owner : nil
    }

    /// The scripted owner of the region of `engine`.
    static func scriptedRegion(of engine: Engine) -> ScriptedRegion {
        engine.regionAsks.owner as! ScriptedRegion
    }
}

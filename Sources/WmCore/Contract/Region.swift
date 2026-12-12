import Foundation

/// What the layout needs to know about the reserved region: a value the owner answers, never
/// state the kernel keeps. The `panel` plugin's dock is the build's reserved region.
public struct RegionReservation: Equatable {
    /// The display the region is docked on.
    public let monitor: MonitorId
    /// The docked width, before the gap the layout leaves beside it.
    public let width: Double
    /// The dock stands open, with or without a window in it.
    public let open: Bool
    /// The tiling area gives the region its width now: open, not maximized, and holding a window
    /// or waiting for one.
    public let reserves: Bool
    /// Maximized covers the tiling area instead of reserving it.
    public let maximized: Bool
    /// The slot's window, docked or parked.
    public let selected: WindowId?
    /// The window shown in the region: the selected one while the dock is open.
    public var shown: WindowId? { open ? selected : nil }

    public init(
        monitor: MonitorId, width: Double, open: Bool, reserves: Bool, maximized: Bool,
        selected: WindowId?
    ) {
        self.monitor = monitor
        self.width = width
        self.open = open
        self.reserves = reserves
        self.maximized = maximized
        self.selected = selected
    }
}

/// What `status` reports of the region; nil when the build configures none.
public struct RegionStatus {
    public var open: Bool
    public var selected: WindowId?
    public var width: Double
    public var reservedWidth: Double
    public var maximized: Bool

    public init(open: Bool, selected: WindowId?, width: Double, reservedWidth: Double, maximized: Bool) {
        self.open = open
        self.selected = selected
        self.width = width
        self.reservedWidth = reservedWidth
        self.maximized = maximized
    }
}

/// Where every window is placed when a pass runs: the owner asks the kernel, never keeps it.
public typealias WindowLocations = [WindowId: (monitor: MonitorId, index: Int)]

/// The owner's state for one Space context: archived with the context and handed back
/// untouched when the context is installed again. The kernel keeps it and never reads it.
public struct RegionContextState {
    public let encoded: Data

    public init(encoded: Data) {
        self.encoded = encoded
    }
}

/// What the owner does with a window the kernel just saw.
public enum RegionDisposition: Equatable {
    /// The kernel places it.
    case unowned
    /// The owner decides once the window's title is known: the kernel holds the window out of
    /// its layout until the title lands or `grace` seconds pass, then asks again.
    case pending(grace: CFTimeInterval)
    /// The owner takes the window on `monitor`, once no transition runs there.
    case claim(MonitorId)
}

/// What the user asks of the region: to open, to close, or to switch.
public enum RegionOpen {
    case on, off, toggle
}

/// What a fill of the region asks: the cover of the tiling area, set or toggled.
public enum RegionFill {
    case on
    case off
    case toggle
}

/// What identifies a monitor's context, its Space and its displays, as long as it stands.
public struct RegionEpoch: Equatable {
    public let monitor: MonitorId
    public let generation: UInt64
}

/// What only the owner of a region reads of the kernel and asks of it. Everything another plugin
/// reads too it reads through its host. Reads are values. The asks are the kernel's mutations;
/// a claim that ended makes none, and an ask nested in an answer the kernel waits for is queued
/// to the end of that pass.
public protocol RegionSource: AnyObject {
    /// The monitor `id` names, nil when the kernel has none.
    func monitor(with id: MonitorId) -> MonitorInfo?
    /// The monitor that contains `point`, nil for none.
    func monitor(at point: Point) -> MonitorInfo?
    /// The monitors the kernel knows, in its order.
    var monitors: [MonitorInfo] { get }
    /// The native Space a monitor shows, nil when the session has none.
    func spaceID(for monitor: MonitorId) -> Int?
    /// The kernel's records, by window.
    var records: [WindowId: WindowRecord] { get }
    /// The windows plugins claimed as floating.
    var floatingWindowIDs: Set<WindowId> { get }
    /// Whether `id` belongs to the region's owner or to a plugin's floating claim: the windows
    /// the kernel's placement leaves alone.
    func owns(_ id: WindowId) -> Bool
    /// The window the kernel takes as focused.
    var focusedWindowID: WindowId? { get }
    /// The pointer in the kernel's screen coordinates, nil when it cannot be read.
    func pointerLocation() -> Point?
    /// The frame last written for `id`.
    func lastAppliedFrame(of id: WindowId) -> Box?
    /// The monitor and workspace index of the column that holds `id`, nil when none does.
    func tiledAssignment(of id: WindowId) -> (monitor: MonitorId, index: Int)?
    /// Where a workspace holds `id`, as a layout member, a column or a float; nil when none does.
    func assignment(of id: WindowId, in locations: WindowLocations?) -> (monitor: MonitorId, index: Int)?
    /// Where every window is placed now.
    func placement() -> WindowLocations
    /// Whether the kernel parks a window of `frame`'s place and size.
    func isParked(_ frame: Box) -> Bool
    /// Whether the kernel admits `record` on `monitor`, or on the monitor it asks for itself:
    /// neither foreign to the Space nor hibernated, with a workspace to land in.
    func admits(_ record: WindowRecord, on monitor: MonitorInfo?, locations: WindowLocations?) -> Bool
    /// Records that `record` was admitted as `admits` says: a window without a Space takes the
    /// one it landed in.
    func stampAdmission(_ record: WindowRecord, on monitor: MonitorInfo?, locations: WindowLocations?)
    /// Identifies the monitor's context as it is now.
    func contextEpoch(on monitor: MonitorId) -> RegionEpoch
    /// Whether the context `epoch` identifies still stands.
    func isCurrent(_ epoch: RegionEpoch) -> Bool

    /// The kernel's clock: the owner stamps with it, never with the wall clock's.
    var clock: () -> CFAbsoluteTime { get }
    /// Where the owner arms its deadlines; a test fires them by hand.
    var deadlines: DeadlineScheduler { get }
    /// Whether the build's transitions animate a relayout.
    var transitionsAnimate: Bool { get }
    /// The frames the window server lists for `ids`.
    func windowServerFrames(of ids: Set<WindowId>) -> [WindowId: Box]

    /// Writes `frame` for `id`, a window the owner holds.
    func applyFrame(_ id: WindowId, _ frame: Box, on monitor: MonitorId?, forceSize: Bool)
    /// Where a window of `record`'s size parks on `monitor`, at the bottom right.
    func parkFrame(for record: WindowRecord, on monitor: MonitorInfo) -> Box
    /// The kernel forgets `id` whole: record, write memo, gesture state and placement.
    func forget(_ id: WindowId)
    /// The kernel forgets `id`'s record, write memo and gesture state, and nothing else.
    func forgetRecord(of id: WindowId)
    /// Lays every monitor out again.
    func relayoutAll(animated: Bool)
    /// Lays `monitor` out again.
    func relayout(monitor: MonitorId)
    /// Raises the region's shown window above a solitary pin.
    func raiseShownWindow()
    /// Tells the decoration providers to hide (the region covers the tiling area).
    func hideDecorations()
    /// Tells the kernel's observers the region or its windows changed.
    func regionChanged()
    /// Writes the kernel's state file.
    func persist()
    /// Ends a user's command: the kernel audits the mutations it made.
    func commit()
    /// The kernel's notices that the reserved region or one of its windows changed.
    var regionChanges: Observers { get }
    /// The configuration the kernel runs with, current whenever the kernel asks the owner.
    var configuration: Config { get }
}

public extension RegionSource {
    /// Writes `frame` for `id` with the kernel's default scope and size.
    func applyFrame(_ id: WindowId, _ frame: Box) {
        applyFrame(id, frame, on: nil, forceSize: false)
    }
}

/// The region's owner. Answers are pure and synchronous values; the kernel asks during its own
/// passes and keeps nothing of the region but the value it was handed. The two writes are the
/// routes other plugins use through the host.
public protocol RegionExtension: AnyObject {
    /// The display the region is docked on; nil when it is docked on none.
    var regionMonitor: MonitorId? { get }
    /// The region as the layout composes it; nil while the owner keeps no state.
    var regionReservation: RegionReservation? { get }
    /// The region's own windows, docked or parked.
    var regionWindows: Set<WindowId> { get }

    /// What `status` reports; nil when the build configures no region.
    var regionStatus: RegionStatus? { get }
    /// Changes whenever a hover over the region could resolve to another window.
    var regionFocusKey: AnyHashable { get }
    /// Whether `id` is one of the region's own windows.
    func regionWindow(_ id: WindowId) -> Bool
    /// Whether `point` lies over the shown window or its frame.
    func regionContains(_ point: Point) -> Bool
    /// The window a hover over the region resolves to, when there is one.
    func regionHoverTarget(at point: Point) -> WindowId?
    /// What the owner does with a window the kernel just saw or probed, and what it does with
    /// a held window once the kernel asks again. An answer is a value: the owner changes nothing.
    func disposition(of record: WindowRecord, titleKnown: Bool) -> RegionDisposition
    /// Takes a window the disposition claimed; false when the owner no longer can.
    @discardableResult
    func claim(_ record: WindowRecord) -> Bool
    /// Before a pass lays the windows out, and on a user's request: the owner claims the
    /// windows it can. Answers whether it took any.
    @discardableResult
    func claimVacant(explicit: Bool, locations: WindowLocations?) -> Bool
    /// A pass over the windows ended (`changed`) or a tick found nothing changed: the owner
    /// drops what died, claims what is vacant and keeps its content recovered.
    func settle(now: CFAbsoluteTime, changed: Bool, locations: WindowLocations?)
    /// The kernel published a layout on `monitor`: the owner places the windows it owns there.
    func layoutPublished(on monitor: MonitorInfo)
    /// The settings were reloaded: the owner brings its slots in line with them.
    func settingsChanged()
    /// The user began resizing `id`: the owner answers how to put its region back before each
    /// preview of the gesture, or nil when it has nothing to put back.
    func resizeBegan(_ id: WindowId) -> (() -> Void)?
    /// A live preview of the user's resize of a window the owner owns.
    func resizePreviewed(_ id: WindowId)
    /// The user's resize of a window the owner owns ended.
    func resizeEnded(_ id: WindowId)
    /// A gesture on `id`, a window the owner owns, ended anywhere but at a target: the owner
    /// puts the window back.
    func gestureCancelled(_ id: WindowId)
    /// The user dragged the edge between the tiling area and the region by `delta` points on
    /// `monitor`: right is positive. `live` previews, the end applies.
    func boundaryResized(on monitor: MonitorInfo, delta: Double, live: Bool)
    /// The Space context on `monitor` is archived: the owner's state for it goes along.
    func contextWillArchive(on monitor: MonitorId) -> RegionContextState?
    /// The owner's state for a context that holds none of its windows on `display`.
    func contextWithoutWindows(on display: DisplayIdentity?) -> RegionContextState?
    /// The Space context on `monitor` is installed: `state` is what the owner handed over
    /// when the context was archived or hibernated, nil when it never had one. `surviving`
    /// tells whether the kernel knows a window of it in this context.
    func contextInstalled(_ state: RegionContextState?, on monitor: MonitorId, surviving: (WindowId) -> Bool)
    /// The width the owner archived with a context, and the windows of it: what the kernel's
    /// state file holds and restores on the owner's behalf.
    func archivedWidth(in state: RegionContextState?) -> Double?
    func archivedWindows(in state: RegionContextState?) -> [WindowId]
    /// The width the owner keeps per display, for the kernel's state file to hold.
    var widthsByDisplay: [DisplayIdentity: Double] { get }
    /// The state file held widths by display identity, and one for a monitor's context: the
    /// owner takes them.
    func restoreWidths(_ widths: [DisplayIdentity: Double])
    func restoreWidth(_ width: Double, for display: DisplayIdentity)
    /// What the owner's windows of the current context on `monitor` take when the daemon
    /// stops, instead of their parked frame; nil when it keeps no region there.
    func shutdownRestore(on monitor: MonitorInfo) -> (frame: Box, windows: [WindowId])?
    /// The displays change from `old` to `new`: the context of `affected` monitors is
    /// archived and installed again, `retired` monitors go away. The owner may name more.
    func displaysWillChange(from old: [MonitorInfo], to new: [MonitorInfo], affected: inout Set<MonitorId>, retired: inout Set<MonitorId>)
    /// The monitor whose region is `window`'s or holds `point`, when there is one.
    func regionMonitor(window: WindowId?, at point: Point?) -> MonitorId?
    /// Opens or closes the region where the owner keeps it: the user's button and command.
    func setOpen(_ open: RegionOpen)
    /// Moves the region `delta` slots on, when the owner has more than one.
    func cycle(_ delta: Int)
    /// The kernel forgot `id`: the owner lets go of whatever it kept for that window.
    func windowForgotten(_ id: WindowId)
    /// `id`, a window the owner owns, was reported destroyed: the owner decides whether it
    /// lets go of it.
    func windowDestroyed(_ id: WindowId)
    /// The cover of the work area that hides the reserved region while a workspace slides;
    /// nil when the region reserves nothing on `monitor`.
    func cover(of workArea: Box, on monitor: MonitorInfo) -> Box?
    /// Fills the region on `monitor`, when the region is docked there.
    func setRegionFill(_ fill: RegionFill, on monitor: MonitorId)
    /// Closes the region on `monitor`, when the region is docked there.
    func dismissRegion(on monitor: MonitorId)

}

/// The answers of a region nobody owns. An owner writes only what it changes: a region
/// extension that overrides nothing is docked on no display, owns no window and answers every
/// hook with silence.
public extension RegionExtension {

    public var regionMonitor: MonitorId? {
        nil
    }
    public var regionReservation: RegionReservation? {
        nil
    }
    public var regionWindows: Set<WindowId> {
        []
    }
    public var regionStatus: RegionStatus? {
        nil
    }
    public var regionFocusKey: AnyHashable {
        "vacant"
    }
    public func regionWindow(_ id: WindowId) -> Bool {
        false
    }
    public func regionContains(_ point: Point) -> Bool {
        false
    }
    public func regionHoverTarget(at point: Point) -> WindowId? {
        nil
    }
    public func disposition(of record: WindowRecord, titleKnown: Bool) -> RegionDisposition {
        .unowned
    }
    public func claim(_ record: WindowRecord) -> Bool {
        false
    }
    public func claimVacant(explicit: Bool, locations: WindowLocations?) -> Bool {
        false
    }
    public func settle(now: CFAbsoluteTime, changed: Bool, locations: WindowLocations?) {}
    public func layoutPublished(on monitor: MonitorInfo) {}
    public func settingsChanged() {}
    public func resizeBegan(_ id: WindowId) -> (() -> Void)? {
        nil
    }
    public func resizePreviewed(_ id: WindowId) {}
    public func resizeEnded(_ id: WindowId) {}
    public func gestureCancelled(_ id: WindowId) {}
    public func boundaryResized(on monitor: MonitorInfo, delta: Double, live: Bool) {}
    public func contextWillArchive(on monitor: MonitorId) -> RegionContextState? {
        nil
    }
    public func contextWithoutWindows(on display: DisplayIdentity?) -> RegionContextState? {
        nil
    }
    public func contextInstalled(_ state: RegionContextState?, on monitor: MonitorId, surviving: (WindowId) -> Bool) {}
    public func archivedWidth(in state: RegionContextState?) -> Double? {
        nil
    }
    public func archivedWindows(in state: RegionContextState?) -> [WindowId] {
        []
    }
    public var widthsByDisplay: [DisplayIdentity: Double] {
        [:]
    }
    public func restoreWidths(_ widths: [DisplayIdentity: Double]) {}
    public func restoreWidth(_ width: Double, for display: DisplayIdentity) {}
    public func shutdownRestore(on monitor: MonitorInfo) -> (frame: Box, windows: [WindowId])? {
        nil
    }
    public func displaysWillChange(from old: [MonitorInfo], to new: [MonitorInfo], affected: inout Set<MonitorId>, retired: inout Set<MonitorId>) {}
    public func regionMonitor(window: WindowId?, at point: Point?) -> MonitorId? {
        nil
    }
    public func setOpen(_ open: RegionOpen) {}
    public func cycle(_ delta: Int) {}
    public func windowForgotten(_ id: WindowId) {}
    public func windowDestroyed(_ id: WindowId) {}
    public func cover(of workArea: Box, on monitor: MonitorInfo) -> Box? {
        nil
    }
    public func setRegionFill(_ fill: RegionFill, on monitor: MonitorId) {}
    public func dismissRegion(on monitor: MonitorId) {}
}

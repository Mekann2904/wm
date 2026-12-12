import AppKit
import Foundation
@testable import WmCore

/// A kernel for the suite of a region's owner: isolated displays, a clock and deadlines a test
/// fires by hand, and the claim a plugin's construction makes. The engine itself is not
/// exposed: the members below are the kernel's own changes, made the way the daemon makes
/// them, and what the kernel keeps, read as a plugin's suite reads it.
public final class RegionKernelFixture {
    public let host: any PluginHost
    /// The first display.
    public let monitor: MonitorInfo
    public let monitors: [MonitorInfo]
    /// Every deadline the kernel and the owner armed, for the test to fire by hand.
    public let deadlines: RecordingDeadlines

    let engine: Engine

    /// A kernel on `monitors` under `config`; nothing in it waits for time to pass.
    public init(
        monitors: [MonitorInfo] = MonitorInfo.all(), config: Config = Config(),
        clock: @escaping () -> CFAbsoluteTime = CFAbsoluteTimeGetCurrent,
        windowList: @escaping (Set<WindowId>) -> [AXKernel.CGWindowSnapshot]? = SelfTest.fixtureWindowList,
        deadlines: RecordingDeadlines = RecordingDeadlines()
    ) {
        let engine = SelfTest.isolatedEngine(
            config: config, monitors: monitors, clock: clock, windowList: windowList,
            deadlines: deadlines.scheduler
        )
        engine.stateWriter = StateWriter { _ in true }
        self.engine = engine
        self.deadlines = deadlines
        host = PluginHostHandle(engine: engine, owner: "fixture")
        monitor = monitors[0]
        self.monitors = monitors
    }

    /// Claims the region for the owner `make` builds with its source, the way a plugin's
    /// `init` does; nil when the region has an owner, and nothing is built.
    public func claim<Owner: RegionExtension>(_ make: (any RegionSource) -> Owner) -> Owner? {
        construct { host.claim(region: make) }
    }

    /// Claims the region for `owner` and answers the source it reads and asks the kernel
    /// through, or nil when the region has an owner.
    @discardableResult public func claim(_ owner: any RegionExtension) -> (any RegionSource)? {
        construct { host.claim(region: owner) }
    }

    /// Runs `body` as the plugin's construction: the window in which it claims and registers.
    public func construct<T>(_ body: () -> T) -> T {
        engine.serving("fixture", body)
    }

    /// The source the standing claim answered.
    public var claimedSource: any RegionSource {
        engine.regionSource
    }

    /// Ends the claim of `owner`, as the plugin's resignation does.
    public func resign(_ owner: any RegionExtension) {
        construct { engine.release(region: owner) }
    }

    // MARK: What the kernel keeps

    /// The current owner's reservation.
    public var regionReservation: RegionReservation? {
        engine.region.regionReservation
    }

    /// Whether the region's owner holds `window`.
    public func regionWindow(_ window: WindowId) -> Bool {
        engine.region.regionWindow(window)
    }

    /// How many answers of the owner the kernel is inside.
    public var askingRegion: Int {
        engine.askingRegion
    }

    /// How many effects the owner asked for from inside an answer and the kernel still holds.
    public var queuedRegionEffects: Int {
        engine.queuedRegionEffects.order.count
    }

    /// Asks the owner to settle, as the end of a pass of the kernel does.
    public func settle(now: CFAbsoluteTime = 0, changed: Bool = true) {
        _ = engine.region.settle(now: now, changed: changed, locations: nil)
    }

    /// Places the windows that had no place, as recovery does; answers the displays it laid out.
    @discardableResult public func recoverUnassignedWindows() -> Set<MonitorId> {
        engine.recoverUnassignedWindows()
    }

    /// The frame the kernel last wrote for `window`, if it has written one.
    public func lastAppliedFrame(of window: WindowId) -> Box? {
        engine.lastApplied[window]
    }

    /// The area the layout fills on `monitor`, beside the region's reservation.
    public func tilingArea(for monitor: MonitorInfo) -> Box {
        engine.tilingArea(for: monitor)
    }

    /// The record the kernel keeps for `window`.
    public func record(_ window: WindowId) -> WindowRecord? {
        engine.catalog.records[window]
    }

    /// Whether the region's owner or a plugin's floating claim holds `window`.
    public func isOwned(_ window: WindowId) -> Bool {
        engine.isOwned(window)
    }

    /// Whether the kernel holds `window` back while the region's owner waits for its title.
    public func regionHolds(_ window: WindowId) -> Bool {
        engine.regionHolds(window)
    }

    /// The windows waiting for the region's owner's answer, in the order they came.
    public var pendingRegionClaims: [WindowId] {
        engine.deferred.regionClaims
    }

    /// The windows whose frame writes the kernel gave up on.
    public var gaveUpWrites: Set<WindowId> {
        get { engine.gaveUpWrites }
        set { engine.gaveUpWrites = newValue }
    }

    /// The window the kernel holds focused.
    public var focusedWindowID: WindowId? {
        get { engine.focusedWindowID }
        set { engine.focusedWindowID = newValue }
    }

    /// The Space the session shows, as the daemon learns it.
    public var activeSpaceID: Int? {
        get { engine.activeSpaceID }
        set { engine.activeSpaceID = newValue }
    }

    /// The Space each display shows.
    public var spaceOfDisplay: [MonitorId: Int] {
        get { engine.spaceOfDisplay }
        set { engine.spaceOfDisplay = newValue }
    }

    /// The displays whose layout the kernel holds back.
    public var suspendedDisplays: Set<MonitorId> {
        get { engine.suspendedDisplays.ids }
        set {
            engine.suspendedDisplays = SuspendedDisplays()
            for id in newValue { engine.suspendedDisplays.suspend(id, because: .nonUserSpace) }
        }
    }

    /// The observers told that the reserved region or its windows changed.
    public var regionChanged: Observers {
        engine.regionChanged
    }

    /// The kernel's configuration as it is now.
    public var configuration: Config {
        engine.config
    }

    /// The layout policy the kernel applies on `monitor`.
    public func modelPolicy(on monitor: MonitorId? = nil) -> LayoutPolicy {
        engine.modelPolicy(on: monitor)
    }

    /// Where a tiled window sits: its display and column.
    public func tiledAssignment(of window: WindowId) -> (monitor: MonitorId, index: Int)? {
        engine.tiledAssignment(of: window)
    }

    /// Where a window sits once the locations are composed, nil when it has no place.
    public func assignment(of window: WindowId, in locations: WindowLocations?) -> (monitor: MonitorId, index: Int)? {
        engine.assignment(of: window, in: locations)
    }

    /// The boxes the kernel resolves for the windows of a workspace.
    public func resolveTargetBoxes(monitor: MonitorInfo, workspaceIndex: Int) -> [WindowId: Box] {
        engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: workspaceIndex)
    }

    /// The workspaces of a display, as a plugin's host lists them.
    public func workspaces(for monitor: MonitorId) -> [Workspace] {
        engine.store.workspaces(for: monitor)
    }

    /// What the kernel would save now.
    public func snapshotForPersistence() -> StatePersistence.Snapshot {
        engine.snapshotForPersistence()
    }

    // MARK: Seams

    /// What answers when the kernel reads the frames the window server holds.
    public var readWindowServerFrames: (Set<WindowId>) -> [WindowId: Box] {
        get { engine.readWindowServerFrames }
        set { engine.readWindowServerFrames = newValue }
    }

    /// What answers when the kernel asks where the pointer is.
    public var readPointerLocation: (() -> Point?)? {
        get { engine.readPointerLocation }
        set { engine.readPointerLocation = newValue }
    }

    /// What answers each frame write before it is made; false refuses it.
    public var onWrite: ((WindowId, CFString, Box) -> Bool)? {
        get { engine.applier.onWrite }
        set { engine.applier.onWrite = newValue }
    }

    /// What answers when the applier reads a frame back; nil leaves the window server's read.
    public var probeFrames: ((Set<WindowId>) -> [WindowId: Box])? {
        get { engine.applier.probeFrames }
        set { engine.applier.probeFrames = newValue ?? AXKernel.windowServerFrames }
    }

    /// Forgets every frame write the kernel queued for the process `pid`.
    public func forgetWrites(pid: pid_t) {
        engine.applier.forget(pid: pid)
    }

    // MARK: The kernel's changes, as the daemon makes them

    /// Registers `record` with the kernel, as the daemon's first sight of a window does.
    public func register(_ record: WindowRecord) {
        engine.catalog.register(record)
    }

    /// A window appeared: registered and adopted, as the daemon does.
    public func newcomer(_ record: WindowRecord) {
        engine.catalog.register(record)
        engine.adoptCreatedWindow(record)
    }

    /// The kernel learned the title of `window`: the region's owner is asked again.
    public func titleKnown(_ window: WindowId) {
        engine.regionTitleKnown(window)
    }

    /// Forgets `window`, as its process ending does.
    public func forget(_ window: WindowId) {
        engine.forgetWindow(window)
    }

    /// Lays `monitor` out again.
    public func relayout(_ monitor: MonitorInfo, animated: Bool = false) {
        engine.relayout(monitor: monitor, animated: animated)
    }

    /// The session changed Space.
    public func sessionSpaceDidChange() {
        engine.sessionSpaceDidChange()
    }

    /// The displays of the session became `new`.
    @discardableResult public func updateDisplayContexts(to new: [MonitorInfo]) -> Set<MonitorId> {
        engine.updateDisplayContexts(to: new)
    }

    /// The user resized `window`; live while the gesture lasts.
    public func applyUserResize(_ window: WindowId, live: Bool) {
        engine.applyUserResize(id: window, live: live)
    }

    /// A resize gesture on `window` began.
    public func beginResize(_ window: WindowId) {
        engine.changes.beginResize(window)
    }

    /// The kernel undid what a gesture on `monitor` changed, as a cancelled context does.
    public func cancelContext(on monitor: MonitorId, windowIDs: Set<WindowId> = []) {
        engine.changes.cancelContext(on: monitor, windowIDs: windowIDs)
    }

    /// Asks the kernel to focus `window`; answers what it made of the request.
    @discardableResult public func requestFocus(_ window: WindowId) -> Engine.MutationOutcome {
        engine.requestFocus(window)
    }

    /// A window reported that it took the focus.
    public func acknowledgeFocusReport(_ window: WindowId, acknowledgeWorkspace: Bool, reveal: Bool) {
        engine.acknowledgeFocusReport(window, acknowledgeWorkspace: acknowledgeWorkspace, reveal: reveal)
    }

    /// A click at `point`: the kernel's focus-by-click path, with no screen surfaces to read.
    @discardableResult public func click(at point: Point) -> WindowId? {
        engine.focusWindow(at: point, surfaces: { [] })
    }

    /// A click at `point` over the surfaces `surfaces` names, the region's among them.
    @discardableResult public func click(at point: Point, over region: (any RegionExtension)?) -> WindowId? {
        let surfaces = region?.regionWindows.compactMap { id in
            engine.lastApplied[id].map { AXKernel.ScreenSurface(id: id, pid: 0, layer: 0, frame: $0) }
        } ?? []
        return engine.focusWindow(at: point, surfaces: { surfaces })
    }

    /// The user interacted: the kernel's focus arbiter notes it.
    public func noteUserInteraction() {
        engine.focusArbiter.noteUserInteraction()
    }

    /// Places the windows whose adoption waited, as the end of a pass of the kernel does.
    public func drainPendingAdoptions() {
        engine.drainPendingAdoptions()
    }

    /// Holds a transition of `windows` on `monitor`, as the transitions plugin does.
    public func holdTransition(_ windows: [WindowId], on monitor: MonitorId) {
        SelfTest.holdTransition(windows, on: monitor, in: engine)
    }

    /// Ends every transition on `monitor`.
    public func stopTransitions(on monitor: MonitorId? = nil) {
        engine.stopTransitions(on: monitor)
    }

    /// The configuration changed, as a reload of it does.
    public func reload(_ config: Config) {
        engine.reloadConfig(config)
    }

    /// The kernel restores at shutdown, as the daemon's exit does.
    public func restore() {
        engine.shutdownRestore()
    }
}

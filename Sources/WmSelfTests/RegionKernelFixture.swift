import AppKit
import Foundation
import WmCore
import WmDarwin
import WmKernel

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

    /// A focus the kernel asked for and not yet reported is cancelled with the fixture, as a click does.
    deinit {
        engine.focusController.cancelPendingFocus()
    }

    /// A kernel on `monitors` under `config`, its app lanes on `laneClock` when one is given;
    /// nothing in it waits for time to pass.
    public convenience init(
        monitors: [MonitorInfo] = MonitorInfo.all(), config: Config = Config(),
        clock: @escaping () -> CFAbsoluteTime = CFAbsoluteTimeGetCurrent,
        windowList: @escaping (Set<WindowId>) -> [CGWindowSnapshot]? = SelfTest.fixtureWindowList,
        deadlines: RecordingDeadlines = RecordingDeadlines(),
        laneClock: ManualLaneClock? = nil
    ) {
        self.init(
            monitors: monitors, config: config, clock: clock, windowList: windowList,
            deadlines: deadlines, laneClock: laneClock?.clock ?? .lane
        )
    }

    /// The same kernel, timing its app lanes' retries and read-backs on `laneClock`.
    package init(
        monitors: [MonitorInfo], config: Config,
        clock: @escaping () -> CFAbsoluteTime = CFAbsoluteTimeGetCurrent,
        windowList: @escaping (Set<WindowId>) -> [CGWindowSnapshot]? = SelfTest.fixtureWindowList,
        deadlines: RecordingDeadlines = RecordingDeadlines(),
        laneClock: LaneClock
    ) {
        let engine = SelfTest.isolatedEngine(
            config: config, monitors: monitors, clock: clock, windowList: windowList,
            deadlines: deadlines.scheduler, laneClock: laneClock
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

    /// The owner of the region: vacant until a plugin claims it.
    public var regionOwner: any RegionExtension {
        engine.regionAsks.owner
    }

    /// Whether nobody owns the region: before a plugin claims it and after the owner resigns.
    public var regionIsVacant: Bool {
        engine.regionAsks.owner is VacantRegion
    }

    /// The source the standing claim answered.
    public var claimedSource: any RegionSource {
        engine.regionSource
    }

    /// The kernel's door to the owner of its region: a test asks what the kernel asks.
    public var region: any RegionExtension {
        engine.region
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
    public func assignment(of window: WindowId, in locations: WindowLocations? = nil) -> (monitor: MonitorId, index: Int)? {
        engine.assignment(of: window, in: locations)
    }

    /// The boxes the kernel resolves for the windows of a workspace.
    public func resolveTargetBoxes(monitor: MonitorInfo, workspaceIndex: Int) -> [WindowId: Box] {
        engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: workspaceIndex)
    }

    /// The windows the kernel holds back, as a test that seeds the kernel's state sets them.
    public var heldRegionWindows: Set<WindowId> {
        get { engine.deferred.regionHolds }
        set { engine.deferred.regionHolds = newValue }
    }

    /// The transitions the kernel runs, as a plugin's claim installs them.
    public var transitionExtension: (any TransitionExtension)? {
        get { engine.transitionExtension }
        set { engine.transitionExtension = newValue }
    }

    /// Installs the kit's double of the transition port, whose clocks a suite turns by hand.
    public func installScriptedTransitions() {
        transitionExtension = ScriptedTransitions()
    }

    /// Cancels a focus the kernel asked for and not yet reported, as a click does.
    public func cancelPendingFocus() {
        engine.focusController.cancelPendingFocus()
    }

    /// Retires the lane of process `pid`, as its last window leaving does.
    public func retireFocusLane(for pid: pid_t) {
        SelfTest.retireFocusLane(for: pid)
    }

    /// Forgets the record the kernel keeps, as the daemon does for a window it no longer sees.
    public func unregister(_ window: WindowId) {
        engine.catalog.forget(window)
    }

    /// Notes `frame` as the one the kernel last wrote for `window`, as a write's success does.
    public func noteAppliedFrame(_ frame: Box?, of window: WindowId) {
        engine.lastApplied[window] = frame
    }

    /// The displays of the session became `monitors`, each keeping its contexts.
    public func replaceMonitorsPreservingContexts(_ monitors: [MonitorInfo]) {
        engine.store.replaceMonitorsPreservingContexts(monitors)
    }

    /// Archives the context of `monitor` as a Space switch does: the owner is asked what it keeps.
    public func archiveContext(of monitor: MonitorId) -> ArchivedContext {
        ArchivedContext(engine.snapshotSpaceContext(for: monitor))
    }

    /// Restores an archived context on `monitor`; nil leaves the display empty.
    public func restoreContext(_ archived: ArchivedContext?, on monitor: MonitorId) {
        engine.installSpaceContext(archived?.box, for: monitor)
    }

    /// Restores a context on `monitor` from the saved state, holding the owner's `region` state
    /// and focusing `window`.
    public func restoreContext(on monitor: MonitorInfo, region: RegionContextState?, focusing window: WindowId?) {
        let box = Engine.SpaceContextBox(
            workspaces: engine.store.snapshotContext(for: monitor.id),
            monitorFrame: monitor.frame,
            focusedWindowID: window,
            pinnedPlacements: [:],
            floatingDispositions: [:],
            region: region,
            regionWidth: engine.regionWidthsByDisplay[monitor.display],
            ownedWindows: []
        )
        engine.installSpaceContext(box, for: monitor.id)
    }

    /// The session shows `space` on every display, as the kernel's Space sight would report it.
    public func readSpaceSnapshot(showing space: Int, on monitors: [MonitorId], separateSpaces: Bool = true) {
        SelfTest.scriptedPlatform(of: engine).spaces = { _ in
            SpaceSight.Snapshot(
                displays: Dictionary(uniqueKeysWithValues: monitors.map { ($0, .init(id: space, isUserSpace: true)) }),
                focusedSpace: space,
                separateSpaces: separateSpaces
            )
        }
    }

    /// The workspaces of a display, as a plugin's host lists them.
    public func workspaces(for monitor: MonitorId) -> [Workspace] {
        engine.store.workspaces(for: monitor)
    }

    /// What the kernel would save now, for the `restore(from:)` of a later fixture.
    public func snapshotForPersistence() -> KernelSnapshot {
        KernelSnapshot(value: engine.snapshotForPersistence())
    }

    /// What the kernel would save now, as a suite reads it: the saved focus, each display's
    /// region width, and whether the kernel's persistence accepts the snapshot.
    public func persistedState() -> PersistedState {
        let snapshot = engine.snapshotForPersistence()
        return PersistedState(
            focusedWindowID: snapshot.focusedWindowID,
            regionWidths: snapshot.monitors.map(\.panelWidth),
            valid: StatePersistence.isValid(snapshot))
    }

    /// The width the kernel keeps for the region on `monitor`'s display.
    public func regionWidth(for monitor: MonitorInfo) -> Double? {
        engine.regionWidthsByDisplay[monitor.display]
    }

    /// Keeps `width` for the region on `monitor`'s display, as an owner's resize does; nil
    /// forgets it.
    public func setRegionWidth(_ width: Double?, for monitor: MonitorInfo) {
        engine.regionWidthsByDisplay[monitor.display] = width
    }

    // MARK: Scripted answers

    /// What answers when the kernel reads the frames the window server holds.
    public var readWindowServerFrames: (Set<WindowId>) -> [WindowId: Box] {
        get { SelfTest.scriptedPlatform(of: engine).frames }
        set { SelfTest.scriptedPlatform(of: engine).frames = newValue }
    }

    /// What answers when the kernel asks where the pointer is.
    public var readPointerLocation: (() -> Point?)? {
        get { SelfTest.scriptedPlatform(of: engine).pointer }
        set { SelfTest.scriptedPlatform(of: engine).pointer = newValue }
    }

    /// What answers each frame write: the attribute, the window's record and the frame written;
    /// false refuses it. nil refuses every write, as no application owns a fixture window.
    public var onWrite: ((WriteAttribute, WindowRecord, Box) -> Bool)? {
        get { SelfTest.scriptedWriter(of: engine).write }
        set { SelfTest.scriptedWriter(of: engine).write = newValue ?? { _, _, _ in false } }
    }

    /// What answers when a written frame is read back; nil lists none.
    public var probeFrames: ((Set<WindowId>) -> [WindowId: Box])? {
        get { SelfTest.scriptedWriter(of: engine).frames }
        set { SelfTest.scriptedWriter(of: engine).frames = newValue ?? { _ in [:] } }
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
    public func newcomer(_ record: WindowRecord, titleKnown: Bool = true) {
        engine.catalog.register(record)
        adopt(record, titleKnown: titleKnown)
    }

    /// The kernel decides the admission of `record`, a window it already knows.
    public func adopt(_ record: WindowRecord, titleKnown: Bool = true) {
        engine.adoptCreatedWindow(record, titleKnown: titleKnown)
    }

    /// Whether `record` lies on the Space its display shows, as a window must to be admitted.
    public func belongsToActiveSpace(_ record: WindowRecord) -> Bool {
        engine.belongsToActiveSpace(record)
    }

    /// Where the kernel admits `record`: the display, and the Space when it knows of one.
    public func admissionTarget(for record: WindowRecord) -> (monitor: MonitorInfo, space: Int?)? {
        engine.admissionTarget(for: record).map { ($0.monitor, $0.space) }
    }

    /// Whether `window` sits in the park corner, off every display.
    public func isParked(_ window: WindowId) -> Bool {
        engine.parker.isParked(engine.lastApplied[window] ?? Box(), monitors: engine.store.monitors)
    }

    /// Whether a resize or a drag is armed.
    public var hasActiveDrags: Bool {
        engine.changes.hasActiveDrags
    }

    /// A plugin's floating claim on `window` ends, as its overlay's dismissal does.
    public func releaseFloatingWindow(_ window: WindowId, owner: String) {
        engine.releaseFloatingWindow(window, owner: owner)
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
    @discardableResult package func requestFocus(_ window: WindowId) -> Engine.MutationOutcome {
        engine.requestFocus(window)
    }

    /// A window reported that it took the focus.
    public func acknowledgeFocusReport(_ window: WindowId, acknowledgeWorkspace: Bool, reveal: Bool) {
        engine.acknowledgeFocusReport(window, acknowledgeWorkspace: acknowledgeWorkspace, reveal: reveal)
    }

    /// A click at `point`: the kernel's focus-by-click path, with no screen surfaces to read.
    @discardableResult public func click(at point: Point) -> WindowId? {
        engine.focusWindow(at: point)
    }

    /// A click at `point` over the surfaces `surfaces` names, the region's among them.
    @discardableResult public func click(at point: Point, over region: (any RegionExtension)?) -> WindowId? {
        let surfaces = region?.regionWindows.compactMap { id in
            engine.lastApplied[id].map { ScreenSurface(id: id, pid: 0, layer: 0, frame: $0) }
        } ?? []
        SelfTest.scriptedPlatform(of: engine).surfaces = { surfaces }
        return engine.focusWindow(at: point)
    }

    /// The user interacted: the kernel's focus arbiter notes it.
    public func noteUserInteraction() {
        engine.focusArbiter.noteUserInteraction()
    }

    /// Places the windows whose adoption waited, as the end of a pass of the kernel does.
    public func drainPendingAdoptions(on monitor: MonitorId? = nil) {
        engine.drainPendingAdoptions(on: monitor)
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

    /// A reload of a configuration file as the daemon runs it: `plugins` read the file first,
    /// the kernel after. Answers each plugin's cursor.
    public func reload(
        _ load: ConfigLoad, plugins: [(name: String, plugin: any WmPlugin, host: any PluginHost)]
    ) -> [PluginSettings] {
        engine.reload(load, plugins: plugins)
    }

    /// A plugin's floating claim on `window`, as its registration does.
    public func claimFloatingWindow(_ window: WindowId, owner: String) {
        _ = engine.claimFloatingWindow(window, owner: owner)
    }

    /// The kernel forgets the record of `window` alone, as a rebuilt window's old record goes.
    public func forgetRecord(_ window: WindowId) {
        engine.forgetWindowRecord(window)
    }

    /// Ends a plugin's hold on `record`, as an overlay's dismissal does.
    public func detachOwnedWindow(_ record: WindowRecord) {
        engine.detachOwnedWindow(record)
    }

    /// Restores the saved `snapshot`, as the daemon's start does.
    public func restore(from snapshot: KernelSnapshot) {
        engine.restore(from: snapshot.value)
    }

    /// The session committed its change of Space to `space` on `monitor`.
    public func commitSpaceChange(to space: Int, on monitor: MonitorId? = nil) {
        engine.commitSpaceChange(to: space, on: monitor)
    }

    /// A window appeared with the `draft` the daemon's first sight of it made.
    public func windowCreated(_ window: WindowId, draft: NewWindowDraft?) {
        engine.windowCreated(window, draft: draft)
    }

    /// The kernel's clock, as its deadline handlers read it.
    public func clock() -> CFAbsoluteTime {
        engine.clock()
    }

    /// Runs every frame write the kernel queued to completion.
    public func flushWrites() {
        engine.applier.flushAndWait()
    }

    /// The daemon asks what the region's windows take at shutdown, before it stops plugins.
    public func captureRegionRestoration() {
        engine.captureRegionRestoration()
    }

    /// The kernel restores at shutdown, as the daemon's exit does.
    public func shutdownRestore() {
        engine.shutdownRestore()
    }
}

extension SelfTest {
    /// Retires the lane of process `pid`, as its last window leaving does.
    public static func retireFocusLane(for pid: pid_t) {
        ApplicationLane.retire(pid: pid)
    }

    /// The window server's frames of `windows`, as a plugin's sweep reads them.
    public static let liveWindowServerFrames: (Set<WindowId>) -> [WindowId: Box] = AXKernel.windowServerFrames
}

/// The context of a display as a Space switch archived it; opaque to the suite.
public final class ArchivedContext {
    let box: Engine.SpaceContextBox

    init(_ box: Engine.SpaceContextBox) {
        self.box = box
    }
}

/// What the kernel would save, as a suite reads it.
public struct PersistedState {
    public let focusedWindowID: WindowId?
    /// Each monitor's region width, as the state file holds it (`panelWidth`).
    public let regionWidths: [Double?]
    public let valid: Bool
}

extension ConfigLoad {
    /// The cursor of `plugin`'s section in this file, as the daemon hands it to the plugin.
    public func pluginSettings(for plugin: String) -> PluginSettings {
        settings(for: plugin)
    }
}

/// What the kernel would save now. A suite hands it back to `restore(from:)` and reads nothing in it.
public struct KernelSnapshot {
    package let value: StatePersistence.Snapshot
}

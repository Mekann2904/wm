import AppKit
import Foundation
func refusePluginRegistration(_ message: String) {
    Trace.log(message)
    FileHandle.standardError.write(Data("[wm] \(message)\n".utf8))
}

protocol InputExtensionClaiming: AnyObject {
    func claim(inputExtension: any InputExtension) -> Bool
    @discardableResult func release(inputExtension: any InputExtension) -> Bool
}

/// One plugin's host: every registration it makes is the daemon's to end.
final class PluginHostHandle: PluginHost {
    private let engine: Engine
    private let owner: String
    private var decorations: WindowDecorationObserver?
    private(set) var layoutOverride: (any LayoutOverride)?
    private var layout: (any LayoutExtension)?
    private var input: (any InputExtension)?
    private var transitions: (any TransitionExtension)?
    private var outlet: (any OverviewPresenting)?
    private var region: (any RegionExtension)?
    private var dropObservation: DropObservation?
    /// The claimed windows, by id: the token a release ends.
    private var owned: [WindowId: OwnedWindow] = [:]
    /// True once `resign()` ran: the host registers nothing from then on.
    private(set) var isResigned = false

    init(engine: Engine, owner: String) {
        self.engine = engine
        self.owner = owner
    }

    /// Ends every registration the plugin made: the extensions it claimed (its live
    /// transitions revoked first), its chords, taps, hold and layout override with its pins,
    /// its drop observation, its decoration port and its floating claims. The daemon calls it
    /// after `stop()`; from then on the host answers false to every registration.
    func resign() {
        guard !isResigned else { return }
        isResigned = true
        if let transitions { engine.release(transitionExtension: transitions) }
        if let layout { engine.release(layoutExtension: layout) }
        if let input { _ = engine.input?.release(inputExtension: input) }
        if let outlet { engine.release(overview: outlet) }
        if let region { engine.release(region: region) }
        engine.chords.remove(owner: owner)
        engine.optionTaps.remove(owner: owner)
        engine.holds.remove(owner: owner)
        if let layoutOverride {
            engine.releaseLayoutPins(of: layoutOverride)
            self.layoutOverride = nil
        }
        dropObservation?.end()
        decorations?.detach()
        decorations = nil
        for window in owned.values { window.end() }
        owned.removeAll()
        engine.releaseFloatingWindows(owner: owner)
    }

    private func register<T>(_ refused: T, _ body: () -> T) -> T {
        guard !isResigned else {
            refusePluginRegistration("plugin \(owner) registers nothing after it stopped")
            return refused
        }
        return body()
    }

    var monitors: [MonitorInfo] {
        engine.store.monitors
    }

    var windowDecorations: any WindowDecorationObservation {
        if let decorations { return decorations }
        let port = WindowDecorationObserver(engine: engine)
        decorations = port
        return port
    }

    var focusedWindowID: WindowId? {
        engine.focusedWindowID
    }

    var records: [WindowId: WindowRecord] {
        engine.catalog.records
    }

    func workspaces(for monitor: MonitorId) -> [Workspace] {
        engine.store.workspaces(for: monitor)
    }

    func claim(layoutExtension entry: any LayoutExtension) -> Bool {
        register(false) {
            guard engine.claim(layoutExtension: entry) else { return false }
            layout = entry
            return true
        }
    }

    func claim(inputExtension entry: any InputExtension) -> Bool {
        register(false) {
            guard engine.claim(inputExtension: entry) else { return false }
            input = entry
            return true
        }
    }

    func claim(transitionExtension entry: any TransitionExtension) -> Bool {
        register(false) {
            guard engine.claim(transitionExtension: entry) else { return false }
            transitions = entry
            return true
        }
    }

    func claim(overview outlet: any OverviewPresenting) -> (any OverviewSource)? {
        register(nil) {
            guard let source = engine.claim(overview: outlet) else { return nil }
            self.outlet = outlet
            return source
        }
    }

    func claim<Owner: RegionExtension>(region make: (any RegionSource) -> Owner) -> Owner? {
        register(nil) {
            guard let owner = engine.claim(region: make) else { return nil }
            region = owner
            return owner
        }
    }

    func claim(region owner: any RegionExtension) -> (any RegionSource)? {
        register(nil) {
            guard let source = engine.claim(region: owner) else { return nil }
            region = owner
            return source
        }
    }

    @discardableResult func add(layoutOverride provider: any LayoutOverride) -> Bool {
        register(false) {
            guard engine.add(layoutOverride: provider) else { return false }
            layoutOverride = provider
            return true
        }
    }

    func layoutPin(monitor: MonitorId, workspaceIndex: Int) -> LayoutPin? {
        engine.layoutPin(monitor: monitor, workspaceIndex: workspaceIndex)
    }

    @discardableResult func setLayoutPinFill(_ action: FillAction, monitor: MonitorId, workspaceIndex: Int) -> Bool {
        engine.setLayoutPinFill(action, monitor: monitor, workspaceIndex: workspaceIndex)
    }

    @discardableResult func displaceLayoutPins(monitor: MonitorId, workspaceIndex: Int) -> Bool {
        engine.releaseLayoutPins(monitor: monitor, workspaceIndex: workspaceIndex, except: layoutOverride)
    }

    @discardableResult func releaseLayoutPins(monitor: MonitorId, workspaceIndex: Int) -> Bool {
        engine.releaseLayoutPins(monitor: monitor, workspaceIndex: workspaceIndex)
    }

    func assignment(of window: WindowId) -> (monitor: MonitorId, index: Int)? {
        guard let location = engine.assignment(of: window),
            let context = engine.workspaceContext(
                monitorID: location.monitor, index: location.index),
            engine.isLayoutMember(window, of: context.workspace)
        else { return nil }
        return location
    }

    func spaceID(for monitor: MonitorId) -> Int? {
        engine.spaceOfDisplay[monitor] ?? (engine.store.monitors.count == 1 ? engine.activeSpaceID : nil)
    }

    func alignInputFocusToPointer() {
        engine.alignInputFocusToPointer()
    }

    func pointerLocation() -> Point? {
        engine.pointerLocation()
    }

    func relayout(monitor: MonitorId) {
        guard let info = engine.store.monitor(with: monitor) else { return }
        engine.noteInput(on: monitor)
        engine.relayout(monitor: info, animated: engine.transitionsAnimate)
    }

    @discardableResult func requestFocus(_ window: WindowId) -> Bool {
        engine.requestFocus(window).didApply
    }

    func reservedRegionMonitor(window: WindowId?, at point: Point?) -> MonitorId? {
        engine.region.regionMonitor(window: window, at: point)
    }

    func setReservedRegionFill(_ action: FillAction, on monitor: MonitorId) {
        let fill: RegionFill = switch action {
        case .on: .on
        case .off: .off
        case .toggle: .toggle
        }
        engine.region.setRegionFill(fill, on: monitor)
    }

    @discardableResult func add(chord: PluginChordSpec) -> Bool {
        register(false) { engine.add(chord: chord) }
    }

    @discardableResult func add(optionTap: PluginTapSpec) -> Bool {
        register(false) { engine.add(optionTap: optionTap) }
    }

    @discardableResult func add(hold: PluginHoldSpec) -> Bool {
        register(false) { engine.add(hold: hold) }
    }

    func parkFrame(
        windowSize: (width: Double, height: Double),
        monitor: MonitorInfo,
        corner: ParkCorner?
    ) -> Box {
        engine.parkFrame(windowSize: windowSize, monitor: monitor, corner: corner)
    }

    func focusedMonitor() -> MonitorId? {
        engine.store.monitors.isEmpty ? nil : engine.focusedMonitorID()
    }

    func activeWorkspaceIndex(for monitor: MonitorId) -> Int? {
        let index = engine.store.activeWorkspaceIndex(for: monitor)
        return engine.store.workspaces(for: monitor).indices.contains(index) ? index : nil
    }

    @discardableResult func releaseSolitaryLayoutPins() -> Bool {
        engine.releaseSolitaryPins()
    }

    func dismissReservedRegion(on monitor: MonitorId) {
        engine.region.dismissRegion(on: monitor)
    }

    func isPanelWindow(_ id: WindowId) -> Bool {
        engine.region.regionWindow(id)
    }

    func desktopImage(for screen: NSScreen) -> CGImage? {
        guard let request = engine.wallpaperCache.request(for: screen) else { return nil }
        return engine.wallpaperCache.image(for: request)
    }

    /// One observation per plugin: a new one ends the previous.
    @discardableResult func observeDropTargets(_ body: @escaping (DropTarget?) -> Void) -> DropObservation {
        dropObservation?.end()
        guard !isResigned else {
            refusePluginRegistration("plugin \(owner) registers nothing after it stopped")
            return DropObservation()
        }
        let token = engine.dropTargets.add(body)
        let observation = DropObservation()
        observation.ended = { [weak self, weak observation] in
            guard let self, let observation else { return }
            self.engine.dropTargets.remove(token)
            if self.dropObservation === observation { self.dropObservation = nil }
        }
        dropObservation = observation
        return observation
    }

    func claimFloatingWindow(_ id: WindowId) -> OwnedWindow? {
        register(nil) {
            guard transitions == nil else {
                refusePluginRegistration(
                    "plugin \(owner) places no window of its own: it holds the transition extension, "
                    + "and a transition's frames go through its operations"
                )
                return nil
            }
            if let window = owned[id] { return window }
            let window = OwnedWindow(
                id: id,
                write: { [engine] window, frame, monitor, force in
                    engine.writeFrame(window.id, frame, on: monitor, forceSize: force)
                },
                park: { [engine] window, monitor, corner in
                    guard let record = engine.catalog.records[window.id] else { return nil }
                    return engine.parkFrame(for: record, monitor: monitor, corner: corner)
                },
                detach: { [engine] window in
                    guard let record = engine.catalog.records[window.id] else { return false }
                    engine.detachOwnedWindow(record)
                    return true
                })
            owned[id] = window
            engine.claimFloatingWindow(id, owner: owner)
            return window
        }
    }

    func releaseFloatingWindow(_ id: WindowId) {
        owned.removeValue(forKey: id)?.end()
        engine.releaseFloatingWindow(id, owner: owner)
    }

    func setOverlayRetreat(on: Bool, monitorID: MonitorId) {
        engine.setOverlayRetreat(on: on, monitorID: monitorID)
    }
}

/// The source a claim of the overview answers: the kernel's reads at any time, and its
/// asks while the claim lives. `PluginHostHandle.resign()` ends it.
final class ClaimedOverviewSource: OverviewSource {
    private unowned let engine: Engine
    private var live = true

    init(engine: Engine) {
        self.engine = engine
    }

    func end() {
        live = false
    }

    private func ask(_ body: (Engine) -> Void) {
        guard live else {
            Trace.log("overview ask dropped: the plugin's claim has ended")
            return
        }
        body(engine)
    }

    private func asked<T>(_ fallback: T, _ body: (Engine) -> T) -> T {
        guard live else {
            Trace.log("overview ask dropped: the plugin's claim has ended")
            return fallback
        }
        return body(engine)
    }

    func activeWorkspace(on monitor: MonitorId) -> OverviewWorkspaceState? {
        engine.activeWorkspace(on: monitor)
    }

    func workspaceState(monitor: MonitorId, index: Int) -> WorkspaceState? {
        engine.workspaceState(monitor: monitor, index: index)
    }

    func tilingArea(for monitor: MonitorInfo) -> Box {
        engine.tilingArea(for: monitor)
    }

    func overviewWorkspaces(monitorID: MonitorId) -> (monitor: MonitorInfo, workspaces: [OverviewWorkspace])? {
        engine.overviewWorkspaces(monitorID: monitorID)
    }

    func inputMonitorID() -> MonitorId {
        engine.inputMonitorID()
    }

    func isPinned(_ id: WindowId) -> Bool {
        engine.isPinned(id)
    }

    func modelPolicy(on monitor: MonitorId?) -> LayoutPolicy {
        engine.modelPolicy(on: monitor)
    }

    func cornerRadius(for id: WindowId?) -> Double {
        engine.cornerRadius(for: id)
    }

    func floatingDropContentBox(
        of id: WindowId, monitor: MonitorInfo, contentPoint: Point, contentWidth: Double
    ) -> Box? {
        engine.floatingDropContentBox(of: id, monitor: monitor, contentPoint: contentPoint, contentWidth: contentWidth)
    }

    func planOverviewDrop(id: WindowId, into address: WorkspaceAddress, contentPoint: Point) -> WorkspaceState? {
        engine.planOverviewDrop(id: id, into: address, contentPoint: contentPoint)
    }

    func layoutGeometry(_ state: WorkspaceState, monitor: MonitorInfo) -> Geometry {
        engine.layoutGeometry(state, monitor: monitor)
    }

    func pinnedFrame(monitor: MonitorId, workspaceIndex: Int) -> (pin: LayoutPin, frame: Box)? {
        engine.pinnedFrame(monitor: monitor, workspaceIndex: workspaceIndex)
    }

    var captureWanted: Set<WindowId> {
        engine.captureWanted
    }

    var captureRefused: Set<WindowId> {
        engine.captureRefused
    }

    func captureReady() -> Set<WindowId> {
        engine.captureReady()
    }

    func capture(of id: WindowId) -> (any OverviewCapture)? {
        engine.capture(of: id)
    }

    func setOverview(open: Bool, monitorID: MonitorId?) {
        ask { $0.setOverview(open: open, monitorID: monitorID) }
    }

    func commitOverviewSelection(_ id: WindowId) {
        ask { $0.commitOverviewSelection(id) }
    }

    func switchToWorkspace(id: Int, monitorID: MonitorId?) {
        ask { $0.switchToWorkspace(id: id, monitorID: monitorID) }
    }

    @discardableResult func overviewDrop(
        id: WindowId, into address: WorkspaceAddress, contentPoint: Point
    ) -> Bool {
        asked(false) { $0.overviewDrop(id: id, into: address, contentPoint: contentPoint) }
    }
}

extension Engine {
    public var monitors: [MonitorInfo] { store.monitors }

    public var records: [WindowId: WindowRecord] { catalog.records }

    public func workspaces(for monitor: MonitorId) -> [Workspace] {
        store.workspaces(for: monitor)
    }

    public func activeWorkspace(for monitor: MonitorId) -> Workspace? {
        store.activeWorkspace(for: monitor)
    }

    /// Claims the layout extension for the plugin under construction; false outside its
    /// construction and when another plugin holds the extension.
    public func claim(layoutExtension entry: any LayoutExtension) -> Bool {
        guard duringConstruction("\(type(of: entry)) cannot claim the layout extension") else { return false }
        guard layoutExtension == nil else {
            let line = "[wm] \(type(of: entry)) cannot claim the layout extension; it has an owner\n"
            FileHandle.standardError.write(Data(line.utf8))
            return false
        }
        layoutExtension = entry
        return true
    }

    /// Ends the claim of `entry` while it is the owner.
    func release(layoutExtension entry: any LayoutExtension) {
        if layoutExtension === entry { layoutExtension = nil }
    }

    /// Claims the input extension for the plugin under construction; false outside its
    /// construction, when the daemon has no input controller, and when another plugin
    /// holds the extension.
    public func claim(inputExtension entry: any InputExtension) -> Bool {
        guard duringConstruction("\(type(of: entry)) cannot claim the input extension") else { return false }
        return input?.claim(inputExtension: entry) ?? false
    }

    /// Claims the transition extension for the plugin under construction; false outside its
    /// construction and when another plugin holds the extension.
    public func claim(transitionExtension entry: any TransitionExtension) -> Bool {
        guard duringConstruction("\(type(of: entry)) cannot claim the transition extension") else { return false }
        guard transitionExtension == nil else {
            let line = "[wm] \(type(of: entry)) cannot claim the transition extension; it has an owner\n"
            FileHandle.standardError.write(Data(line.utf8))
            return false
        }
        transitionExtension = entry
        return true
    }

    /// Ends the claim of `entry`: the operations still live are revoked without their
    /// handling, then the extension is the next claimant's to take.
    func release(transitionExtension entry: any TransitionExtension) {
        guard transitionExtension === entry else { return }
        dropTransitions(on: nil, except: [])
        transitionExtension = nil
    }

    /// Claims the overview for `outlet` and answers the source its panels read through: the
    /// kernel while the claim lives, refused once it ends. Nil outside the plugin's
    /// construction and when another feature holds the overview.
    public func claim(overview outlet: any OverviewPresenting) -> (any OverviewSource)? {
        guard duringConstruction("\(type(of: outlet)) cannot claim the overview") else { return nil }
        guard overlay == nil else {
            FileHandle.standardError.write(
                Data("[wm] \(type(of: outlet)) cannot claim the overview; it has an owner\n".utf8)
            )
            return nil
        }
        overlay = outlet
        let source = ClaimedOverviewSource(engine: self)
        overviewSource = source
        return source
    }

    /// Claims the reserved region for the owner `make` builds with the source it reads and
    /// asks the kernel through while the claim stands: the source exists before the owner, and
    /// a refused claim builds nothing. The kernel's own panel gives way; a second owner is
    /// refused. Nil outside the plugin's construction.
    public func claim<Owner: RegionExtension>(region make: (any RegionSource) -> Owner) -> Owner? {
        guard regionCanBeClaimed(by: Owner.self) else { return nil }
        let owner = make(regionSource)
        regionSource.begin()
        regionAsks.install(owner)
        return owner
    }

    /// The kernel's side: the built-in panel or a vacant region give way, nothing else does.
    public func claim(region owner: any RegionExtension) -> (any RegionSource)? {
        guard regionCanBeClaimed(by: type(of: owner)) else { return nil }
        regionSource.begin()
        regionAsks.install(owner)
        return regionSource
    }

    private func regionCanBeClaimed(by owner: Any.Type) -> Bool {
        guard duringConstruction("\(owner) cannot claim the region") else { return false }
        guard regionAsks.owner is PanelController || regionAsks.owner is VacantRegion else {
            FileHandle.standardError.write(
                Data("[wm] \(owner) cannot claim the region; it has an owner\n".utf8)
            )
            return false
        }
        return true
    }

    /// Ends the claim of `owner` while it is the owner: the region is vacant from now on and
    /// the layout composes no reservation.
    func release(region owner: any RegionExtension) {
        guard regionAsks.owner === owner else { return }
        changes.endRegionRestores()
        regionAsks.install(VacantRegion())
        regionSource.end()
        relayoutAll(animated: false)
        regionChanged.send()
    }

    /// Ends the claim of `outlet` while it is the owner, and the source it was answered.
    func release(overview outlet: any OverviewPresenting) {
        guard overlay === outlet else { return }
        overlay = nil
        overviewSource?.end()
        overviewSource = nil
    }

    private func duringConstruction(_ refusal: String) -> Bool {
        guard pluginBeingServed != nil else {
            refusePluginRegistration("\(refusal): a plugin claims its extension while it is constructed")
            return false
        }
        return true
    }

    func serving<T>(_ owner: String, _ body: () throws -> T) rethrows -> T {
        let previous = pluginBeingServed
        pluginBeingServed = owner
        defer { pluginBeingServed = previous }
        return try body()
    }

    @discardableResult public func add(chord: PluginChordSpec) -> Bool {
        guard let owner = pluginBeingServed else {
            refusePluginRegistration(
                "chord \(Chord(modifiers: chord.modifiers, keyCode: chord.keyCode).text) refused: "
                    + "a plugin registers its chords while it is constructed"
            )
            return false
        }
        return chords.add(chord, owner: owner)
    }

    @discardableResult public func add(optionTap: PluginTapSpec) -> Bool {
        guard let owner = pluginBeingServed else {
            refusePluginRegistration(
                "option tap \(optionTap.count) refused: a plugin registers its taps while it is constructed"
            )
            return false
        }
        return optionTaps.add(optionTap, owner: owner)
    }

    @discardableResult public func add(hold: PluginHoldSpec) -> Bool {
        guard let owner = pluginBeingServed else {
            refusePluginRegistration(
                "hold \(KeyNames.name(of: hold.keyCode)) refused: a plugin registers its hold while it is constructed"
            )
            return false
        }
        return holds.add(hold, owner: owner)
    }

    @discardableResult func claimFloatingWindow(_ id: WindowId, owner: String) -> Bool {
        guard !owner.isEmpty else {
            refusePluginRegistration("floating window \(id) refused: a claim is made under a plugin's name")
            return false
        }
        catalog.claimFloating(id, owner: owner)
        return true
    }

    func releaseFloatingWindow(_ id: WindowId, owner: String) {
        catalog.releaseFloating(id, owner: owner)
    }

    /// Ends every floating claim of `owner`.
    func releaseFloatingWindows(owner: String) {
        catalog.releaseFloating(owner: owner)
    }

    func isFloatingWindow(_ id: WindowId) -> Bool {
        catalog.floatingWindowIDs.contains(id)
    }

    public func parkFrame(
        windowSize: (width: Double, height: Double),
        monitor: MonitorInfo,
        corner: ParkCorner? = nil
    ) -> Box {
        parker.parkedFrame(
            windowSize: windowSize,
            monitor: monitor,
            corner: corner ?? ParkCorner.parkingCorner(for: monitor, monitors: store.monitors)
        )
    }
}

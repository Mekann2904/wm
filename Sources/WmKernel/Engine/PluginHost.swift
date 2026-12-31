import AppKit
import Foundation
import WmCore
package func refusePluginRegistration(_ message: String) {
    Trace.log(message)
    FileHandle.standardError.write(Data("[wm] \(message)\n".utf8))
}

package protocol InputExtensionClaiming: AnyObject {
    func claim(inputExtension: any InputExtension) -> Bool
    @discardableResult func release(inputExtension: any InputExtension) -> Bool
}

/// One plugin's host: every registration it makes is the daemon's to end.
package final class PluginHostHandle: PluginHost {
    private let engine: Engine
    private let owner: String
    private var decorations: WindowDecorationObserver?
    package private(set) var layoutOverride: (any LayoutOverride)?
    private var layout: (any LayoutExtension)?
    private var input: (any InputExtension)?
    private var transitions: (any TransitionExtension)?
    private var outlet: (any OverviewPresenting)?
    private var region: (any RegionExtension)?
    private var dropObservation: DropObservation?
    /// The claimed windows, by id: the token a release ends.
    private var owned: [WindowId: OwnedWindow] = [:]
    /// True once `resign()` ran: the host registers nothing from then on.
    package private(set) var isResigned = false

    package init(engine: Engine, owner: String) {
        self.engine = engine
        self.owner = owner
    }

    /// Ends every registration the plugin made: the extensions it claimed (its live
    /// transitions revoked first), its chords, taps, hold and layout override (detached; the
    /// pins it keeps stay the plugin's to remember), its drop observation, its decoration port
    /// and its floating claims. The daemon calls it after `stop()`; from then on the host
    /// answers false to every registration.
    package func resign() {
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
        // The host keeps nothing of the plugin: a controller that holds its host closes a cycle
        // through these, and the plugin's objects would live as long as the daemon.
        transitions = nil
        layout = nil
        input = nil
        outlet = nil
        region = nil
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

    package var monitors: [MonitorInfo] {
        engine.store.monitors
    }

    package var windowDecorations: any WindowDecorationObservation {
        if let decorations { return decorations }
        let port = WindowDecorationObserver(engine: engine, platform: engine.platform, attached: !isResigned)
        decorations = port
        return port
    }

    package var focusedWindowID: WindowId? {
        engine.focusedWindowID
    }

    package var records: [WindowId: WindowRecord] {
        engine.catalog.records
    }

    package func workspaces(for monitor: MonitorId) -> [Workspace] {
        engine.store.workspaces(for: monitor)
    }

    package func claim(layoutExtension entry: any LayoutExtension) -> Bool {
        register(false) {
            guard engine.claim(layoutExtension: entry) else { return false }
            layout = entry
            return true
        }
    }

    package func claim(inputExtension entry: any InputExtension) -> Bool {
        register(false) {
            guard engine.claim(inputExtension: entry) else { return false }
            input = entry
            return true
        }
    }

    package func claim(transitionExtension entry: any TransitionExtension) -> Bool {
        register(false) {
            guard owned.isEmpty else {
                refusePluginRegistration("plugin \(owner) cannot claim transitions while it owns windows")
                return false
            }
            guard engine.claim(transitionExtension: entry) else { return false }
            transitions = entry
            return true
        }
    }

    package func claim(overview outlet: any OverviewPresenting) -> (any OverviewSource)? {
        register(nil) {
            guard let source = engine.claim(overview: outlet) else { return nil }
            self.outlet = outlet
            return source
        }
    }

    package func claim<Owner: RegionExtension>(region make: (any RegionSource) -> Owner) -> Owner? {
        register(nil) {
            guard let owner = engine.claim(region: make) else { return nil }
            region = owner
            return owner
        }
    }

    package func claim(region owner: any RegionExtension) -> (any RegionSource)? {
        register(nil) {
            guard let source = engine.claim(region: owner) else { return nil }
            region = owner
            return source
        }
    }

    @discardableResult package func add(layoutOverride provider: any LayoutOverride) -> Bool {
        register(false) {
            guard layoutOverride == nil else {
                refusePluginRegistration(
                    "\(type(of: provider)) refused: the plugin already added a layout override"
                )
                return false
            }
            guard engine.add(layoutOverride: provider) else { return false }
            layoutOverride = provider
            return true
        }
    }

    package func layoutPin(monitor: MonitorId, workspaceIndex: Int) -> LayoutPin? {
        engine.layoutPin(monitor: monitor, workspaceIndex: workspaceIndex)
    }

    @discardableResult package func setLayoutPinFill(_ action: FillAction, monitor: MonitorId, workspaceIndex: Int) -> Bool {
        engine.setLayoutPinFill(action, monitor: monitor, workspaceIndex: workspaceIndex)
    }

    @discardableResult package func displaceLayoutPins(monitor: MonitorId, workspaceIndex: Int) -> Bool {
        engine.releaseLayoutPins(monitor: monitor, workspaceIndex: workspaceIndex, except: layoutOverride)
    }

    @discardableResult package func releaseLayoutPins(monitor: MonitorId, workspaceIndex: Int) -> Bool {
        engine.releaseLayoutPins(monitor: monitor, workspaceIndex: workspaceIndex)
    }

    package func assignment(of window: WindowId) -> (monitor: MonitorId, index: Int)? {
        guard let location = engine.assignment(of: window),
            let context = engine.workspaceContext(
                monitorID: location.monitor, index: location.index),
            engine.isLayoutMember(window, of: context.workspace)
        else { return nil }
        return location
    }

    package func spaceID(for monitor: MonitorId) -> Int? {
        engine.spaceOfDisplay[monitor] ?? (engine.store.monitors.count == 1 ? engine.activeSpaceID : nil)
    }

    package func alignInputFocusToPointer() {
        engine.alignInputFocusToPointer()
    }

    package func pointerLocation() -> Point? {
        engine.pointerLocation()
    }

    package func relayout(monitor: MonitorId) {
        guard let info = engine.store.monitor(with: monitor) else { return }
        engine.noteInput(on: monitor)
        engine.relayout(monitor: info, animated: engine.transitionsAnimate)
    }

    @discardableResult package func requestFocus(_ window: WindowId) -> Bool {
        // As a command would: a window of a hidden workspace is shown with its workspace first.
        engine.focusWindow(window).didApply
    }

    package func reservedRegionMonitor(window: WindowId?, at point: Point?) -> MonitorId? {
        engine.region.regionMonitor(window: window, at: point)
    }

    package func setReservedRegionFill(_ action: FillAction, on monitor: MonitorId) {
        let fill: RegionFill = switch action {
        case .on: .on
        case .off: .off
        case .toggle: .toggle
        }
        engine.region.setRegionFill(fill, on: monitor)
    }

    @discardableResult package func add(chord: PluginChordSpec) -> Bool {
        register(false) { engine.add(chord: chord) }
    }

    @discardableResult package func add(optionTap: PluginTapSpec) -> Bool {
        register(false) { engine.add(optionTap: optionTap) }
    }

    @discardableResult package func add(hold: PluginHoldSpec) -> Bool {
        register(false) { engine.add(hold: hold) }
    }

    package func parkFrame(
        windowSize: (width: Double, height: Double),
        monitor: MonitorInfo,
        corner: ParkCorner?
    ) -> Box {
        engine.parkFrame(windowSize: windowSize, monitor: monitor, corner: corner)
    }

    package func focusedMonitor() -> MonitorId? {
        engine.store.monitors.isEmpty ? nil : engine.focusedMonitorID()
    }

    package func activeWorkspaceIndex(for monitor: MonitorId) -> Int? {
        let index = engine.store.activeWorkspaceIndex(for: monitor)
        return engine.store.workspaces(for: monitor).indices.contains(index) ? index : nil
    }

    @discardableResult package func releaseSolitaryLayoutPins() -> Bool {
        engine.releaseSolitaryPins()
    }

    package func dismissReservedRegion(on monitor: MonitorId) {
        engine.region.dismissRegion(on: monitor)
    }

    package func isPanelWindow(_ id: WindowId) -> Bool {
        engine.region.regionWindow(id)
    }

    package func desktopImage(for screen: NSScreen) -> CGImage? {
        engine.pictures.wallpaper(for: screen)
    }

    /// One observation per plugin: a new one ends the previous.
    @discardableResult package func observeDropTargets(_ body: @escaping (DropTarget?) -> Void) -> DropObservation {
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

    package func claimFloatingWindow(_ id: WindowId) -> OwnedWindow? {
        register(nil) {
            guard transitions == nil else {
                refusePluginRegistration(
                    "plugin \(owner) places no window of its own: it holds the transition extension, "
                    + "and a transition's frames go through its operations"
                )
                return nil
            }
            if let window = owned[id] { return window }
            guard engine.claimFloatingWindow(id, owner: owner) else { return nil }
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
            return window
        }
    }

    package func releaseFloatingWindow(_ id: WindowId) {
        owned.removeValue(forKey: id)?.end()
        engine.releaseFloatingWindow(id, owner: owner)
    }

    package func setOverlayRetreat(on: Bool, monitorID: MonitorId) {
        engine.setOverlayRetreat(on: on, monitorID: monitorID)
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
    package func release(layoutExtension entry: any LayoutExtension) {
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
    package func release(transitionExtension entry: any TransitionExtension) {
        guard transitionExtension === entry else { return }
        dropTransitions(on: nil, except: [])
        transitionExtension = nil
    }

    /// Claims the reserved region for the owner `make` builds with the source it reads and
    /// asks the kernel through while the claim stands: the source exists before the owner, and
    /// a refused claim builds nothing. A vacant region gives way; an owner that stands
    /// refuses a second. Nil outside the plugin's construction.
    public func claim<Owner: RegionExtension>(region make: (any RegionSource) -> Owner) -> Owner? {
        guard regionCanBeClaimed(by: Owner.self) else { return nil }
        let owner = make(regionSource)
        regionSource.begin()
        regionAsks.install(owner)
        return owner
    }

    /// The kernel's side: a vacant region gives way, nothing else does.
    public func claim(region owner: any RegionExtension) -> (any RegionSource)? {
        guard regionCanBeClaimed(by: type(of: owner)) else { return nil }
        regionSource.begin()
        regionAsks.install(owner)
        return regionSource
    }

    private func regionCanBeClaimed(by owner: Any.Type) -> Bool {
        guard duringConstruction("\(owner) cannot claim the region") else { return false }
        guard regionAsks.owner is VacantRegion else {
            FileHandle.standardError.write(
                Data("[wm] \(owner) cannot claim the region; it has an owner\n".utf8)
            )
            return false
        }
        return true
    }

    /// Ends the claim of `owner` while it is the owner: the region is vacant from now on and
    /// the layout composes no reservation.
    package func release(region owner: any RegionExtension) {
        guard regionAsks.owner === owner else { return }
        changes.endRegionRestores()
        regionAsks.install(VacantRegion())
        regionSource.end()
        relayoutAll(animated: false)
        regionChanged.send()
    }

    func duringConstruction(_ refusal: String) -> Bool {
        guard pluginBeingServed != nil else {
            refusePluginRegistration("\(refusal): a plugin claims its extension while it is constructed")
            return false
        }
        return true
    }

    package func serving<T>(_ owner: String, _ body: () throws -> T) rethrows -> T {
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

    @discardableResult package func claimFloatingWindow(_ id: WindowId, owner: String) -> Bool {
        guard !owner.isEmpty else {
            refusePluginRegistration("floating window \(id) refused: a claim is made under a plugin's name")
            return false
        }
        catalog.claimFloating(id, owner: owner)
        return true
    }

    package func releaseFloatingWindow(_ id: WindowId, owner: String) {
        catalog.releaseFloating(id, owner: owner)
    }

    /// Ends every floating claim of `owner`.
    func releaseFloatingWindows(owner: String) {
        catalog.releaseFloating(owner: owner)
    }

    package func isFloatingWindow(_ id: WindowId) -> Bool {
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

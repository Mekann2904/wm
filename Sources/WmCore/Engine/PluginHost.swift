import AppKit
import Foundation
func refusePluginRegistration(_ message: String) {
    Trace.log(message)
    FileHandle.standardError.write(Data("[wm] \(message)\n".utf8))
}

protocol InputExtensionClaiming: AnyObject {
    func claim(inputExtension: any InputExtension) -> Bool
}

final class PluginCommands {
    let reserved = Set(Ipc.coreCommandNames)
    private var entries: [String: (spec: PluginCommandSpec, owner: String)] = [:]

    @discardableResult func add(_ command: PluginCommandSpec, owner: String) -> Bool {
        guard let rule = refusal(of: command.name, owner: owner, taken: entries[command.name] != nil) else {
            entries[command.name] = (command, owner)
            return true
        }
        refusePluginRegistration("plugin \(owner): command \"\(command.usage)\" refused: \(rule)")
        return false
    }

    func command(named name: String) -> (spec: PluginCommandSpec, owner: String)? {
        entries[name]
    }

    var names: Set<String> {
        Set(entries.keys)
    }

    private func refusal(of name: String, owner: String, taken: Bool) -> String? {
        if reserved.contains(name) {
            return "\(name) is a core command name"
        }
        if Ipc.movedCommandNames.contains(name) {
            return taken ? "the command name is declared twice" : nil
        }
        let parts = name.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else {
            return "a command name is <plugin>:<verb>"
        }
        guard parts[0] == owner else {
            return "a command name starts with the plugin's own name"
        }
        guard !parts[1].isEmpty else {
            return "a command name has a verb after the colon"
        }
        guard parts[1].range(of: "^[a-z0-9-]+$", options: .regularExpression) != nil else {
            return "a verb is lowercase letters, digits and hyphens"
        }
        guard !taken else {
            return "the command name is declared twice"
        }
        return nil
    }
}

final class PluginHostHandle: PluginHost {
    private let engine: Engine
    private let owner: String
    private lazy var decorations = WindowDecorationObserver(engine: engine)
    private(set) var layoutOverride: (any LayoutOverride)?

    init(engine: Engine, owner: String) {
        self.engine = engine
        self.owner = owner
    }

    var monitors: [MonitorInfo] {
        engine.store.monitors
    }

    var windowDecorations: any WindowDecorationObservation {
        decorations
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

    func activeWorkspace(for monitor: MonitorId) -> Workspace? {
        engine.store.activeWorkspace(for: monitor)
    }

    func claim(layoutExtension entry: any LayoutExtension) -> Bool {
        engine.claim(layoutExtension: entry)
    }

    func claim(inputExtension entry: any InputExtension) -> Bool {
        engine.claim(inputExtension: entry)
    }

    func claim(transitionExtension entry: any TransitionExtension) -> Bool {
        engine.claim(transitionExtension: entry)
    }

    @discardableResult func add(layoutOverride provider: any LayoutOverride) -> Bool {
        guard engine.add(layoutOverride: provider) else { return false }
        layoutOverride = provider
        return true
    }

    func layoutPin(monitor: MonitorId, workspaceIndex: Int) -> LayoutPin? {
        engine.layoutPin(monitor: monitor, workspaceIndex: workspaceIndex)
    }

    func layoutPinFrame(monitor: MonitorId, workspaceIndex: Int) -> Box? {
        engine.pinnedFrame(monitor: monitor, workspaceIndex: workspaceIndex)?.frame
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
        engine.reservedRegionMonitor(window: window, at: point)
    }

    func setReservedRegionFill(_ action: FillAction, on monitor: MonitorId) {
        guard engine.reservedRegionMonitor(on: monitor) != nil else { return }
        switch action {
        case .on: engine.setPanelMaximize(on: true)
        case .off: engine.setPanelMaximize(on: false)
        case .toggle: engine.togglePanelMaximize()
        }
    }

    @discardableResult func add(chord: PluginChordSpec) -> Bool {
        engine.add(chord: chord)
    }

    @discardableResult func add(optionTap: PluginTapSpec) -> Bool {
        engine.add(optionTap: optionTap)
    }

    @discardableResult func add(hold: PluginHoldSpec) -> Bool {
        engine.add(hold: hold)
    }

    @discardableResult func add(pointer: PluginPointerSpec) -> Bool {
        engine.add(pointer: pointer)
    }

    func applyFrame(_ id: WindowId, _ frame: Box, on monitor: MonitorId?, forceSize: Bool) {
        engine.applyFrame(id, frame, on: monitor, forceSize: forceSize)
    }


    func dispatchFrame(_ id: WindowId, _ frame: Box, on monitor: MonitorId, forceSize: Bool) -> Bool {
        engine.dispatchFrame(id: id, frame: frame, on: monitor, forceSize: forceSize)
    }

    func raise(_ windows: [WindowId]) {
        engine.raise(windows)
    }

    func parkFrame(for record: WindowRecord, monitor: MonitorInfo, corner: ParkCorner?) -> Box {
        engine.parkFrame(for: record, monitor: monitor, corner: corner)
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
        guard engine.reservedRegionMonitor(on: monitor) != nil else { return }
        _ = engine.setPanel(.off)
    }

    func isPanelWindow(_ id: WindowId) -> Bool {
        engine.isPanelWindow(id)
    }

    func desktopImage(for screen: NSScreen) -> CGImage? {
        guard let request = engine.wallpaperCache.request(for: screen) else { return nil }
        return engine.wallpaperCache.image(for: request)
    }

    @discardableResult func claimFloatingWindow(_ id: WindowId) -> Bool {
        engine.claimFloatingWindow(id, owner: owner)
    }

    func releaseFloatingWindow(_ id: WindowId) {
        engine.releaseFloatingWindow(id, owner: owner)
    }

    func isFloatingWindow(_ id: WindowId) -> Bool {
        engine.isFloatingWindow(id)
    }

    func detachOwnedWindow(_ record: WindowRecord) {
        engine.detachOwnedWindow(record)
    }

    func releaseOwnedWindow(_ id: WindowId) {
        engine.releaseOwnedWindow(id)
    }

    func setOverlayRetreat(on: Bool, monitorID: MonitorId) {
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

    public func claim(layoutExtension entry: any LayoutExtension) -> Bool {
        guard layoutExtension == nil else {
            let line = "[wm] \(type(of: entry)) cannot claim the layout extension; it has an owner\n"
            FileHandle.standardError.write(Data(line.utf8))
            return false
        }
        layoutExtension = entry
        return true
    }

    public func claim(inputExtension entry: any InputExtension) -> Bool {
        input?.claim(inputExtension: entry) ?? false
    }

    public func claim(transitionExtension entry: any TransitionExtension) -> Bool {
        guard transitionExtension == nil else {
            let line = "[wm] \(type(of: entry)) cannot claim the transition extension; it has an owner\n"
            FileHandle.standardError.write(Data(line.utf8))
            return false
        }
        transitionExtension = entry
        return true
    }

    @discardableResult func add(command: PluginCommandSpec, owner: String) -> Bool {
        commands.add(command, owner: owner)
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

    @discardableResult public func add(pointer: PluginPointerSpec) -> Bool {
        guard let owner = pluginBeingServed else {
            refusePluginRegistration(
                "pointer refused: a plugin registers its pointer profile while it is constructed"
            )
            return false
        }
        return pointers.add(pointer, owner: owner)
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

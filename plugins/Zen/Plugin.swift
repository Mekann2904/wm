import Foundation
import WmCore

/// The zen state: per workspace the window centered alone, and whether it fills
/// the area. Keyed by the `Workspace` object in memory (a hibernated Space keeps
/// its zen) and by display identity, native Space and workspace id in the
/// plugin's state file, the way `StatePersistence` keys its own workspaces.
final class ZenPins: LayoutOverride {
    let precedence = 1

    struct Record: Codable, Equatable {
        var display: String
        var space: Int?
        var workspace: Int
        var window: WindowId
        var fills: Bool
    }

    private struct Entry {
        weak var workspace: Workspace?
        var record: Record
    }

    private let state: PluginState
    private weak var host: (any PluginHost)?
    private var outerGap: Double
    var widthFraction: Double
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var restored: [Record]

    init(state: PluginState, host: any PluginHost, outerGap: Double, widthFraction: Double) {
        self.state = state
        self.host = host
        self.outerGap = outerGap
        self.widthFraction = widthFraction
        restored = state.read([Record].self) ?? []
    }

    func update(outerGap: Double, widthFraction: Double) {
        self.outerGap = outerGap
        self.widthFraction = widthFraction
    }

    func pin(in workspace: Workspace, monitor: MonitorInfo) -> LayoutPin? {
        entry(for: workspace, monitor: monitor).map { Self.pin($0.record.window) }
    }

    func frame(for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo, area: Box) -> Box {
        let fills = entry(for: workspace, monitor: monitor)?.record.fills ?? false
        return ZenRules.targetBox(
            area: ZenRules.area(of: monitor, outerGap: outerGap),
            widthFraction: fills ? 1 : widthFraction)
    }

    /// `.on` and `.toggle` decide whether the centered window fills the area; the pin stays.
    func setFill(_ action: FillAction, for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) {
        let key = ObjectIdentifier(workspace)
        guard entries[key]?.workspace === workspace else { return }
        let fills = entries[key]!.record.fills
        let next = action == .on || (action == .toggle && !fills)
        guard next != fills else { return }
        entries[key]!.record.fills = next
        persist()
        host?.relayout(monitor: monitor.id)
    }

    func release(_ pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) {
        guard let current = entry(for: workspace, monitor: monitor), current.record.window == pin.window else { return }
        entries[ObjectIdentifier(workspace)] = nil
        persist()
    }

    /// A click selected `window` into the pin: it becomes the centered window, un-filled.
    func selected(_ window: WindowId, pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) -> Bool {
        guard let current = entry(for: workspace, monitor: monitor) else { return false }
        // The target selected again, from the overview or a focus report, stays as it is.
        guard current.record.window != window else { return true }
        entries[ObjectIdentifier(workspace)]!.record.window = window
        entries[ObjectIdentifier(workspace)]!.record.fills = false
        persist()
        return true
    }

    /// Zen follows an overview click into a workspace without it; the dock
    /// gives way as it does on any entry, before the engine relayouts.
    func followsSelection(_ window: WindowId, into workspace: Workspace, monitor: MonitorInfo) -> Bool {
        defer { host?.dismissReservedRegion(on: monitor.id) }
        return start(window, in: workspace, monitor: monitor)
    }

    /// Centers `window` alone in `workspace`; false when it already is.
    @discardableResult func start(_ window: WindowId, in workspace: Workspace, monitor: MonitorInfo) -> Bool {
        if let current = entry(for: workspace, monitor: monitor), current.record.window == window { return false }
        entries[ObjectIdentifier(workspace)] = Entry(workspace: workspace, record: Record(
            display: monitor.displayIdentity, space: host?.spaceID(for: monitor.id),
            workspace: workspace.id, window: window, fills: false))
        persist()
        return true
    }

    /// Ends the zen of `workspace`; false when it had none.
    @discardableResult func end(in workspace: Workspace, monitor: MonitorInfo) -> Bool {
        guard entry(for: workspace, monitor: monitor) != nil else { return false }
        entries[ObjectIdentifier(workspace)] = nil
        persist()
        return true
    }

    var records: [Record] {
        entries.values.filter { $0.workspace != nil }.map(\.record).sorted {
            ($0.display, $0.space ?? 0, $0.workspace) < ($1.display, $1.space ?? 0, $1.workspace)
        }
    }

    private func entry(for workspace: Workspace, monitor: MonitorInfo) -> Entry? {
        if entries.isEmpty && restored.isEmpty { return nil }
        let key = ObjectIdentifier(workspace)
        if let entry = entries[key] {
            if entry.workspace === workspace { return entry }
            // The workspace the key was held for is gone and another sits at its address: its
            // record returns to the restored ones, and this workspace reads its own.
            entries[key] = nil
            restored.append(entry.record)
        }
        guard !restored.isEmpty else { return nil }
        let display = monitor.displayIdentity
        let space = host?.spaceID(for: monitor.id)
        guard let record = restored.first(where: {
            $0.display == display && $0.space == space && $0.workspace == workspace.id
        }) else { return nil }
        restored.removeAll { $0 == record }
        entries[key] = Entry(workspace: workspace, record: record)
        return entries[key]
    }

    /// Writes the live records and those of the Spaces not visited since launch; a record joins
    /// the live ones when its Space is first shown, so an operation on another Space keeps it.
    private func persist() {
        entries = entries.filter { $0.value.workspace != nil }
        state.write(records + restored)
    }

    private static func pin(_ window: WindowId) -> LayoutPin {
        LayoutPin(window: window, solitary: true, releasedByPan: true)
    }
}

public final class Feature: WmPlugin {
    private let host: any PluginHost
    let pins: ZenPins
    private var settings: ZenSettings

    public init(context: PluginContext) {
        host = context.host
        settings = ZenSettings(context.settings)
        pins = ZenPins(state: PluginState(directory: context.stateDirectory), host: context.host,
                       outerGap: context.config.outerGap, widthFraction: settings.widthFraction)
        _ = context.host.add(layoutOverride: pins)
    }

    public func start() {}

    public func reload(context: PluginContext) {
        settings = ZenSettings(context.settings)
        pins.update(outerGap: context.config.outerGap, widthFraction: settings.widthFraction)
    }

    public static let commands: [PluginCommandSpec] = [
        Feature.make("zen [toggle|on|off|swap window-id]", on: Feature.self) { feature, arguments in
            feature.zen(arguments)
        }
    ]

    func zen(_ arguments: [String]) -> Ipc.Response {
        let action = arguments.first ?? "toggle"
        switch action {
        case "on":
            guard set(on: true) else { return .failure("zen: no tiled window is focused to pin") }
        case "off":
            guard set(on: false) else { return .failure("zen: no zen target is centered to end") }
        case "toggle":
            toggle()
        case "swap":
            guard arguments.count > 1, let id = UInt64(arguments[1]) else {
                return .failure("zen swap: expected a window id (`status` lists them)")
            }
            guard swap(WindowId(id)) else {
                return .failure("zen swap: window \(id) is not a tiled window of a zen workspace")
            }
        default:
            return .failure("zen: expected toggle|on|off|swap <id>, got `\(action)`")
        }
        return .success()
    }

    private func location(of window: WindowId) -> (monitor: MonitorInfo, workspace: Workspace, index: Int)? {
        guard let location = host.assignment(of: window),
            let monitor = host.monitors.first(where: { $0.id == location.monitor }),
            host.workspaces(for: location.monitor).indices.contains(location.index)
        else { return nil }
        return (monitor, host.workspaces(for: location.monitor)[location.index], location.index)
    }

    @discardableResult func set(on: Bool) -> Bool {
        guard let focused = host.focusedWindowID, let place = location(of: focused) else {
            return on ? false : host.releaseSolitaryLayoutPins()
        }
        if on {
            if pins.pin(in: place.workspace, monitor: place.monitor)?.window == focused { return true }
            let entering = pins.pin(in: place.workspace, monitor: place.monitor) == nil
            _ = host.displaceLayoutPins(monitor: place.monitor.id, workspaceIndex: place.index)
            _ = pins.start(focused, in: place.workspace, monitor: place.monitor)
            if entering { host.dismissReservedRegion(on: place.monitor.id) }
            host.relayout(monitor: place.monitor.id)
            return true
        }
        guard pins.pin(in: place.workspace, monitor: place.monitor) != nil else {
            return host.releaseSolitaryLayoutPins()
        }
        _ = pins.end(in: place.workspace, monitor: place.monitor)
        host.relayout(monitor: place.monitor.id)
        return true
    }

    func toggle() {
        let monitor: MonitorId
        let index: Int
        if let focused = host.focusedWindowID, let place = location(of: focused) {
            monitor = place.monitor.id
            index = place.index
        } else if let focusedMonitor = host.focusedMonitor(),
            let active = host.activeWorkspaceIndex(for: focusedMonitor)
        {
            monitor = focusedMonitor
            index = active
        } else {
            return
        }
        if host.layoutPin(monitor: monitor, workspaceIndex: index)?.solitary == true {
            _ = host.releaseLayoutPins(monitor: monitor, workspaceIndex: index)
            host.relayout(monitor: monitor)
        } else {
            _ = set(on: true)
        }
    }

    @discardableResult func swap(_ window: WindowId) -> Bool {
        guard let place = location(of: window),
            let pin = host.layoutPin(monitor: place.monitor.id, workspaceIndex: place.index), pin.solitary,
            pins.pin(in: place.workspace, monitor: place.monitor) != nil
        else { return false }
        if pin.window == window { return true }
        _ = pins.selected(window, pin: pin, in: place.workspace, monitor: place.monitor)
        if host.focusedWindowID != window {
            _ = host.requestFocus(window)
        }
        host.relayout(monitor: place.monitor.id)
        return true
    }
}

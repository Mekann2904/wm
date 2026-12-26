import Foundation
import WmCore

/// The maximize state: per workspace, the window pinned to the tiling area.
/// Keyed by the `Workspace` object in memory (so a hibernated Space keeps its
/// pin) and by display identity, native Space and workspace id in the plugin's
/// state file, the way `StatePersistence` keys its own workspaces.
final class MaximizePins: LayoutOverride {
    let precedence = 0

    struct Record: Codable, Equatable {
        var display: String
        var space: Int?
        var workspace: Int
        var window: WindowId
    }

    private struct Entry {
        weak var workspace: Workspace?
        var record: Record
    }

    private let state: PluginState
    private weak var host: (any PluginHost)?
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var restored: [Record]

    init(state: PluginState, host: any PluginHost) {
        self.state = state
        self.host = host
        restored = state.read([Record].self) ?? []
    }

    func pin(in workspace: Workspace, monitor: MonitorInfo) -> LayoutPin? {
        if entries.isEmpty && restored.isEmpty { return nil }
        let key = ObjectIdentifier(workspace)
        if let entry = entries[key] {
            if entry.workspace === workspace { return Self.pin(entry.record.window) }
            // The workspace the key was held for is gone and another sits at its address: its
            // record returns to the restored ones, and this workspace reads its own.
            entries[key] = nil
            restored.append(entry.record)
        }
        guard !restored.isEmpty else { return nil }
        let identity = Record(display: monitor.displayIdentity, space: host?.spaceID(for: monitor.id),
                              workspace: workspace.id, window: 0)
        guard let record = restored.first(where: {
            $0.display == identity.display && $0.space == identity.space && $0.workspace == identity.workspace
        }) else { return nil }
        restored.removeAll { $0 == record }
        entries[key] = Entry(workspace: workspace, record: record)
        return Self.pin(record.window)
    }

    func frame(for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo, area: Box) -> Box {
        area
    }

    /// `.on` keeps the pin; `.off` and `.toggle` release it and relayout the monitor.
    func setFill(_ action: FillAction, for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) {
        guard action != .on, drop(pin, in: workspace) else { return }
        host?.relayout(monitor: monitor.id)
    }

    /// The engine ended the pin (stale window, pan, displacement): no relayout, the engine publishes.
    func release(_ pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) {
        _ = drop(pin, in: workspace)
    }

    private func drop(_ pin: LayoutPin, in workspace: Workspace) -> Bool {
        let key = ObjectIdentifier(workspace)
        guard let entry = entries[key], entry.workspace === workspace, entry.record.window == pin.window else { return false }
        entries[key] = nil
        persist()
        return true
    }

    func carry(_ pin: LayoutPin, from: Workspace, to: Workspace, monitor: MonitorInfo) {
        guard let entry = entries[ObjectIdentifier(from)], entry.workspace === from, entry.record.window == pin.window else { return }
        entries[ObjectIdentifier(from)] = nil
        var record = entry.record
        record.display = monitor.displayIdentity
        record.space = host?.spaceID(for: monitor.id)
        record.workspace = to.id
        entries[ObjectIdentifier(to)] = Entry(workspace: to, record: record)
        replaceRestored(with: record)
        persist()
    }

    /// A record written for a workspace replaces the one a launch restored for it, so the old
    /// pin cannot resurface when the new one ends.
    private func replaceRestored(with record: Record) {
        restored.removeAll { $0.display == record.display && $0.space == record.space && $0.workspace == record.workspace }
    }

    /// Writes the live records and those of the Spaces not visited since launch; a record joins
    /// the live ones when its Space is first shown, so an operation on another Space keeps it.
    private func persist() {
        entries = entries.filter { $0.value.workspace != nil }
        state.write(records + restored)
    }

    /// Maximizes `window` in `workspace` and relayouts; false when it already is maximized there.
    @discardableResult func maximize(_ window: WindowId, in workspace: Workspace, monitor: MonitorInfo) -> Bool {
        let key = ObjectIdentifier(workspace)
        if let entry = entries[key], entry.workspace === workspace, entry.record.window == window { return false }
        let record = Record(display: monitor.displayIdentity, space: host?.spaceID(for: monitor.id),
                            workspace: workspace.id, window: window)
        entries[key] = Entry(workspace: workspace, record: record)
        replaceRestored(with: record)
        persist()
        host?.relayout(monitor: monitor.id)
        return true
    }

    /// Ends whatever the workspace maximizes and relayouts; false when it maximized nothing.
    @discardableResult func unmaximize(in workspace: Workspace, monitor: MonitorInfo) -> Bool {
        let key = ObjectIdentifier(workspace)
        guard let entry = entries[key], entry.workspace === workspace else { return false }
        entries[key] = nil
        persist()
        host?.relayout(monitor: monitor.id)
        return true
    }

    var records: [Record] {
        entries.values.filter { $0.workspace != nil }.map(\.record).sorted {
            ($0.display, $0.space ?? 0, $0.workspace) < ($1.display, $1.space ?? 0, $1.workspace)
        }
    }

    private static func pin(_ window: WindowId) -> LayoutPin {
        LayoutPin(window: window, solitary: false, releasedByPan: false)
    }
}

public final class Feature: WmPlugin {
    private let host: any PluginHost
    private let pins: MaximizePins

    public init(context: PluginContext) {
        host = context.host
        pins = MaximizePins(state: PluginState(directory: context.stateDirectory), host: context.host)
        _ = context.host.add(layoutOverride: pins)
    }

    public static let commands: [PluginCommandSpec] = [
        Feature.make("fullscreen [toggle|on|off]", on: Feature.self) { feature, arguments in
            feature.fullscreen(arguments.first ?? "toggle")
        }
    ]

    public func start() {}

    func fullscreen(_ action: String) -> Ipc.Response {
        guard let fill = FillAction(action) else {
            return .failure("fullscreen: expected toggle|on|off, got `\(action)`")
        }
        host.alignInputFocusToPointer()
        if let monitor = host.reservedRegionMonitor(window: host.focusedWindowID, at: host.pointerLocation()) {
            host.setReservedRegionFill(fill, on: monitor)
            return .success()
        }
        guard let focused = host.focusedWindowID, let location = host.assignment(of: focused),
            let monitor = host.monitors.first(where: { $0.id == location.monitor }),
            host.workspaces(for: location.monitor).indices.contains(location.index)
        else { return .success() }
        let workspace = host.workspaces(for: location.monitor)[location.index]
        if let pin = host.layoutPin(monitor: location.monitor, workspaceIndex: location.index),
            pin.solitary || pin.window == focused
        {
            host.setLayoutPinFill(fill, monitor: location.monitor, workspaceIndex: location.index)
            return .success()
        }
        switch fill {
        case .off:
            _ = pins.unmaximize(in: workspace, monitor: monitor)
        case .on, .toggle:
            if pins.maximize(focused, in: workspace, monitor: monitor) {
                _ = host.requestFocus(focused)
            }
        }
        return .success()
    }
}

extension FillAction {
    init?(_ text: String) {
        switch text {
        case "on": self = .on
        case "off": self = .off
        case "toggle": self = .toggle
        default: return nil
        }
    }
}

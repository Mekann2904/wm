import Foundation
import WmCore

/// The layout override providers of an engine, highest precedence first and
/// in registration order within a precedence.
package final class LayoutPins {
    package private(set) var providers: [any LayoutOverride] = []

    package func add(_ provider: any LayoutOverride) {
        providers.append(provider)
        providers = providers.enumerated()
            .sorted { left, right in
                left.element.precedence != right.element.precedence
                    ? left.element.precedence > right.element.precedence
                    : left.offset < right.offset
            }
            .map(\.element)
    }

    func remove(_ provider: any LayoutOverride) {
        providers.removeAll { $0 === provider }
    }
}

extension Engine {
    @discardableResult func add(layoutOverride provider: any LayoutOverride) -> Bool {
        guard let owner = pluginBeingServed else {
            refusePluginRegistration(
                "\(type(of: provider)) refused: a plugin registers its layout override while it is constructed"
            )
            return false
        }
        pins.add(provider)
        return true
    }

    /// A workspace's layout members are its columns, and while its grid is off, its floats.
    func isLayoutMember(_ window: WindowId, of workspace: Workspace) -> Bool {
        workspace.state.columns.contains { $0.contains(window) }
            || (!workspace.grid.isOn && workspace.floating[window] != nil)
    }

    /// Releases every pin whose window is no longer a live layout member of the workspace.
    package func releaseStaleLayoutPins(in context: (monitor: MonitorInfo, workspace: Workspace)) {
        guard !pins.providers.isEmpty else { return }
        for provider in pins.providers {
            if let pin = provider.pin(in: context.workspace, monitor: context.monitor),
                !isLayoutMember(pin.window, of: context.workspace)
            {
                provider.release(pin, in: context.workspace, monitor: context.monitor)
            }
        }
    }

    /// The effective pin and its provider: the first one whose window is still
    /// a layout member, by precedence, after telling the providers below it to
    /// release theirs.
    func layoutOverridePin(
        in context: (monitor: MonitorInfo, workspace: Workspace)
    ) -> (provider: any LayoutOverride, pin: LayoutPin)? {
        let providers = pins.providers
        guard !providers.isEmpty else { return nil }
        for (index, provider) in providers.enumerated() {
            guard let pin = provider.pin(in: context.workspace, monitor: context.monitor) else { continue }
            guard isLayoutMember(pin.window, of: context.workspace) else {
                provider.release(pin, in: context.workspace, monitor: context.monitor)
                continue
            }
            for lower in providers[(index + 1)...] {
                if let shadowed = lower.pin(in: context.workspace, monitor: context.monitor) {
                    lower.release(shadowed, in: context.workspace, monitor: context.monitor)
                }
            }
            return (provider, pin)
        }
        return nil
    }

    package func layoutPin(monitor: MonitorId, workspaceIndex: Int) -> LayoutPin? {
        guard !pins.providers.isEmpty,
            let context = workspaceContext(monitorID: monitor, index: workspaceIndex)
        else { return nil }
        return layoutOverridePin(in: context)?.pin
    }

    /// The effective pin of the workspace and the frame its provider gives it.
    package func pinnedFrame(
        monitor: MonitorId,
        workspaceIndex: Int
    ) -> (pin: LayoutPin, frame: Box)? {
        guard !pins.providers.isEmpty,
            let context = workspaceContext(monitorID: monitor, index: workspaceIndex),
            let effective = layoutOverridePin(in: context)
        else { return nil }
        return (
            effective.pin,
            effective.provider.frame(
                for: effective.pin, in: context.workspace, monitor: context.monitor,
                area: tilingArea(for: context.monitor))
        )
    }

    func isLayoutPin(_ id: WindowId) -> Bool {
        guard !pins.providers.isEmpty else { return false }
        return assignment(of: id).flatMap { layoutPin(monitor: $0.monitor, workspaceIndex: $0.index) }?.window == id
    }

    func solitaryLayoutPin(_ id: WindowId) -> Bool {
        guard !pins.providers.isEmpty else { return false }
        return assignment(of: id).flatMap { layoutPin(monitor: $0.monitor, workspaceIndex: $0.index) }
            .map { $0.window == id && $0.solitary } ?? false
    }

    /// Ends every pin in the workspace; a provider named in `except` keeps its own.
    @discardableResult func releaseLayoutPins(
        monitor: MonitorId,
        workspaceIndex: Int,
        except kept: (any LayoutOverride)? = nil
    ) -> Bool {
        guard !pins.providers.isEmpty,
            let context = workspaceContext(monitorID: monitor, index: workspaceIndex)
        else { return false }
        var released = false
        for provider in pins.providers where provider !== kept {
            if let pin = provider.pin(in: context.workspace, monitor: context.monitor) {
                provider.release(pin, in: context.workspace, monitor: context.monitor)
                released = true
            }
        }
        return released
    }

    /// Ends every pin `provider` holds on every workspace, and the provider itself.
    func releaseLayoutPins(of provider: any LayoutOverride) {
        for monitor in store.monitors {
            for workspace in store.workspaces(for: monitor.id) {
                if let pin = provider.pin(in: workspace, monitor: monitor) {
                    provider.release(pin, in: workspace, monitor: monitor)
                }
            }
        }
        pins.remove(provider)
    }

    /// `fullscreen` reached the pin of the workspace; false when there is none.
    @discardableResult package func setLayoutPinFill(_ action: FillAction, monitor: MonitorId, workspaceIndex: Int) -> Bool {
        guard let context = workspaceContext(monitorID: monitor, index: workspaceIndex),
            let effective = layoutOverridePin(in: context)
        else { return false }
        effective.provider.setFill(action, for: effective.pin, in: context.workspace, monitor: context.monitor)
        return true
    }
}

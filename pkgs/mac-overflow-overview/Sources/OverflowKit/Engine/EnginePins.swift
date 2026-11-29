import Foundation

/// The layout override providers of an engine, highest precedence first and
/// in registration order within a precedence.
final class LayoutPins {
    private(set) var providers: [any LayoutOverride] = []

    func add(_ provider: any LayoutOverride) {
        providers.append(provider)
        providers = providers.enumerated()
            .sorted { left, right in
                left.element.precedence != right.element.precedence
                    ? left.element.precedence > right.element.precedence
                    : left.offset < right.offset
            }
            .map(\.element)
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

    func isTiledMember(_ window: WindowId, of workspace: Workspace) -> Bool {
        workspace.state.columns.contains { $0.contains(window) }
    }

    /// Releases every pin whose window is no longer a live tiled member of the workspace.
    func releaseStaleLayoutPins(in context: (monitor: MonitorInfo, workspace: Workspace)) {
        for provider in pins.providers {
            if let pin = provider.pin(in: context.workspace, monitor: context.monitor),
                !isTiledMember(pin.window, of: context.workspace)
            {
                provider.release(pin, in: context.workspace, monitor: context.monitor)
            }
        }
    }

    /// The effective pin and its provider: the first one whose window is still
    /// a tiled member, by precedence, after telling the providers below it to
    /// release theirs.
    func layoutOverridePin(
        in context: (monitor: MonitorInfo, workspace: Workspace)
    ) -> (provider: any LayoutOverride, pin: LayoutPin)? {
        let providers = pins.providers
        for (index, provider) in providers.enumerated() {
            guard let pin = provider.pin(in: context.workspace, monitor: context.monitor) else { continue }
            guard isTiledMember(pin.window, of: context.workspace) else {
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

    func layoutPin(monitor: MonitorId, workspaceIndex: Int) -> LayoutPin? {
        guard let context = workspaceContext(monitorID: monitor, index: workspaceIndex) else { return nil }
        return layoutOverridePin(in: context)?.pin
    }

    /// The effective pin of the workspace and the frame its provider gives it.
    func pinnedFrame(
        monitor: MonitorId,
        workspaceIndex: Int
    ) -> (pin: LayoutPin, frame: Box)? {
        guard let context = workspaceContext(monitorID: monitor, index: workspaceIndex),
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
        assignment(of: id).flatMap { layoutPin(monitor: $0.monitor, workspaceIndex: $0.index) }?.window == id
    }

    func solitaryLayoutPin(_ id: WindowId) -> Bool {
        assignment(of: id).flatMap { layoutPin(monitor: $0.monitor, workspaceIndex: $0.index) }
            .map { $0.window == id && $0.solitary } ?? false
    }

    /// Ends every pin in the workspace; a provider named in `except` keeps its own.
    @discardableResult func releaseLayoutPins(
        monitor: MonitorId,
        workspaceIndex: Int,
        except kept: (any LayoutOverride)? = nil
    ) -> Bool {
        guard let context = workspaceContext(monitorID: monitor, index: workspaceIndex) else { return false }
        var released = false
        for provider in pins.providers where provider !== kept {
            if let pin = provider.pin(in: context.workspace, monitor: context.monitor) {
                provider.release(pin, in: context.workspace, monitor: context.monitor)
                released = true
            }
        }
        return released
    }

    /// `fullscreen` reached the pin of the workspace; false when there is none.
    @discardableResult func setLayoutPinFill(_ action: FillAction, monitor: MonitorId, workspaceIndex: Int) -> Bool {
        guard let context = workspaceContext(monitorID: monitor, index: workspaceIndex),
            let effective = layoutOverridePin(in: context)
        else { return false }
        effective.provider.setFill(action, for: effective.pin, in: context.workspace, monitor: context.monitor)
        return true
    }
}

/// The maximize and zen fields `Workspace` still carries. Deleted as
/// `plugins/Maximize` and `plugins/Zen` take the fields over.
final class WorkspaceFieldPins: LayoutOverride {
    let precedence = 0
    private unowned let engine: Engine

    init(engine: Engine) {
        self.engine = engine
    }

    func pin(in workspace: Workspace, monitor: MonitorInfo) -> LayoutPin? {
        if let zen = workspace.zen {
            workspace.maximized = nil
            return LayoutPin(window: zen, solitary: true, releasedByPan: true)
        }
        if let maximized = workspace.maximized {
            return LayoutPin(window: maximized, solitary: false, releasedByPan: false)
        }
        return nil
    }

    func frame(for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo, area: Box) -> Box {
        pin.solitary
            ? Engine.zenTargetBox(
                area: engine.zenArea(for: monitor),
                widthFraction: workspace.zenMaximized ? 1.0 : engine.config.zen.widthFraction)
            : area
    }

    func setFill(_ action: FillAction, for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) {
        if pin.solitary {
            let fills = workspace.zenMaximized
            workspace.zenMaximized = action == .on || (action == .toggle && !fills)
            return
        }
        if action == .off || action == .toggle { workspace.maximized = nil }
    }

    func release(_ pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) {
        if pin.solitary {
            guard workspace.zen == pin.window else { return }
            workspace.zen = nil
            workspace.zenMaximized = false
        } else if workspace.maximized == pin.window {
            workspace.maximized = nil
        }
    }

    func carry(_ pin: LayoutPin, from: Workspace, to: Workspace, monitor: MonitorInfo) {
        release(pin, in: from, monitor: monitor)
        if !pin.solitary { to.maximized = pin.window }
    }

    func selected(_ window: WindowId, pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) -> Bool {
        guard pin.solitary else { return false }
        workspace.zen = window
        workspace.zenMaximized = false
        workspace.maximized = nil
        return true
    }
}

import AppKit
import Foundation
import WmCore

/// The config the panel answers from; a reload replaces it under the same controller.
private final class CurrentConfig {
    var config: Config

    init(_ config: Config) {
        self.config = config
    }
}

/// The side panel: a dock of marked windows on the edge of a display. The plugin claims the
/// kernel's reserved region in its construction, and owns the edge button while it runs.
public final class Feature: WmPlugin {
    private let button = SidePanelButtonController()
    private let current: CurrentConfig
    private(set) var controller: PanelController?

    public init(context: PluginContext) {
        current = CurrentConfig(context.config)
        let current = current
        controller = context.host.claim(region: { source in
            PanelController(
                source: source, config: { current.config }, appIsRunning: PanelController.panelAppRunning)
        })
        controller?.source.regionChanges.add { [weak self] in self?.refreshButton() }
    }

    public func start() {
        guard let controller else { return }
        button.start(
            onToggle: { [weak controller] in controller?.setOpen(.toggle) },
            onScroll: { [weak controller] delta in controller?.cycle(delta) }
        )
        refreshButton()
    }

    public func stop() {
        button.stop()
    }

    public func reload(context: PluginContext) {
        current.config = context.config
        refreshButton()
    }

    private func refreshButton() {
        guard let controller else { return }
        let dock = controller.panelMonitor()
        let monitors = controller.source.monitors
            .filter { $0.id != dock?.id }
            .reduce(into: dock.map { [$0] } ?? []) { $0.append($1) }
        button.refresh(
            visible: controller.regionStatus != nil,
            monitors: monitors,
            innerGap: current.config.innerGap,
            outerGap: current.config.outerGap
        )
    }
}

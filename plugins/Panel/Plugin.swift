import AppKit
import Foundation
import WmCore

/// The side panel: a dock of marked windows on the edge of a display. The plugin claims the
/// kernel's reserved region in its construction, and owns the edge button while it runs.
public final class Feature: WmPlugin {
    private let button = SidePanelButtonController()
    private(set) var controller: PanelController?
    /// Whether `start` ran and `stop` did not since: only a running plugin moves its button.
    private var running = false
    /// Whether the plugin last asked its button to show the strip.
    private(set) var stripVisible = false

    public init(context: PluginContext) {
        controller = context.host.claim(region: { source in
            PanelController(
                source: source, config: { source.configuration }, appIsRunning: PanelController.panelAppRunning)
        })
        controller?.source.regionChanges.add { [weak self] in self?.refreshButton() }
    }

    public func start() {
        running = true
        guard let controller else { return }
        button.start(
            onToggle: { [weak controller] in controller?.setOpen(.toggle) },
            onScroll: { [weak controller] delta in controller?.cycle(delta) }
        )
        refreshButton()
    }

    public func stop() {
        running = false
        button.stop()
    }

    /// A reload may have moved the gaps the strip is laid out with.
    public func reload(context: PluginContext) {
        refreshButton()
    }

    private func refreshButton() {
        guard running, let controller else { return }
        let dock = controller.panelMonitor()
        let monitors = controller.source.monitors
            .filter { $0.id != dock?.id }
            .reduce(into: dock.map { [$0] } ?? []) { $0.append($1) }
        let visible = controller.regionStatus != nil
        stripVisible = visible
        button.refresh(
            visible: visible,
            monitors: monitors,
            innerGap: controller.source.configuration.innerGap,
            outerGap: controller.source.configuration.outerGap
        )
    }
}

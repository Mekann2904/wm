import AppKit
import Foundation
import WmCore

import WmWidgets
/// The side panel: a dock of marked windows on the edge of a display. The plugin claims the
/// kernel's reserved region in its construction, and owns the edge button and the `panel`
/// command while it runs.
public final class Feature: WmPlugin {
    /// The command the panel kept when it moved out of the daemon: `panel` takes at most one
    /// word and reads `toggle` when the word is missing.
    public static let commands: [PluginCommandSpec] = [
        PluginCommandSpec(usage: "panel <toggle|on|off|next|prev>", arguments: .oneWord(missing: "toggle")) {
            plugin, words in
            (plugin as? Feature)?.panel(words[0])
                ?? .failure("panel: the plugin of this build does not answer it")
        }
    ]

    private let button = SidePanelButtonController()
    private var screenObserver: NSObjectProtocol?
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
        controller?.settings = PanelSettings(context.settings)
    }

    public func start() {
        running = true
        guard let controller else { return }
        button.start(
            onToggle: { [weak controller] in controller?.setPanel(.toggle) },
            onScroll: { [weak controller] delta in controller?.cyclePanel(delta) }
        )
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // The engine replaces its monitors on a later pass of this queue; the button follows them.
            DispatchQueue.main.async { self?.refreshButton() }
        }
        refreshButton()
    }

    public func stop() {
        running = false
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        screenObserver = nil
        button.stop()
        controller?.stop()
    }

    /// A reload reads the section again. The gaps the strip is laid out with are the kernel's,
    /// and its own reload tells the button through the region's changes.
    public func reload(context: PluginContext) {
        controller?.settings = PanelSettings(context.settings)
    }

    /// `panel <toggle|on|off|next|prev>`: the dock opens, closes or shows the next slot's window.
    func panel(_ action: String) -> Ipc.Response {
        guard let controller else { return .failure("panel: another plugin holds the region") }
        switch action {
        case "on": controller.setPanel(.on)
        case "off": controller.setPanel(.off)
        case "toggle": controller.setPanel(.toggle)
        case "next": controller.cyclePanel(1)
        case "prev", "previous": controller.cyclePanel(-1)
        default: return .failure("panel: expected toggle|on|off|next|prev, got `\(action)`")
        }
        return .success()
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

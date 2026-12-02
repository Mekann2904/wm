import Foundation
import WmCore

public final class Feature: WmPlugin {
    private let controller: TransitionController
    private var monitors: [MonitorInfo]

    public init(context: PluginContext) {
        monitors = context.host.monitors
        controller = TransitionController(
            host: context.host,
            duration: context.config.animationDurationMs / 1000.0,
            easing: context.config.bezier,
            windowsMove: context.config.windowsMove
        )
        _ = context.host.claim(transitionExtension: controller)
    }

    public func start() {}

    public func stop() {
        controller.cancel(on: nil, except: [])
    }

    public func prewarm() {
        controller.prewarm(monitors: monitors)
    }

    public func reload(context: PluginContext) {
        monitors = context.host.monitors
        controller.reload(
            duration: context.config.animationDurationMs / 1000.0,
            easing: context.config.bezier,
            windowsMove: context.config.windowsMove
        )
    }
}

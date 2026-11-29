import Foundation
import OverflowKit

public final class Feature: OverflowPlugin {
    private let controller: ActiveBorderController
    let host: any PluginHost

    public init(context: PluginContext) {
        host = context.host
        controller = ActiveBorderController(
            observations: context.host.windowDecorations,
            config: context.config,
            settings: ActiveBorderSettings(context.settings)
        )
    }

    public func start() {
        controller.start()
    }

    public func stop() {
        controller.stop()
    }

    public func reload(context: PluginContext) {
        controller.reload(
            config: context.config,
            settings: ActiveBorderSettings(context.settings)
        )
    }

    public static let commands: [PluginCommandSpec] = [
        PluginCommandSpec(usage: "measure-corners", answersLater: { plugin, _, respond in
            guard let feature = plugin as? Feature else {
                return respond(.failure("measure-corners: plugin mismatch"))
            }
            feature.measureCorners { report in respond(.success(report)) }
        })
    ]
}

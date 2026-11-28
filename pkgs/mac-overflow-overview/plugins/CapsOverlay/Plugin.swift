import Carbon.HIToolbox
import Foundation
import OverflowKit

public final class Feature: OverflowPlugin {
    private let controller: CapsOverlayController
    private var config: Config

    public init(context: PluginContext) {
        config = context.config
        controller = CapsOverlayController(host: context.host, config: context.config)
        _ = context.host.claim(layoutExtension: controller)
        _ = context.host.claim(inputExtension: controller)
        _ = context.host.add(
            chord: PluginChordSpec(
                keyCode: UInt16(kVK_CapsLock),
                modifiers: [],
                request: Ipc.Request(command: "caps-overlay:toggle"),
                isEnabled: { [weak self] in self?.config.capsOverlay.enabled ?? false }
            )
        )
    }

    public func start() {
        controller.start()
    }

    public func stop() {
        controller.stop()
    }

    public func reload(context: PluginContext) {
        config = context.config
        controller.refresh(config: context.config)
    }

    public static let commands: [PluginCommandSpec] = [
        Feature.make("caps-overlay:toggle", on: Feature.self) { feature, _ in
            feature.answer(toggling: true)
        },
        Feature.make("caps-overlay:status", on: Feature.self) { feature, _ in
            feature.answer(toggling: false)
        }
    ]

    private func answer(toggling: Bool) -> Ipc.Response {
        guard config.capsOverlay.enabled else {
            return .failure("caps-overlay: disabled in config")
        }
        if toggling {
            controller.toggle()
        }
        return .success(controller.statusDescription)
    }
}

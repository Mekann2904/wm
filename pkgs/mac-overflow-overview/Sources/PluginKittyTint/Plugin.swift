import Foundation
import OverflowKit

public final class Feature: OverflowPlugin {
    private let tint: WallpaperTintController

    public init(context: PluginContext) {
        tint = WallpaperTintController(config: context.config)
        context.events.panelChanged.add { [weak self] in
            self?.tint.reassertAfterKittyLaunch()
        }
        context.events.freshKittyLaunch.add { [weak self] in
            self?.tint.reassertAfterKittyLaunch()
        }
        context.events.backgroundChanged.add { [weak self] url in
            self?.tint.evaluate(url: url)
            self?.tint.reassertAfterKittyLaunch()
        }
    }

    public func start() {}

    public func prewarm() {
        tint.evaluateDesktopIfChanged()
    }
}

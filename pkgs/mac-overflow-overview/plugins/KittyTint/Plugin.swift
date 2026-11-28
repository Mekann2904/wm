import Foundation
import OverflowKit

public final class Feature: OverflowPlugin {
    private var tint: WallpaperTintController

    public init(context: PluginContext) {
        tint = WallpaperTintController(config: context.config)
        context.events.panelChanged.add { [weak self] in
            self?.tint.reassertAfterKittyLaunch()
        }
        context.events.freshKittyLaunch.add { [weak self] in
            self?.tint.reassertAfterKittyLaunch()
        }
        context.events.desktopImageChanged.add { [weak self] url in
            self?.tint.evaluate(url: url)
            self?.tint.reassertAfterKittyLaunch()
        }
    }

    public func start() {}

    public func prewarm() {
        tint.evaluateDesktopIfChanged()
    }

    public func reload(context: PluginContext) {
        tint = WallpaperTintController(config: context.config)
        tint.evaluateDesktopIfChanged()
    }
}

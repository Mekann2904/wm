import Foundation
import OverflowKit

public final class Feature: OverflowPlugin {
    private let panel = WallpaperPanelController()
    private let button = SidePanelButtonController()
    private var config: Config
    private var monitors: [MonitorInfo]
    private var directory: String

    public init(context: PluginContext) {
        config = context.config
        monitors = context.host.monitors
        directory = WallpaperSettings(context.settings).directory
        panel.excludeFrame = { [weak button] in
            button?.hitFrame
        }
        let host = context.host
        panel.onApplied = { path in
            host.noteWallpaperApplied(URL(fileURLWithPath: path))
        }
    }

    public func start() {
        panel.start()
        button.start(
            onToggle: { [weak self] in
                _ = self?.panel.setWallpaper(.toggle)
            },
            edge: .left
        )
        refresh()
    }

    public func stop() {
        button.stop()
        panel.stop()
    }

    public func prewarm() {
        panel.prewarm()
    }

    public func reload(context: PluginContext) {
        config = context.config
        monitors = context.host.monitors
        directory = WallpaperSettings(context.settings).directory
        refresh()
    }

    public static let commands: [PluginCommandSpec] = [
        Feature.make("wallpaper:toggle", on: Feature.self) { feature, _ in
            feature.apply(.toggle)
        },
        Feature.make("wallpaper:on", on: Feature.self) { feature, _ in
            feature.apply(.on)
        },
        Feature.make("wallpaper:off", on: Feature.self) { feature, _ in
            feature.apply(.off)
        }
    ]

    private func apply(_ action: WallpaperAction) -> Ipc.Response {
        guard panel.setWallpaper(action) else {
            return .failure("wallpaper: no plugin.wallpaper directory configured")
        }
        return .success()
    }

    private func refresh() {
        panel.refresh(config: config, directory: directory, monitors: monitors)
        button.refresh(
            visible: panel.enabled,
            monitors: monitors,
            innerGap: config.innerGap,
            outerGap: config.outerGap
        )
    }
}

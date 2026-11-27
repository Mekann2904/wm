import Foundation
import OverflowKit

public final class Feature: OverflowPlugin {
    private let panel = WallpaperPanelController()
    private let button = SidePanelButtonController()
    private var config: Config
    private var monitors: [MonitorInfo]

    public init(context: PluginContext) {
        config = context.config
        monitors = context.host.monitors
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

    public func reload(config: Config, monitors: [MonitorInfo]) {
        self.config = config
        self.monitors = monitors
        refresh()
    }

    public static let commands: [PluginCommandSpec] = [
        Feature.make("wallpaper <toggle|on|off>", on: Feature.self) { feature, args in
            let action = args.first ?? "toggle"
            guard let parsed = WallpaperAction(rawValue: action) else {
                return .failure("wallpaper: expected toggle|on|off, got `\(action)`")
            }
            guard feature.panel.setWallpaper(parsed) else {
                return .failure("wallpaper: no [wallpaper] directory configured")
            }
            return .success()
        }
    ]

    private func refresh() {
        panel.refresh(config: config, monitors: monitors)
        button.refresh(
            visible: panel.enabled,
            monitors: monitors,
            innerGap: config.innerGap,
            outerGap: config.outerGap
        )
    }
}

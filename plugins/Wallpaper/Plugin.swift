import AppKit
import Foundation
import WmCore

import WmWidgets
public final class Feature: WmPlugin {
    private let host: any PluginHost
    private let panel = WallpaperPanelController()
    private let button = SidePanelButtonController()
    private var screenObserver: NSObjectProtocol?
    private var config: Config
    private var directory: String

    public init(context: PluginContext) {
        host = context.host
        config = context.config
        directory = WallpaperSettings(context.settings).directory
        panel.excludeFrame = { [weak button] in
            button?.hitFrame
        }
    }

    public func start() {
        panel.start()
        button.start(
            onToggle: { [weak self] in
                self?.refresh()
                _ = self?.panel.setWallpaper(.toggle)
            },
            edge: .left
        )
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // The engine replaces its monitors on a later pass of this queue; the panel follows them.
            DispatchQueue.main.async { self?.refresh() }
        }
        refresh()
    }

    public func stop() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        screenObserver = nil
        button.stop()
        panel.stop()
    }

    public func prewarm() {
        panel.prewarm()
    }

    public func reload(context: PluginContext) {
        config = context.config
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
        refresh()
        guard panel.setWallpaper(action) else {
            return .failure("wallpaper: no plugin.wallpaper directory configured")
        }
        return .success()
    }

    private func refresh() {
        let monitors = host.monitors
        panel.refresh(config: config, directory: directory, monitors: monitors)
        button.refresh(
            visible: panel.enabled,
            monitors: monitors,
            innerGap: config.innerGap,
            outerGap: config.outerGap
        )
    }
}

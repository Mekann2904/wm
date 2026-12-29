import AppKit
import Foundation
import WmCore

public final class Feature: WmPlugin {
    private let search = SearchPanelController()
    private var settings: LauncherSettings

    public init(context: PluginContext) {
        settings = LauncherSettings(context.settings)
        _ = context.host.add(optionTap: PluginTapSpec(
            count: 2,
            request: Ipc.Request(command: "launcher:double-tap"),
            isEnabled: { [weak self] in self?.settings.doubleTap.isEnabled ?? false }
        ))
        _ = context.host.add(optionTap: PluginTapSpec(
            count: 3,
            request: Ipc.Request(command: "launcher:triple-tap"),
            isEnabled: { [weak self] in self?.settings.tripleTap.isEnabled ?? false }
        ))
    }

    public static let commands: [PluginCommandSpec] = [
        Feature.make("launcher:toggle", on: Feature.self) { feature, _ in
            feature.search.toggle()
            return .success()
        },
        Feature.make("launcher:double-tap", on: Feature.self) { feature, _ in
            feature.launch(feature.settings.doubleTap)
        },
        Feature.make("launcher:triple-tap", on: Feature.self) { feature, _ in
            feature.launch(feature.settings.tripleTap)
        },
    ]

    public func start() {}
    public func stop() { search.stop() }

    public func reload(context: PluginContext) {
        settings = LauncherSettings(context.settings)
    }

    private func launch(_ tap: LauncherSettings.Tap) -> Ipc.Response {
        guard tap.isEnabled else {
            return .failure("launcher: an empty bundle identifier disables this tap count")
        }
        let arguments = LauncherArguments.resolve(
            tap.argument,
            noMatch: tap.noMatchArgument,
            sockets: LauncherArguments.recentSockets
        )
        guard !arguments.isEmpty else {
            FileHandle.standardError.write(
                Data("[wm] launch action: nothing to launch for \(tap.bundleIdentifier)\n".utf8)
            )
            return .success()
        }
        return launchApp(bundleIdentifier: tap.bundleIdentifier, arguments: arguments)
    }
}

func launchApp(bundleIdentifier: String, arguments: [String]) -> Ipc.Response {
    guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier),
        let executableURL = Bundle(url: appURL)?.executableURL
    else {
        FileHandle.standardError.write(
            Data("[wm] launch action app not found: \(bundleIdentifier)\n".utf8)
        )
        return .failure("launcher: app not found: \(bundleIdentifier)")
    }

    FileHandle.standardError.write(
        Data("[wm] launch action: new window \(bundleIdentifier)\n".utf8)
    )
    let process = Process()
    process.executableURL = executableURL
    process.arguments = arguments
    process.currentDirectoryURL = LauncherArguments.workingDirectory()
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        FileHandle.standardError.write(
            Data("[wm] Option tap launch failed: \(error)\n".utf8)
        )
        return .failure("launcher: launch failed: \(error.localizedDescription)")
    }
    return .success()
}

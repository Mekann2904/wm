import AppKit
import Carbon.HIToolbox
import WmCore

/// The keyboard policy of a stock build: the default chords and the JIS Eisu
/// modal layer. Core only carries the mechanism, so a build without this
/// plugin binds nothing of its own and ordinary macOS shortcuts reach macOS.
public final class Feature: WmPlugin {
    public static let commands: [PluginCommandSpec] = [
        PluginCommandSpec(usage: "input-profile:cmd-w", arguments: .noWords) { _, _ in
            let key = CGKeyCode(kVK_ANSI_W)
            guard let app = NSWorkspace.shared.frontmostApplication,
                let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
                let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false)
            else { return .failure("Could not send Command-W") }
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.postToPid(app.processIdentifier)
            up.postToPid(app.processIdentifier)
            return .success()
        },
        PluginCommandSpec(usage: "input-profile:finder", arguments: .noWords) { _, _ in
            NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
                ? .success() : .failure("Could not open the home folder")
        },
    ]

    public init(context: PluginContext) {
        ProfileChords.register(on: context.host)
        context.host.add(hold: ProfileHold.makeSpec())
    }

    public func start() {}
}

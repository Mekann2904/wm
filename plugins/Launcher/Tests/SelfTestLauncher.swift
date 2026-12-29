@testable import Launcher
import Foundation
import WmCore
import WmSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in
            test.check(LauncherStoreSelfTest.run() == 0, "application search")
            test.check(KeyBindingsSelfTest.run() == 0, "search key bindings")
            test.check(PinModelSelfTest.run() == 0, "pinned applications")
            test.check(ThemeSelfTest.run() == 0, "search panel theme")
        },
        { test in launcherSocketArguments(&test) },
        { test in launcherLaunchRules(&test) },
        { test in launcherSettingsComeThroughTheCursor(&test) },
    ]
}

func launcherSocketArguments(_ test: inout SelfTest) {
    let root = launcherFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    launcherWriteSocket(root, "mykitty-100", at: Date(timeIntervalSince1970: 1_600_000_000))
    launcherWriteSocket(root, "mykitty-200", at: Date(timeIntervalSince1970: 1_700_000_000))
    launcherWriteSocket(root, "other-300", at: Date(timeIntervalSince1970: 1_800_000_000))
    let newest = root.appendingPathComponent("mykitty-200").path

    test.check(
        LauncherArguments.resolve(
            "@ --to unix:\(root.path)/mykitty-* launch --type=os-window --cwd=current",
            noMatch: "--single-instance",
            sockets: LauncherArguments.recentSockets
        ) == ["@", "--to", "unix:\(newest)", "launch", "--type=os-window", "--cwd=current"],
        "a `unix:` word takes the newest matching socket: mykitty-200 is newer than mykitty-100"
    )
    test.check(
        LauncherArguments.resolve(
            "--to unix:\(root.path)/absent-*",
            noMatch: "--single-instance",
            sockets: LauncherArguments.recentSockets
        ) == ["--single-instance"],
        "without a match the argument is the no-match argument: absent-* matches no socket, so the whole list is the fallback"
    )
    test.check(
        LauncherArguments.resolve(
            "--to unix:\(root.path)/absent-*",
            noMatch: "",
            sockets: LauncherArguments.recentSockets
        ).isEmpty,
        "an empty no-match argument launches nothing: the resolved list is empty"
    )
    test.check(
        LauncherArguments.resolve(
            "--new-window --wait",
            noMatch: "--single-instance",
            sockets: LauncherArguments.recentSockets
        ) == ["--new-window", "--wait"],
        "a word without `unix:` stays as written"
    )
    test.check(
        LauncherArguments.resolve(
            "--to unix:\(root.path)/mykitty-100 --new-window-on unix:\(root.path)/mykitty-*",
            noMatch: "",
            sockets: LauncherArguments.recentSockets
        ) == [
            "--to", "unix:\(root.appendingPathComponent("mykitty-100").path)",
            "--new-window-on", "unix:\(newest)",
        ],
        "two `unix:` words are both resolved"
    )
    test.check(
        LauncherArguments.resolve(
            "unix:\(root.path)/mykitty-100 unix:\(root.path)/other-*",
            noMatch: "",
            sockets: LauncherArguments.recentSockets
        ) == [
            "unix:\(root.appendingPathComponent("mykitty-100").path)",
            "unix:\(root.appendingPathComponent("other-300").path)",
        ],
        "an exact name without `*` matches only that name: mykitty-100, never mykitty-200"
    )
    test.check(
        LauncherArguments.workingDirectory("/Users/test").path == "/Users/test",
        "Option app launch fallback uses HOME instead of launchd cwd=/"
    )
}

func launcherLaunchRules(_ test: inout SelfTest) {
    let missing = launcherResponse {
        launchApp(bundleIdentifier: "net.mac-overflow.self-test.no-such-app", arguments: ["--new-window"])
    }
    test.check(
        !missing.response.ok
            && missing.response.error == "launcher: app not found: net.mac-overflow.self-test.no-such-app",
        "a bundle identifier no application has answers the not-found failure"
    )
    test.check(
        missing.lines == [
            "[wm] launch action app not found: net.mac-overflow.self-test.no-such-app"
        ],
        "that failure writes the not-found line once"
    )
    test.check(
        Feature.commands.map(\.name) == ["launcher:toggle", "launcher:double-tap", "launcher:triple-tap"],
        "the dispatcher exposes search and both tap actions"
    )
}

func launcherSettingsComeThroughTheCursor(_ test: inout SelfTest) {
    let absent = PluginSettings.fixture([:], plugin: "launcher")
    let defaults = LauncherSettings(absent)
    test.check(
        defaults.doubleTap == LauncherSettings.Tap() && defaults.tripleTap == LauncherSettings.Tap()
            && absent.report.isEmpty,
        "with no [plugin.launcher] section every key of the launcher is its default and no key is reported"
    )
    test.check(
        !defaults.doubleTap.isEnabled && !defaults.tripleTap.isEnabled && absent.issues.isEmpty,
        "an empty bundle identifier disables its tap count and is not an issue"
    )

    let written = PluginSettings.fixture(
        [
            "double-tap-bundle-identifier": "\"net.kovidgoyal.kitty\"",
            "double-tap-argument": "\"@ --to unix:/tmp/mykitty-* launch --type=os-window --cwd=current\"",
            "double-tap-no-match-argument": "\"--single-instance\"",
            "triple-tap-bundle-identifier": "\"com.vivaldi.Vivaldi\"",
            "triple-tap-argument": "\"--new-window\"",
            "triple-tap-no-match-argument": "\"\"",
        ],
        plugin: "launcher"
    )
    let settings = LauncherSettings(written)
    test.check(
        settings.doubleTap == LauncherSettings.Tap(
            bundleIdentifier: "net.kovidgoyal.kitty",
            argument: "@ --to unix:/tmp/mykitty-* launch --type=os-window --cwd=current",
            noMatchArgument: "--single-instance"
        )
            && settings.tripleTap == LauncherSettings.Tap(
                bundleIdentifier: "com.vivaldi.Vivaldi",
                argument: "--new-window",
                noMatchArgument: ""
            ),
        "the six keys round-trip through PluginSettings.fixture"
    )
    test.check(
        written.unread.isEmpty && written.report.isEmpty,
        "the six keys of [plugin.launcher] are all read"
    )

    let unknown = PluginSettings.fixture(["colour": "\"red\""], plugin: "launcher")
    unknown.line = { ["colour": 4][$0] ?? 0 }
    _ = LauncherSettings(unknown)
    test.check(
        unknown.report.map(\.description) == ["line 4, [plugin.launcher]: key `colour` was not read"],
        "an unknown key of [plugin.launcher] is reported as not read"
    )
}

private func launcherFixtureDirectory() -> URL {
    let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("launcher-self-test-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    guard let resolved = realpath(base.path, nil) else { return base }
    defer { free(resolved) }
    return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
}

private func launcherWriteSocket(_ root: URL, _ name: String, at date: Date) {
    let path = root.appendingPathComponent(name).path
    FileManager.default.createFile(atPath: path, contents: Data())
    try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
}

private func launcherResponse(_ body: () -> Ipc.Response) -> (response: Ipc.Response, lines: [String]) {
    let path = NSTemporaryDirectory() + "launcher-self-test-stderr-\(UUID().uuidString).log"
    let descriptor = open(path, O_CREAT | O_WRONLY | O_TRUNC, 0o600)
    let saved = dup(STDERR_FILENO)
    dup2(descriptor, STDERR_FILENO)
    let response = body()
    dup2(saved, STDERR_FILENO)
    close(saved)
    close(descriptor)
    defer { try? FileManager.default.removeItem(atPath: path) }
    let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    return (response, text.split(separator: "\n").map(String.init))
}

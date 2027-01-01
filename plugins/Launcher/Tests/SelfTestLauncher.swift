@testable import Launcher
import AppKit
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
        { test in launcherMemoryBounds(&test) },
    ]
}

func launcherSocketArguments(_ test: inout SelfTest) {
    let root = launcherFixtureDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    launcherWriteSocket(root, "mykitty-100", at: Date(timeIntervalSince1970: 1_600_000_000))
    launcherWriteSocket(root, "mykitty-200", at: Date(timeIntervalSince1970: 1_700_000_000))
    launcherWriteSocket(root, "mykitty-400", at: Date(timeIntervalSince1970: 1_500_000_000))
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

    for prefix in ["double-tap", "triple-tap"] {
        for (identifier, argument) in [("com.example", "  "), (" com.example ", "--new")] {
            let invalid = PluginSettings.fixture([
                "\(prefix)-bundle-identifier": "\"\(identifier)\"",
                "\(prefix)-argument": "\"\(argument)\"",
            ], plugin: "launcher")
            let parsed = LauncherSettings(invalid)
            test.check(invalid.report.count == 1 && !parsed.doubleTap.isEnabled && !parsed.tripleTap.isEnabled,
                       "invalid \(prefix) identifier or empty argument is diagnosed and disabled")
        }
    }

    let unknown = PluginSettings.fixture(["colour": "\"red\""], plugin: "launcher")
    unknown.line = { ["colour": 4][$0] ?? 0 }
    _ = LauncherSettings(unknown)
    test.check(
        unknown.report.map(\.description) == ["line 4, [plugin.launcher]: key `colour` was not read"],
        "an unknown key of [plugin.launcher] is reported as not read"
    )
}

func launcherMemoryBounds(_ test: inout SelfTest) {
    let controller = SearchPanelController()
    let item = NSMenuItem()
    var performed = false
    item.representedObject = { performed = true }
    controller.stop()
    controller.menuAction(item)
    test.check(!performed, "a menu action delivered after launcher shutdown is ignored")

    let top = SearchPanelController.visibleRowRange(
        contentOffsetY: 0,
        viewportHeight: CGFloat(maxVisibleRows) * rowHeight,
        rowHeight: rowHeight,
        totalCount: 150
    )
    test.check(
        top == 0..<(maxVisibleRows + 2),
        "virtualized row range at top only materializes visible rows plus overscan (got \(top))"
    )
    let middle = SearchPanelController.visibleRowRange(
        contentOffsetY: 50 * rowHeight,
        viewportHeight: CGFloat(maxVisibleRows) * rowHeight,
        rowHeight: rowHeight,
        totalCount: 150
    )
    test.check(
        middle == 48..<(50 + maxVisibleRows + 2),
        "virtualized row range in middle slides with scroll offset (got \(middle))"
    )
    let empty = SearchPanelController.visibleRowRange(
        contentOffsetY: 0,
        viewportHeight: CGFloat(maxVisibleRows) * rowHeight,
        rowHeight: rowHeight,
        totalCount: 0
    )
    test.check(empty.isEmpty, "virtualized row range for empty list is empty")

    let multiRep = NSImage(size: NSSize(width: 512, height: 512))
    for side in [32, 128, 512] {
        if let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) {
            multiRep.addRepresentation(rep)
        }
    }
    let rasterized = IconLoader.rasterize(multiRep, pointSize: iconSize)
    let expectedSide = Int((iconSize * 2).rounded())
    let cg = rasterized.cgImage(forProposedRect: nil, context: nil, hints: nil)
    test.check(
        rasterized.representations.count == 1
            && rasterized.size == NSSize(width: iconSize, height: iconSize)
            && cg?.width == expectedSide && cg?.height == expectedSide,
        "rasterized launcher icon collapses multi-resolution reps into one 2x bitmap (\(rasterized.representations.count) reps, \(cg?.width ?? 0)x\(cg?.height ?? 0))"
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

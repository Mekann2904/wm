import ApplicationServices
import Foundation
import OverflowKit
import OverflowSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in capsOverlayLadderRules(&test) },
        { test in capsOverlayLiftReleaseRules(&test) },
        { test in capsOverlayZenOwnershipRule(&test) },
        { test in capsOverlaySummonEndsASolitaryPin(&test) },
        { test in capsOverlayPrefersTheKeyWindow(&test) },
        { test in capsSettingsComeThroughTheCursor(&test) },
    ]
}

func capsSettingsComeThroughTheCursor(_ test: inout SelfTest) {
    let absent = CapsOverlaySettings(PluginSettings.fixture([:], plugin: "caps-overlay"))
    test.check(
        absent.enabled && absent.bundleIdentifier == "com.vivaldi.Vivaldi" && absent.launchArgument == "--new-window",
        "with no [plugin.caps-overlay] section every key of the caps overlay is its default"
    )
    let written = CapsOverlaySettings(PluginSettings.fixture(
        ["enabled": "false", "bundle-identifier": "\"net.kovidgoyal.kitty\"", "launch-argument": "\"--app=panel\""],
        plugin: "caps-overlay"
    ))
    test.check(
        !written.enabled && written.bundleIdentifier == "net.kovidgoyal.kitty" && written.launchArgument == "--app=panel",
        "[plugin.caps-overlay] round-trips enabled, bundle-identifier and launch-argument"
    )
    let cursor = PluginSettings.fixture(
        ["enabled": "yes", "bundle-identifier": "\"\"", "colour": "\"red\""], plugin: "caps-overlay"
    )
    cursor.line = { ["enabled": 2, "bundle-identifier": 3, "colour": 4][$0] ?? 0 }
    let broken = CapsOverlaySettings(cursor)
    test.check(
        broken.enabled && broken.bundleIdentifier == "com.vivaldi.Vivaldi",
        "the boolean vocabulary is true/false only and an empty bundle identifier is refused: both keep their defaults"
    )
    test.check(
        cursor.report.map(\.description) == [
            "line 2, [plugin.caps-overlay]: invalid value `yes` for `enabled`; the key keeps its default",
            "line 3, [plugin.caps-overlay]: `bundle-identifier` is empty; the key keeps its default",
            "line 4, [plugin.caps-overlay]: key `colour` was not read",
        ],
        "each bad key is one issue at its line, and a key the plugin never reads is reported"
    )
}

func capsOverlayLadderRules(_ test: inout SelfTest) {
    test.check(
        !CapsOverlayRules.captureNeeded(heldWindow: true, frameReadable: true),
        "a live owned window needs no capture"
    )
    let readable = CapsOverlayRules.ownedWindowLadder(
        frameReadable: true, heldID: 7, ownedID: 7, misses: 2
    )
    test.check(
        readable.misses == 0 && !readable.release,
        "a readable frame clears the owned window's miss count"
    )

    test.check(
        CapsOverlayRules.captureNeeded(heldWindow: true, frameReadable: false),
        "a held owned window whose frame no longer reads goes back to the capture"
    )
    let relisted = CapsOverlayRules.ownedWindowLadder(
        frameReadable: false, heldID: 7, ownedID: 7, misses: 2
    )
    test.check(
        relisted.misses == 0 && !relisted.release,
        "a capture that lists the owned window again clears the miss count"
    )

    func closedPass(misses: Int) -> (misses: Int, release: Bool) {
        let capture = CapsOverlayRules.captureNeeded(heldWindow: true, frameReadable: false)
        let heldID: WindowId? = capture ? nil : 7
        return CapsOverlayRules.ownedWindowLadder(
            frameReadable: false, heldID: heldID, ownedID: 7, misses: misses
        )
    }
    let first = closedPass(misses: 0)
    test.check(first.misses == 1 && !first.release, "a closed owned window's first pass counts one miss")
    let second = closedPass(misses: first.misses)
    test.check(second.misses == 2 && !second.release, "a second pass counts two misses and keeps the overlay")
    let third = closedPass(misses: second.misses)
    test.check(
        third.release && third.misses == 0,
        "the third consecutive miss of a closed owned window hides the overlay and releases it"
    )

    let newcomer = CapsOverlayRules.ownedWindowLadder(
        frameReadable: false, heldID: 9, ownedID: 7, misses: 2
    )
    test.check(
        newcomer.misses == 0 && !newcomer.release,
        "a capture that settles on another window clears the miss count"
    )
}

func capsOverlayLiftReleaseRules(_ test: inout SelfTest) {
    let now = CFAbsoluteTimeGetCurrent()
    let fresh = now + 2.5
    test.check(
        CapsOverlayRules.liftWhileFresh(
            shown: true, liftAssertUntil: fresh, now: now,
            releasedThisSummon: false, overlayWindowIsFront: false
        ),
        "a fresh summon that sits behind a sibling lifts again"
    )
    test.check(
        !CapsOverlayRules.liftWhileFresh(
            shown: true, liftAssertUntil: fresh, now: now,
            releasedThisSummon: false, overlayWindowIsFront: true
        ),
        "the app's own key window needs no lift"
    )
    test.check(
        !CapsOverlayRules.liftWhileFresh(
            shown: true, liftAssertUntil: now - 1, now: now,
            releasedThisSummon: false, overlayWindowIsFront: false
        ),
        "the tick stops lifting once the assert window expired"
    )
    test.check(
        !CapsOverlayRules.liftWhileFresh(
            shown: true, liftAssertUntil: fresh, now: now,
            releasedThisSummon: true, overlayWindowIsFront: false
        ),
        "a mouse-down inside the assert window keeps the focus"
    )
}

func capsOverlayZenOwnershipRule(_ test: inout SelfTest) {
    let monitor = FakePluginHost.fixtureMonitor
    let area = CapsOverlayRules.overlayArea(of: monitor, outerGap: 10)
    test.check(
        area == Box(x: 10, y: 10, width: 980, height: 780),
        "the overlay centers in the work area less the outer gap"
    )
    test.check(
        CapsOverlayRules.overlayArea(of: monitor, outerGap: -1) == monitor.workArea,
        "a negative outer gap insets nothing"
    )
}

/// A solitary pin of the host's active workspace: what the summon path asks the host.
private final class SummonsPins: LayoutOverride {
    let precedence = 1
    var pin: LayoutPin?
    weak var workspace: Workspace?
    func pin(in workspace: Workspace, monitor: MonitorInfo) -> LayoutPin? {
        self.workspace == nil || self.workspace === workspace ? pin : nil
    }
    func frame(for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo, area: Box) -> Box { area }
    func setFill(_ action: FillAction, for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) {}
    func release(_ pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) { self.pin = nil }
}

func capsOverlaySummonEndsASolitaryPin(_ test: inout SelfTest) {
    let host = FakePluginHost()
    let monitor = FakePluginHost.fixtureMonitor
    host.monitors = [monitor]
    host.workspacesByMonitor = [monitor.id: [Workspace(id: 1), Workspace(id: 2)]]
    let pins = SummonsPins()
    host.add(layoutOverride: pins)
    pins.pin = LayoutPin(window: 9, solitary: true, releasedByPan: true)
    test.check(
        host.activeWorkspaceIndex(for: monitor.id).flatMap { host.layoutPin(monitor: monitor.id, workspaceIndex: $0) }?.solitary == true,
        "a solitary pin on the active workspace owns the summon monitor"
    )
    test.check(host.releaseSolitaryLayoutPins(), "the summon path ends the solitary pin through the host")
    test.check(pins.pin == nil && !host.releaseSolitaryLayoutPins(), "the second release reports nothing ended")
    pins.pin = LayoutPin(window: 9, solitary: true, releasedByPan: true)
    pins.workspace = host.workspaces(for: monitor.id)[1]
    test.check(
        host.layoutPin(monitor: monitor.id, workspaceIndex: host.activeWorkspaceIndex(for: monitor.id) ?? 0) == nil,
        "a solitary pin on an inactive workspace does not own the summon monitor"
    )
}

func capsOverlayPrefersTheKeyWindow(_ test: inout SelfTest) {
    let large = AXUIElementCreateApplication(994_013)
    let key = AXUIElementCreateApplication(994_014)
    let candidates = [
        CapsOverlayRules.SummonCandidate(
            element: large,
            id: WindowId(13),
            frame: Box(x: 0, y: 0, width: 1200, height: 800)
        ),
        CapsOverlayRules.SummonCandidate(
            element: key,
            id: WindowId(14),
            frame: Box(x: 0, y: 0, width: 800, height: 600)
        ),
    ]

    let target = CapsOverlayRules.keyWindowTarget(
        candidates: candidates,
        mainID: WindowId(14)
    )
    test.check(
        target?.id == WindowId(14) && target?.frame.width == 800,
        "the summon targets the key window, not the larger sibling"
    )

    let fallback = CapsOverlayRules.keyWindowTarget(
        candidates: candidates,
        mainID: WindowId(15)
    )
    test.check(
        fallback?.id == WindowId(13) && fallback?.frame.width == 1200,
        "a key-window id outside the candidates keeps the largest fallback"
    )

    let unread = CapsOverlayRules.keyWindowTarget(
        candidates: candidates,
        mainID: nil
    )
    test.check(
        unread?.id == WindowId(13) && unread?.frame.width == 1200,
        "an unreadable key window keeps the largest fallback"
    )
}

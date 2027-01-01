@testable import Zen
import Foundation
import WmCore
import WmSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in zenCommandRules(&test) },
        { test in zenSettingsRules(&test) },
        { test in zenStateRules(&test) },
        { test in zenUnvisitedSpaceRules(&test) },
        { test in zenDeadAddressRules(&test) },
        { test in zenReplacesRestoredRules(&test) },
    ]
}

private struct ZenFixture {
    let host: FakePluginHost
    let feature: Feature
    let monitor: MonitorInfo
    let workspaces: [Workspace]
    let directory: URL

    init(_ test: inout SelfTest, settings: [String: String] = [:], outerGap: Double = 10) {
        var config = Config()
        config.outerGap = outerGap
        let monitor = MonitorInfo(
            id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800), frame: Box(x: 0, y: 0, width: 1000, height: 800),
            uuid: "1A2B3C4D-5E6F-7000-8000-000000000001"
        )
        let host = FakePluginHost()
        host.monitors = [monitor]
        let first = fixtureWorkspace(id: 1, state: WorkspaceState(columns: [[1, 2], [3]], focused: 1))
        let second = fixtureWorkspace(id: 2, state: WorkspaceState(columns: [[4, 5]], focused: 4))
        host.workspacesByMonitor = [monitor.id: [first, second]]
        host.assignments = [1: (monitor.id, 0), 2: (monitor.id, 0), 3: (monitor.id, 0), 4: (monitor.id, 1), 5: (monitor.id, 1)]
        host.spaceIDs = [monitor.id: 5]
        host.focusedWindowID = 1
        let directory = URL(fileURLWithPath: NSTemporaryDirectory() + "mac-overflow-zen-\(UUID().uuidString)", isDirectory: true)
        let feature = Feature(context: PluginContext(
            config: config, host: host, settings: PluginSettings.fixture(settings, plugin: "zen"), stateDirectory: directory
        ))
        test.check(host.layoutOverrides.count == 1, "the plugin registers one layout override")
        test.check(host.layoutOverrides.first?.precedence == 1, "zen outranks a maximize's pin")
        self.host = host
        self.feature = feature
        self.monitor = monitor
        workspaces = [first, second]
        self.directory = directory
    }
}

/// A maximize-like provider of lower precedence.
private final class LowerPins: LayoutOverride {
    let precedence = 0
    var pin: LayoutPin?
    func pin(in workspace: Workspace, monitor: MonitorInfo) -> LayoutPin? { pin }
    func frame(for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo, area: Box) -> Box { area }
    func setFill(_ action: FillAction, for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) {}
    func release(_ pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) { self.pin = nil }
}

func zenCommandRules(_ test: inout SelfTest) {
    let installed = commandParser(accepting: ["zen"])
    test.check(commandParser(accepting: [])(["zen"]) == nil, "zen is no longer a core command")
    test.check(installed(["zen"]) == Ipc.Request(command: "zen", args: []),
               "zen parses like a plugin command once installed, keeping its arguments raw")
    test.check(installed(["zen", "swap", "5"]) == Ipc.Request(command: "zen", args: ["swap", "5"]),
               "zen swap keeps its window id")
    test.check(Feature.commands.map(\.name) == ["zen"], "zen is the plugin's one command, under its moved core name")

    let made = ZenFixture(&test)
    let host = made.host, feature = made.feature, monitor = made.monitor, workspaces = made.workspaces
    defer { try? FileManager.default.removeItem(at: made.directory) }
    let lower = LowerPins()
    host.layoutOverrides.insert(lower, at: 0)
    lower.pin = LayoutPin(window: 2, solitary: false, releasedByPan: false)

    let bogus = feature.zen(["bogus"])
    test.check(!bogus.ok && bogus.error == "zen: expected toggle|on|off|swap <id>, got `bogus`", "an unknown action fails with the core's message")
    test.check(host.relayouts.isEmpty, "a failed action changes nothing")

    test.check(feature.zen(["on"]).ok, "zen on succeeds")
    test.check(host.layoutPin(monitor: monitor.id, workspaceIndex: 0) == LayoutPin(window: 1, solitary: true, releasedByPan: true),
               "zen on centers the focused window through the override port")
    test.check(lower.pin == nil && host.displaced.count == 1 && host.displaced[0].monitor == monitor.id && host.displaced[0].index == 0,
               "zen entry displaces a lower-precedence pin in the workspace")
    test.check(host.dismissedRegions == [monitor.id] && host.relayouts == [monitor.id], "entering zen closes the dock before the relayout")
    test.check(host.fills.isEmpty, "entering zen asks no fill")

    test.check(feature.zen(["on"]).ok && host.relayouts == [monitor.id] && host.dismissedRegions == [monitor.id],
               "zen on over the same target relayouts nothing and dismisses nothing")

    test.check(feature.zen(["toggle"]).ok, "toggle over zen succeeds")
    test.check(host.layoutPin(monitor: monitor.id, workspaceIndex: 0) == nil && host.relayouts == [monitor.id, monitor.id],
               "toggle ends the solitary pin and relayouts")
    test.check(feature.zen(["toggle"]).ok && host.layoutPin(monitor: monitor.id, workspaceIndex: 0)?.solitary == true,
               "toggle without zen starts it")

    host.setLayoutPinFill(.on, monitor: monitor.id, workspaceIndex: 0)
    test.check(host.fills.map(\.action) == [.on] && host.relayouts.count == 4,
               "a fill reaches the zen provider and relayouts the monitor")
    host.setLayoutPinFill(.on, monitor: monitor.id, workspaceIndex: 0)
    test.check(host.relayouts.count == 4, "a repeated identical fill relayouts nothing")

    let noID = feature.zen(["swap"])
    test.check(!noID.ok && noID.error == "zen swap: expected a window id (`status` lists them)", "swap without an id fails")
    test.check(!feature.zen(["swap", "7"]).ok, "swap of an unassigned window fails")
    test.check(!feature.zen(["swap", "4"]).ok && host.layoutPin(monitor: monitor.id, workspaceIndex: 0)?.window == 1,
               "swap of a window on a workspace without zen fails and changes nothing")
    test.check(feature.zen(["swap", "2"]).ok, "swap of a window of the zen workspace succeeds")
    test.check(host.layoutPin(monitor: monitor.id, workspaceIndex: 0)?.window == 2 && host.focusRequests == [2]
               && host.fills.map(\.action) == [.on, .on] && host.relayouts.count == 5,
               "swap makes the window the target, unfilled, focused and relayouted")
    test.check(feature.zen(["swap", "2"]).ok && host.relayouts.count == 5, "swapping the target to itself relayouts nothing")

    // zen off ends the target wherever it is.
    host.focusedWindowID = 4
    test.check(feature.zen(["off"]).ok, "zen off from another workspace succeeds")
    test.check(host.layoutPin(monitor: monitor.id, workspaceIndex: 0) == nil && host.solitaryReleases.count == 1,
               "zen off with no target on the focused workspace ends it anywhere")
    test.check(host.relayouts.count == 5, "the fake records the anywhere relayout on its own; the plugin relayouts nothing")
    let nowhere = feature.zen(["off"])
    test.check(!nowhere.ok && nowhere.error == "zen: no zen target is centered to end", "zen off with no target anywhere fails")
    host.focusedWindowID = nil
    let unfocused = feature.zen(["on"])
    test.check(!unfocused.ok && unfocused.error == "zen: no tiled window is focused to pin", "zen on without a focused window fails")
    test.check(feature.zen(["off"]).ok == false, "zen off without a focused window falls back to the anywhere release")

    // toggle without a focused window uses the focused monitor's active workspace.
    host.activeIndices = [monitor.id: 1]
    feature.toggle()
    test.check(host.layoutPin(monitor: monitor.id, workspaceIndex: 1) == nil, "toggle without focus and without zen starts nothing")
    _ = workspaces
}

func zenSettingsRules(_ test: inout SelfTest) {
    func settings(_ raw: String) -> (ZenSettings, [String]) {
        let cursor = PluginSettings.fixture(["width-fraction": raw], plugin: "zen")
        return (ZenSettings(cursor), cursor.issues.map(\.message))
    }
    test.check(settings("0.5").0.widthFraction == 0.5 && settings("0.5").1.isEmpty, "a fraction in (0, 1] is kept")
    test.check(settings("1").0.widthFraction == 1, "1 is kept")
    test.check(settings("0").0.widthFraction == ZenSettings.defaultWidthFraction
               && settings("0").1.count == 1 && settings("0").1[0].contains("= 0 is outside (0, 1]; the key keeps its default"),
               "0 keeps the default with the core's message")
    test.check(settings("1.5").0.widthFraction == ZenSettings.defaultWidthFraction && settings("1.5").1.count == 1,
               "above 1 keeps the default")
    test.check(settings("1e19").0.widthFraction == ZenSettings.defaultWidthFraction
               && settings("1e19").1.count == 1 && settings("1e19").1[0].contains("= 1e+19 is outside (0, 1]"),
               "a fraction too large for an integer keeps the default and reports the value as written")
    test.check(settings("-1e300").0.widthFraction == ZenSettings.defaultWidthFraction && settings("-1e300").1.count == 1,
               "a huge negative fraction keeps the default")
    test.check(settings("wide").0.widthFraction == ZenSettings.defaultWidthFraction && settings("wide").1.count == 1,
               "a non-number is rejected by the cursor and keeps the default")
    let (defaults, issues) = { let cursor = PluginSettings.fixture([:], plugin: "zen"); return (ZenSettings(cursor), cursor.issues) }()
    test.check(defaults.widthFraction == ZenSettings.defaultWidthFraction && issues.isEmpty, "no key gives the default 0.6")

    let area = Box(x: 10, y: 10, width: 980, height: 780)
    let box = ZenRules.targetBox(area: area, widthFraction: 0.6)
    test.check(box == Box(x: 206, y: 10, width: 588, height: 780), "the target box is the fraction of the area, centered, whole pixels")
    test.check(ZenRules.targetBox(area: Box(x: 0, y: 0, width: 2, height: 2), widthFraction: 0.1) == Box(x: 1, y: 0, width: 1, height: 2),
               "degenerate fractions stay a box")
    test.check(ZenRules.targetBox(area: area, widthFraction: 1) == area, "fraction 1 fills the area")
    let monitor = FakePluginHost.fixtureMonitor
    test.check(ZenRules.area(of: monitor, outerGap: 10) == area && ZenRules.area(of: monitor, outerGap: -1) == monitor.workArea,
               "the area is the work area less a non-negative outer gap")
}

func zenStateRules(_ test: inout SelfTest) {
    let made = ZenFixture(&test)
    let monitor = made.monitor, workspaces = made.workspaces
    defer { try? FileManager.default.removeItem(at: made.directory) }
    let pins = made.feature.pins
    test.check(feature(made).zen(["on"]).ok, "zen on succeeds")
    let file = made.directory.appendingPathComponent("state.json")
    let written = try? String(contentsOf: file, encoding: .utf8)
    test.check(written?.contains("\"display\" : \"1A2B3C4D-5E6F-7000-8000-000000000001\"") == true && written?.contains("\"space\" : 5") == true
               && written?.contains("\"workspace\" : 1") == true && written?.contains("\"window\" : 1") == true && written?.contains("\"fills\" : false") == true,
               "the state file records display, Space, workspace, window and fill")
    test.check(pins.frame(for: pins.pin(in: workspaces[0], monitor: monitor)!, in: workspaces[0], monitor: monitor, area: Box())
               == Box(x: 206, y: 10, width: 588, height: 780),
               "the frame centers in the work area less the outer gap, ignoring the area the engine passes")
    pins.setFill(.on, for: pins.pin(in: workspaces[0], monitor: monitor)!, in: workspaces[0], monitor: monitor)
    test.check(pins.frame(for: pins.pin(in: workspaces[0], monitor: monitor)!, in: workspaces[0], monitor: monitor, area: Box())
               == Box(x: 10, y: 10, width: 980, height: 780), "a filled target takes the whole area")
    let relayoutsBefore = made.host.relayouts.count
    test.check(pins.selected(1, pin: pins.pin(in: workspaces[0], monitor: monitor)!, in: workspaces[0], monitor: monitor)
               && pins.frame(for: pins.pin(in: workspaces[0], monitor: monitor)!, in: workspaces[0], monitor: monitor, area: Box())
                   == Box(x: 10, y: 10, width: 980, height: 780)
               && made.host.relayouts.count == relayoutsBefore,
               "selecting the filled target again keeps it filled and relayouts nothing")

    let fresh = FakePluginHost()
    fresh.monitors = [monitor]
    let again = Workspace(id: 1)
    fresh.workspacesByMonitor = [monitor.id: [again]]
    fresh.spaceIDs = [monitor.id: 5]
    let restored = ZenPins(state: PluginState(directory: made.directory), host: fresh, outerGap: 10, widthFraction: 0.6)
    test.check(restored.pin(in: again, monitor: monitor) == LayoutPin(window: 1, solitary: true, releasedByPan: true),
               "a restarted plugin reads its target back for the same key")
    test.check(restored.frame(for: restored.pin(in: again, monitor: monitor)!, in: again, monitor: monitor, area: Box())
               == Box(x: 10, y: 10, width: 980, height: 780), "and its fill")
    fresh.spaceIDs = [monitor.id: 6]
    test.check(restored.pin(in: Workspace(id: 1), monitor: monitor) == nil, "another native Space has no target")
    fresh.spaceIDs = [monitor.id: 5]

    test.check(restored.selected(WindowId(2), pin: restored.pin(in: again, monitor: monitor)!, in: again, monitor: monitor),
               "a selection into the pin succeeds")
    test.check(restored.pin(in: again, monitor: monitor)?.window == 2
               && restored.frame(for: restored.pin(in: again, monitor: monitor)!, in: again, monitor: monitor, area: Box()).width == 588,
               "the selection becomes the target and the fill resets")
    test.check(!restored.selected(WindowId(3), pin: LayoutPin(window: 3, solitary: true, releasedByPan: true), in: Workspace(id: 9), monitor: monitor),
               "a selection into a workspace without zen is not handled")

    let other = Workspace(id: 2)
    test.check(restored.followsSelection(WindowId(4), into: other, monitor: monitor) && restored.pin(in: other, monitor: monitor)?.window == 4,
               "zen follows a selection into a workspace without it")
    test.check(fresh.dismissedRegions == [monitor.id], "following closes the dock")
    test.check(restored.end(in: again, monitor: monitor) && restored.pin(in: again, monitor: monitor) == nil, "end removes the target")
    test.check(!restored.end(in: again, monitor: monitor), "ending a workspace without zen reports nothing ended")
    test.check(restored.records.map(\.workspace) == [2], "the state file reflects what remains")
    restored.release(restored.pin(in: other, monitor: monitor)!, in: other, monitor: monitor)
    test.check(restored.records.isEmpty, "an engine release drops the record")
}

func zenUnvisitedSpaceRules(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800), frame: Box(x: 0, y: 0, width: 1000, height: 800),
        uuid: "1A2B3C4D-5E6F-7000-8000-000000000002"
    )
    let directory = URL(fileURLWithPath: NSTemporaryDirectory() + "mac-overflow-zen-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let host = FakePluginHost()
    host.monitors = [monitor]
    func launch() -> ZenPins {
        ZenPins(state: PluginState(directory: directory), host: host, outerGap: 10, widthFraction: 0.6)
    }
    let yesterday = launch()
    let firstSpace = Workspace(id: 1), secondSpace = Workspace(id: 2)
    host.spaceIDs = [monitor.id: 5]
    _ = yesterday.start(WindowId(1), in: firstSpace, monitor: monitor)
    host.spaceIDs = [monitor.id: 6]
    _ = yesterday.start(WindowId(2), in: secondSpace, monitor: monitor)
    test.check(yesterday.records.map(\.workspace) == [1, 2], "two Spaces each save a target (\(yesterday.records.map(\.workspace)))")

    let today = launch()
    host.spaceIDs = [monitor.id: 5]
    let shown = Workspace(id: 1)
    test.check(today.pin(in: shown, monitor: monitor)?.window == 1, "the Space shown at launch reads its target back")
    test.check(today.end(in: shown, monitor: monitor), "an operation on the shown Space persists")
    let written = (try? String(contentsOf: directory.appendingPathComponent("state.json"), encoding: .utf8)) ?? ""
    test.check(written.contains("\"workspace\" : 2") && written.contains("\"window\" : 2"),
               "the target of a Space not visited since launch stays in the file (\(written))")
    host.spaceIDs = [monitor.id: 6]
    let later = Workspace(id: 2)
    test.check(today.pin(in: later, monitor: monitor)?.window == 2,
               "the target of a Space first visited after that operation still resolves")
}

private func feature(_ made: ZenFixture) -> Feature { made.feature }

/// A workspace object that took a dead one's address reads its own target back on the first ask.
func zenDeadAddressRules(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800), frame: Box(x: 0, y: 0, width: 1000, height: 800),
        uuid: "1A2B3C4D-5E6F-7000-8000-000000000003"
    )
    let directory = URL(fileURLWithPath: NSTemporaryDirectory() + "mac-overflow-zen-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let host = FakePluginHost()
    host.monitors = [monitor]
    host.spaceIDs = [monitor.id: 5]
    let pins = ZenPins(state: PluginState(directory: directory), host: host, outerGap: 10, widthFraction: 0.6)
    var dead: Workspace? = Workspace(id: 3)
    let address = ObjectIdentifier(dead!)
    _ = pins.start(WindowId(7), in: dead!, monitor: monitor)
    dead = nil
    guard let reborn = workspaceAtReusedAddress(address) else {
        test.check(false, "fixture: a workspace takes the address of the released one")
        return
    }
    let pin = pins.pin(in: reborn, monitor: monitor)
    test.check(pin?.window == 7,
               "a workspace at a dead one's address reads its own target on the first ask (got \(String(describing: pin)))")
}

/// A zen started in a workspace whose restored record was never claimed replaces that record:
/// ending the zen must not bring the old one back at the next launch. (Dec 18: `start` wrote a
/// second record for the workspace and left the restored one, which resurfaced once the new
/// one ended.)
func zenReplacesRestoredRules(_ test: inout SelfTest) {
    let monitor = MonitorInfo(
        id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800), frame: Box(x: 0, y: 0, width: 1000, height: 800),
        uuid: "1A2B3C4D-5E6F-7000-8000-000000000004"
    )
    let directory = URL(fileURLWithPath: NSTemporaryDirectory() + "mac-overflow-zen-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let host = FakePluginHost()
    host.monitors = [monitor]
    host.spaceIDs = [monitor.id: 5]
    func launch() -> ZenPins {
        ZenPins(state: PluginState(directory: directory), host: host, outerGap: 10, widthFraction: 0.6)
    }
    let yesterday = launch()
    let then = Workspace(id: 1)
    _ = yesterday.start(WindowId(1), in: then, monitor: monitor)
    let today = launch()
    let shown = Workspace(id: 1)
    test.check(today.followsSelection(WindowId(4), into: shown, monitor: monitor),
               "fixture: a selection starts a zen in the workspace before any layout asked for its pin")
    test.check(today.end(in: shown, monitor: monitor), "the zen ends")
    test.check(launch().pin(in: Workspace(id: 1), monitor: monitor) == nil,
               "the record restored at launch does not come back once the zen that replaced it ends (records \(today.records))")
}

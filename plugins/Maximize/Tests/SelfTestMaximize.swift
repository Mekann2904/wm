@testable import Maximize
import Foundation
import WmCore
import WmSelfTests

extension Feature: PluginSelfTests {
    public static let selfTests: [SelfTestSuite] = [
        { test in fullscreenCommandRules(&test) },
        { test in maximizeStateRules(&test) },
        { test in unvisitedSpaceRules(&test) },
        { test in unvisitedCarryReplacesTheDestinationRecord(&test) },
        { test in deadAddressRules(&test) },
        { test in carryRules(&test) },
    ]
}

private func fixture(
    _ test: inout SelfTest, columns: [[WindowId]] = [[1, 2], [3]], uuid: String? = nil
) -> (host: FakePluginHost, feature: Feature, directory: URL) {
    let host = FakePluginHost()
    var monitor = FakePluginHost.fixtureMonitor
    if let uuid { monitor = MonitorInfo(id: monitor.id, workArea: monitor.workArea, frame: monitor.frame, uuid: uuid) }
    host.monitors = [monitor]
    let workspace = fixtureWorkspace(id: 1, state: WorkspaceState(columns: columns, focused: columns.first?.first))
    host.workspacesByMonitor = [monitor.id: [workspace]]
    host.assignments = [1: (monitor.id, 0), 2: (monitor.id, 0), 3: (monitor.id, 0)]
    host.focusedWindowID = 1
    let directory = URL(fileURLWithPath: NSTemporaryDirectory() + "mac-overflow-maximize-\(UUID().uuidString)", isDirectory: true)
    let feature = Feature(context: PluginContext(
        config: Config(), host: host, settings: PluginSettings.fixture([:], plugin: "maximize"), stateDirectory: directory
    ))
    test.check(host.layoutOverrides.count == 1, "the plugin registers one layout override")
    return (host, feature, directory)
}

func fullscreenCommandRules(_ test: inout SelfTest) {
    let installed = commandParser(accepting: ["fullscreen"])
    test.check(commandParser(accepting: [])(["fullscreen"]) == nil, "fullscreen is no longer a core command")
    test.check(installed(["fullscreen"]) == Ipc.Request(command: "fullscreen", args: []),
               "fullscreen parses like a plugin command once installed, keeping its arguments raw")
    test.check(installed(["fullscreen", "off"]) == Ipc.Request(command: "fullscreen", args: ["off"]),
               "fullscreen keeps an explicit action")
    test.check(Feature.commands.map(\.name) == ["fullscreen"], "fullscreen is the plugin's one command, under its moved core name")

    var made = fixture(&test)
    let host = made.host, feature = made.feature
    defer { try? FileManager.default.removeItem(at: made.directory) }
    let bad = feature.fullscreen("bogus")
    test.check(!bad.ok && bad.error?.contains("expected toggle|on|off") == true, "an unknown action fails with the core's message")
    test.check(host.relayouts.isEmpty && host.layoutPin(monitor: 1, workspaceIndex: 0) == nil, "a failed action changes nothing")

    test.check(feature.fullscreen("toggle").ok, "toggle succeeds")
    test.check(host.layoutPin(monitor: 1, workspaceIndex: 0) == LayoutPin(window: 1, solitary: false, releasedByPan: false),
               "toggle maximizes the focused window through the override port")
    test.check(host.relayouts == [1] && host.focusRequests == [1], "a maximize relayouts the monitor and refocuses the window")
    test.check(host.alignedInputFocus, "fullscreen aligns the input focus to the pointer first")

    test.check(feature.fullscreen("on").ok && host.relayouts == [1], "on over an existing maximize relayouts nothing")
    host.focusedWindowID = 2
    test.check(feature.fullscreen("toggle").ok, "toggle over a drifted focus succeeds")
    test.check(host.layoutPin(monitor: 1, workspaceIndex: 0)?.window == 2 && host.relayouts == [1, 1] && host.focusRequests == [1, 2],
               "toggle with another window focused replaces the maximize")
    test.check(feature.fullscreen("off").ok, "off succeeds")
    test.check(host.layoutPin(monitor: 1, workspaceIndex: 0) == nil && host.relayouts == [1, 1, 1],
               "off unmaximizes and relayouts")
    test.check(feature.fullscreen("off").ok && host.relayouts == [1, 1, 1], "off with nothing maximized relayouts nothing")

    host.focusedWindowID = nil
    test.check(feature.fullscreen("toggle").ok && host.layoutPin(monitor: 1, workspaceIndex: 0) == nil,
               "no focused window is a no-op success")
}

/// A zen-like provider: a solitary pin of higher precedence.
private final class SolitaryPins: LayoutOverride {
    let precedence = 1
    var pin: LayoutPin?
    var fills: [FillAction] = []
    func pin(in workspace: Workspace, monitor: MonitorInfo) -> LayoutPin? { pin }
    func frame(for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo, area: Box) -> Box { area }
    func setFill(_ action: FillAction, for pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) { fills.append(action) }
    func release(_ pin: LayoutPin, in workspace: Workspace, monitor: MonitorInfo) { self.pin = nil }
}

func maximizeStateRules(_ test: inout SelfTest) {
    // The reserved region comes first, as the core's command ordered it.
    var made = fixture(&test)
    var host = made.host
    let feature = made.feature
    defer { try? FileManager.default.removeItem(at: made.directory) }
    host.reservedRegionMonitor = 1
    test.check(feature.fullscreen("on").ok && host.reservedFills.count == 1 && host.reservedFills[0].action == .on
               && host.reservedFills[0].monitor == 1 && host.relayouts.isEmpty,
               "the focused panel window takes the fill, not the columns")
    host.reservedRegionMonitor = nil

    // A solitary pin of a higher precedence takes the fill.
    let zen = SolitaryPins()
    host.add(layoutOverride: zen)
    zen.pin = LayoutPin(window: 1, solitary: true, releasedByPan: true)
    test.check(feature.fullscreen("toggle").ok && zen.fills == [.toggle] && host.relayouts.isEmpty,
               "fullscreen in a zen workspace toggles the zen maximize through the host")
    test.check(host.layoutPin(monitor: 1, workspaceIndex: 0)?.solitary == true, "the plugin's own pin stays out of the zen workspace")
    zen.pin = nil
    host.fills.removeAll()

    // The state file: keyed by display identity, Space and workspace id; a fresh
    // provider over a fresh workspace object with the same key reads it back.
    let uuid = "1A2B3C4D-5E6F-7000-8000-000000000001"
    made = fixture(&test, uuid: uuid)
    host = made.host
    let pinned = made.feature
    defer { try? FileManager.default.removeItem(at: made.directory) }
    host.spaceIDs = [1: 5]
    test.check(pinned.fullscreen("on").ok, "maximize on a display with a UUID succeeds")
    let file = made.directory.appendingPathComponent("state.json")
    let written = try? String(contentsOf: file, encoding: .utf8)
    test.check(written?.contains("\"display\" : \"\(uuid)\"") == true && written?.contains("\"space\" : 5") == true
               && written?.contains("\"workspace\" : 1") == true && written?.contains("\"window\" : 1") == true,
               "the state file records display, Space, workspace and window")
    let fresh = FakePluginHost()
    var monitor = FakePluginHost.fixtureMonitor
    monitor = MonitorInfo(id: 1, workArea: monitor.workArea, frame: monitor.frame, uuid: uuid.lowercased())
    fresh.monitors = [monitor]
    let workspace = Workspace(id: 1)
    fresh.workspacesByMonitor = [1: [workspace]]
    fresh.spaceIDs = [1: 5]
    let restored = MaximizePins(state: PluginState(directory: made.directory), host: fresh)
    test.check(restored.pin(in: workspace, monitor: monitor)?.window == 1, "a restarted plugin reads its pin back for the same key")
    let other = Workspace(id: 2)
    test.check(restored.pin(in: other, monitor: monitor) == nil, "another workspace id has no pin")
    fresh.spaceIDs = [1: 6]
    let elsewhere = Workspace(id: 1)
    test.check(restored.pin(in: elsewhere, monitor: monitor) == nil, "another native Space has no pin")
    fresh.spaceIDs = [1: 5]

    // The engine's releases and carries reach the state.
    restored.release(LayoutPin(window: 1, solitary: false, releasedByPan: false), in: workspace, monitor: monitor)
    test.check(restored.pin(in: workspace, monitor: monitor) == nil && restored.records.isEmpty,
               "the engine releasing the pin drops it and the state file follows")
    test.check(fresh.relayouts.isEmpty, "an engine-initiated release relayouts nothing: the engine publishes")
    test.check(restored.maximize(3, in: workspace, monitor: monitor) && fresh.relayouts == [1], "maximizing relayouts the monitor")
    test.check(!restored.maximize(3, in: workspace, monitor: monitor) && fresh.relayouts == [1], "maximizing the same window again relayouts nothing")
    let destination = Workspace(id: 7)
    restored.carry(LayoutPin(window: 3, solitary: false, releasedByPan: false), from: workspace, to: destination, monitor: monitor)
    test.check(restored.pin(in: workspace, monitor: monitor) == nil && restored.pin(in: destination, monitor: monitor)?.window == 3
               && restored.records.map(\.workspace) == [7],
               "a carry moves the pin and its record to the destination workspace")
    test.check(restored.unmaximize(in: destination, monitor: monitor) && fresh.relayouts == [1, 1] && restored.records.isEmpty,
               "unmaximize relayouts and clears the state")
}

func unvisitedSpaceRules(_ test: inout SelfTest) {
    let uuid = "1A2B3C4D-5E6F-7000-8000-000000000002"
    let directory = URL(fileURLWithPath: NSTemporaryDirectory() + "mac-overflow-maximize-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var monitor = FakePluginHost.fixtureMonitor
    monitor = MonitorInfo(id: 1, workArea: monitor.workArea, frame: monitor.frame, uuid: uuid.lowercased())
    let host = FakePluginHost()
    host.monitors = [monitor]
    let yesterday = MaximizePins(state: PluginState(directory: directory), host: host)
    let firstSpace = Workspace(id: 1), secondSpace = Workspace(id: 2)
    host.spaceIDs = [1: 5]
    _ = yesterday.maximize(1, in: firstSpace, monitor: monitor)
    host.spaceIDs = [1: 6]
    _ = yesterday.maximize(2, in: secondSpace, monitor: monitor)
    test.check(yesterday.records.map(\.workspace) == [1, 2], "two Spaces each save a pin (\(yesterday.records.map(\.workspace)))")

    let today = MaximizePins(state: PluginState(directory: directory), host: host)
    host.spaceIDs = [1: 5]
    let shown = Workspace(id: 1)
    test.check(today.pin(in: shown, monitor: monitor)?.window == 1, "the Space shown at launch reads its pin back")
    test.check(today.unmaximize(in: shown, monitor: monitor), "an operation on the shown Space persists")
    let written = (try? String(contentsOf: directory.appendingPathComponent("state.json"), encoding: .utf8)) ?? ""
    test.check(written.contains("\"workspace\" : 2") && written.contains("\"window\" : 2"),
               "the pin of a Space not visited since launch stays in the file (\(written))")
    host.spaceIDs = [1: 6]
    let later = Workspace(id: 2)
    test.check(today.pin(in: later, monitor: monitor)?.window == 2,
               "the pin of a Space first visited after that operation still resolves")
}

func unvisitedCarryReplacesTheDestinationRecord(_ test: inout SelfTest) {
    let uuid = "1A2B3C4D-5E6F-7000-8000-000000000003"
    let directory = URL(fileURLWithPath: NSTemporaryDirectory() + "mac-overflow-maximize-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var monitor = FakePluginHost.fixtureMonitor
    monitor = MonitorInfo(id: monitor.id, workArea: monitor.workArea, frame: monitor.frame, uuid: uuid.lowercased())
    let host = FakePluginHost()
    host.monitors = [monitor]
    host.spaceIDs = [monitor.id: 5]
    let yesterday = MaximizePins(state: PluginState(directory: directory), host: host)
    let first = Workspace(id: 1), second = Workspace(id: 2)
    _ = yesterday.maximize(1, in: first, monitor: monitor)
    _ = yesterday.maximize(2, in: second, monitor: monitor)

    let today = MaximizePins(state: PluginState(directory: directory), host: host)
    let shown = Workspace(id: 1)
    test.check(today.pin(in: shown, monitor: monitor)?.window == 1,
               "unvisited carry fixture: the shown workspace promotes its own record")
    let destination = Workspace(id: 2)
    today.carry(LayoutPin(window: 1, solitary: false, releasedByPan: false),
                from: shown, to: destination, monitor: monitor)
    _ = today.unmaximize(in: destination, monitor: monitor)

    let later = MaximizePins(state: PluginState(directory: directory), host: host)
    let surfaced = later.pin(in: Workspace(id: 2), monitor: monitor)
    test.check(surfaced == nil,
               "a carried pin replaces the destination's unvisited record instead of letting it resurface after unmaximize (pin \(String(describing: surfaced)))")
}

/// A workspace object dies with its Space's context and another takes its address. The pin the
/// provider held under that address is the record of the workspace it stood for, and the
/// workspace now there reads that record back on its first ask.
func deadAddressRules(_ test: inout SelfTest) {
    let uuid = "1A2B3C4D-5E6F-7000-8000-000000000004"
    let directory = URL(fileURLWithPath: NSTemporaryDirectory() + "mac-overflow-maximize-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var monitor = FakePluginHost.fixtureMonitor
    monitor = MonitorInfo(id: monitor.id, workArea: monitor.workArea, frame: monitor.frame, uuid: uuid.lowercased())
    let host = FakePluginHost()
    host.monitors = [monitor]
    host.spaceIDs = [monitor.id: 5]
    let pins = MaximizePins(state: PluginState(directory: directory), host: host)
    var dead: Workspace? = Workspace(id: 3)
    let address = ObjectIdentifier(dead!)
    _ = pins.maximize(7, in: dead!, monitor: monitor)
    dead = nil
    guard let reborn = workspaceAtReusedAddress(address) else {
        test.check(false, "fixture: a workspace takes the address of the released one")
        return
    }
    let pin = pins.pin(in: reborn, monitor: monitor)
    test.check(pin == LayoutPin(window: 7, solitary: false, releasedByPan: false),
               "a workspace at a dead one's address reads its own pin on the first ask (got \(String(describing: pin)))")
    test.check(pins.records.map(\.window) == [7], "the dead one's record is the reborn one's, written under the same key")
}

/// A carry to another display writes the destination's display and Space, the key a launch
/// reads the record back by.
func carryRules(_ test: inout SelfTest) {
    let directory = URL(fileURLWithPath: NSTemporaryDirectory() + "mac-overflow-maximize-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var here = FakePluginHost.fixtureMonitor
    here = MonitorInfo(id: here.id, workArea: here.workArea, frame: here.frame, uuid: "1a2b3c4d-5e6f-7000-8000-000000000005")
    let there = MonitorInfo(id: here.id + 1, workArea: here.workArea, frame: here.frame, uuid: "1a2b3c4d-5e6f-7000-8000-000000000006")
    let host = FakePluginHost()
    host.monitors = [here, there]
    host.spaceIDs = [here.id: 5, there.id: 6]
    let pins = MaximizePins(state: PluginState(directory: directory), host: host)
    let from = Workspace(id: 1), to = Workspace(id: 2)
    _ = pins.maximize(1, in: from, monitor: here)
    pins.carry(LayoutPin(window: 1, solitary: false, releasedByPan: false), from: from, to: to, monitor: there)
    test.check(pins.records == [MaximizePins.Record(display: there.displayIdentity, space: 6, workspace: 2, window: 1)],
               "a carried pin is keyed by the destination's display and Space (\(pins.records))")
    let restarted = MaximizePins(state: PluginState(directory: directory), host: host)
    test.check(restarted.pin(in: Workspace(id: 2), monitor: there)?.window == 1,
               "a launch on the destination display reads the carried pin back")
}

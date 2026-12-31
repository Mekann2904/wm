import Foundation
import WmCore
import WmKernel
import WmRuntime

/// The overview's role: the kernel asks one outlet, held by a claim; an outlet that calls the
/// kernel back from inside an ask, one that stays open after the kernel closed it, and no
/// outlet at all leave the engine whole.
final class RecordingOutlet: OverviewPresenting {
    struct Asks {
        var refreshes = 0
        var closes: [Bool] = []
        var contextChanges: [MonitorId] = []
        var workspaceChanges: [MonitorId] = []
        var frames: [WindowId] = []
        var refusals = 0
    }

    var asks = Asks()
    var isOpen = false
    var openedAt: CFAbsoluteTime?
    var lastReveal: OverviewReveal?
    /// What the outlet does from inside `workspaceChanged`, as a panel that reacts to a switch.
    var onWorkspaceChanged: ((MonitorId) -> Void)?

    func close(immediate: Bool) {
        asks.closes.append(immediate)
        isOpen = false
    }

    func refresh() { asks.refreshes += 1 }

    func contextWillChange(on monitor: MonitorId) { asks.contextChanges.append(monitor) }

    func workspaceChanged(monitorID: MonitorId) {
        asks.workspaceChanges.append(monitorID)
        onWorkspaceChanged?(monitorID)
    }

    func captureFrameArrived(id: WindowId) { asks.frames.append(id) }

    func captureImageRefused() { asks.refusals += 1 }
}

/// An outlet that reports itself open whatever the kernel asked of it.
private final class StaysOpenOutlet: OverviewPresenting {
    var isOpen = true
    var openedAt: CFAbsoluteTime? = CFAbsoluteTimeGetCurrent()
    var closes = 0
    var workspaceChanges: [MonitorId] = []

    func close(immediate _: Bool) { closes += 1 }

    func refresh() {}

    func contextWillChange(on _: MonitorId) {}

    func workspaceChanged(monitorID: MonitorId) { workspaceChanges.append(monitorID) }
}

/// A plugin that may claim the overview and records what the daemon routes to it.
private final class ClaimantPlugin: WmPlugin, OverviewPresenting {
    static var claimsOverview = true
    static let commands = [PluginCommandSpec(usage: "overview <toggle|on|off>") { plugin, arguments in
        guard let plugin = plugin as? ClaimantPlugin else { return .failure("overview: plugin mismatch") }
        plugin.performed.append(arguments)
        return .success()
    }]

    var performed: [[String]] = []
    var closes = 0

    init(context: PluginContext) {
        if Self.claimsOverview { _ = context.host.claim(overview: self) }
    }

    func start() {}

    func stop() { close(immediate: true) }

    var isOpen: Bool { false }

    func close(immediate _: Bool) { closes += 1 }

    func refresh() {}

    func contextWillChange(on _: MonitorId) {}

    func workspaceChanged(monitorID _: MonitorId) {}
}

extension SelfTest {
    /// The kernel has no overview of its own: the daemon links the top-edge zone to whoever
    /// claims the role and routes `overview` there, and a build without a claimant has neither.
    mutating func overviewRoleIsTheDaemonsToLink() {
        let monitor = Self.isolatedDisplay(940, x: 109_000)
        let bare = Self.isolatedDaemon(load: ConfigLoad(), configPath: "", monitors: [monitor])
        check(bare.engine.overlay == nil && !bare.input.overviewLinked,
              "a daemon with no claimant holds no overview and links no zone")
        let refused = bare.perform(Ipc.Request(command: "overview", args: ["toggle"]))
        check(!refused.ok && refused.error?.contains("unknown command") == true,
              "and `overview` is no command of its own")
        ClaimantPlugin.claimsOverview = false
        let silent = Self.isolatedDaemon(
            load: ConfigLoad(), configPath: "", plugins: [("claimant", ClaimantPlugin.self, nil)],
            monitors: [monitor])
        check(silent.engine.overlay == nil && !silent.input.overviewLinked,
              "a plugin that does not claim links nothing")
        ClaimantPlugin.claimsOverview = true
        let linked = Self.isolatedDaemon(
            load: ConfigLoad(), configPath: "", plugins: [("claimant", ClaimantPlugin.self, nil)],
            monitors: [monitor])
        guard let claimant = linked.plugins.first?.plugin as? ClaimantPlugin else {
            return check(false, "the daemon builds the plugin")
        }
        check(linked.engine.overlay === claimant && linked.input.overviewLinked,
              "the claimant is the kernel's outlet and the zone is linked")
        let routed = linked.perform(Ipc.Request(command: "overview", args: ["toggle"]))
        check(routed.ok && claimant.performed == [["toggle"]], "`overview` reaches the claimant's command")
        linked.engine.shutdownRestore()
        check(claimant.closes == 1, "the kernel's restore closes the outlet once, through the claimant")
        var second: DaemonDelegate?
        let lines = capturedStderr {
            second = Self.isolatedDaemon(
                load: ConfigLoad(), configPath: "",
                plugins: [("first", ClaimantPlugin.self, nil), ("second", ClaimantPlugin.self, nil)],
                monitors: [monitor])
        }
        let holders = second?.plugins.compactMap { $0.plugin as? ClaimantPlugin } ?? []
        check(holders.count == 2 && second?.engine.overlay === holders.first && lines.contains {
            $0.contains("ClaimantPlugin") && $0.contains("cannot claim the overview")
        }, "a second claimant in one build is refused by type name on stderr and the first keeps the role")
    }
    /// The `overview` object of a status JSON.
    private static func statusOverview(_ json: String) -> [String: Any]? {
        guard let data = json.data(using: .utf8),
              let status = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return status["overview"] as? [String: Any]
    }

    /// One display with two workspaces: a tiled and a floating window on the first, a window
    /// on the second.
    private static func overviewRoleEngine() -> (engine: Engine, monitor: MonitorInfo, first: WindowId, second: WindowId) {
        let monitor = Self.isolatedDisplay(929, x: 107_000)
        let engine = Self.engineFixture(monitors: [monitor])
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        engine.activeSpaceID = 8
        engine.spaceOfDisplay = [monitor.id: 8]
        let first = Self.isolatedRecord(999_701, on: monitor, space: 8, pid: 999_701)
        let second = Self.isolatedRecord(999_702, on: monitor, space: 8, pid: 999_701)
        let float = Self.isolatedRecord(999_703, on: monitor, space: 8, pid: 999_701)
        for record in [first, second, float] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[first.windowID]], focused: first.windowID)
        engine.store.ensureWorkspace(id: 2, for: monitor.id)!.state = WorkspaceState(columns: [[second.windowID]])
        engine.focusedWindowID = first.windowID
        engine.relayout(monitor: monitor, animated: false)
        float.tilingMode = .userFloating
        engine.anchorFloatingWindow(float)
        return (engine, monitor, first.windowID, second.windowID)
    }

    mutating func overviewRoleRules() {
        do {
            let (engine, monitor, _, _) = Self.overviewRoleEngine()
            check(Self.statusOverview(engine.statusJSON())?["openMs"] == nil,
                  "a kernel without an outlet reports no open overview")
            engine.switchToWorkspace(target: .next, monitorID: monitor.id)
            engine.reloadConfig(engine.config)
            engine.shutdownRestore()
            Self.scriptedPictures(of: engine).frameArrives(1)
            check(engine.overlay == nil, "no outlet: every kernel ask went to nobody")
        }

        let (engine, monitor, first, second) = Self.overviewRoleEngine()
        let outlet = RecordingOutlet()
        let claimed = engine.serving("recorder") { engine.claim(overview: outlet) }
        guard let source = claimed else {
            check(false, "the first claim takes the role")
            return
        }
        let active = source.activeWorkspace(on: monitor.id)
        let activeID = engine.store.activeWorkspace(for: monitor.id)!.id
        check(active?.id == activeID && active?.floating.isEmpty == false,
              "the active workspace as the overview reads it carries its floats")
        check(source.workspaceState(monitor: monitor.id, index: 0)?.columns == [[first]]
            && source.workspaceState(monitor: monitor.id, index: 1)?.columns == [[second]],
              "each workspace's layout is its own")
        check(source.workspaceState(monitor: monitor.id, index: 2) == nil, "no workspace, no layout")
        check(engine.serving("another") { engine.claim(overview: RecordingOutlet()) } == nil, "the role keeps its first owner")
        check(engine.overlay === outlet, "the refused claim leaves the outlet alone")

        outlet.isOpen = true
        outlet.openedAt = CFAbsoluteTimeGetCurrent() - 1
        let openMs = Self.statusOverview(engine.statusJSON())?["openMs"] as? Double
        check(openMs.map { $0 > 900 } == true, "the status reports the outlet's open state")
        engine.switchToWorkspace(target: .next, monitorID: monitor.id)
        check(outlet.asks.workspaceChanges == [monitor.id], "a workspace switch reaches the outlet")
        engine.closeContextWork(on: monitor.id, windowIDs: [first])
        check(outlet.asks.contextChanges == [monitor.id], "a context rebuild reaches the outlet")
        engine.reloadConfig(engine.config)
        check(outlet.asks.refreshes == 0 && outlet.asks.closes == [false], "a reload closes the overview")
        Self.scriptedPictures(of: engine).frameArrives(second)
        Self.scriptedPictures(of: engine).pictureWasRefused(second)
        check(outlet.asks.frames.isEmpty && outlet.asks.refusals == 0,
              "a frame and a refusal reach the outlet no more once the overview is closed")
        engine.switchToWorkspace(target: .previous, monitorID: monitor.id)
        check(outlet.asks.workspaceChanges == [monitor.id, monitor.id], "the switch back reaches the outlet")
        engine.windowDestroyedNow(second)
        check(outlet.asks.refreshes == 1, "a window that goes, and prunes its inactive workspace, asks for one redraw")
        engine.shutdownRestore()
        check(outlet.asks.closes == [false, true] && !outlet.isOpen, "a restore closes the outlet at once")
    }

    /// An outlet that asks the kernel back from inside an ask: the nested ask is dropped, the
    /// engine is whole, and the next ask goes through.
    /// The end of the claim closes what its outlet left open: no overview stays open with
    /// nobody left to close it.
    mutating func overviewClaimEndClosesTheOverview() {
        let (engine, monitor, _, _) = Self.overviewRoleEngine()
        let outlet = RecordingOutlet()
        let handle = PluginHostHandle(engine: engine, owner: "recorder")
        guard let source = engine.serving("recorder", { handle.claim(overview: outlet) }) else {
            check(false, "the claim takes the role")
            return
        }
        source.setOverview(open: true, monitorID: monitor.id)
        check(engine.overviewOpenMonitorID == monitor.id, "fixture: the overview is open")
        handle.resign()
        check(engine.overviewOpenMonitorID == nil && engine.overlay == nil
              && Self.scriptedPictures(of: engine).closes == 1,
              "the end of the claim closes the overview and its pictures")
    }

    mutating func overviewOutletReEntryRules() {
        let (engine, monitor, first, _) = Self.overviewRoleEngine()
        let outlet = RecordingOutlet()
        _ = engine.serving("recorder") { engine.claim(overview: outlet) }
        // A panel that follows its selection back: told the display switched away from the
        // workspace its window is on, it commits that window, which switches back.
        var asksFromInside = 0
        outlet.onWorkspaceChanged = { [weak engine] changed in
            guard let engine, changed == monitor.id, asksFromInside == 0 else { return }
            asksFromInside += 1
            engine.commitOverviewSelection(first)
        }
        engine.switchToWorkspace(target: .next, monitorID: monitor.id)
        check(asksFromInside == 1, "the outlet's ask ran once, from inside the kernel's")
        check(outlet.asks.workspaceChanges == [monitor.id],
              "the ask that ask made is dropped, not nested")
        check(engine.store.activeWorkspaceIndex(for: monitor.id) == 0,
              "the kernel is on the workspace the outlet committed to")
        engine.switchToWorkspace(target: .next, monitorID: monitor.id)
        check(outlet.asks.workspaceChanges.count == 2, "the next ask goes through")
        check(engine.audit().isEmpty, "the engine audits clean after the re-entry")
    }

    /// An outlet that stays open after the kernel closed it: the kernel asks once, believes it
    /// in its status, and goes on; nothing asks again.
    mutating func overviewOutletStaysOpenRules() {
        let (engine, monitor, _, _) = Self.overviewRoleEngine()
        let outlet = StaysOpenOutlet()
        _ = engine.serving("stays-open") { engine.claim(overview: outlet) }
        engine.reloadConfig(engine.config)
        check(outlet.closes == 1, "the kernel asked once")
        let openMs = Self.statusOverview(engine.statusJSON())?["openMs"] as? Double
        check(openMs.map { $0 >= 0 } == true, "the status says what the outlet says: open")
        engine.fullReconcile()
        engine.switchToWorkspace(target: .next, monitorID: monitor.id)
        check(outlet.closes == 1 && outlet.workspaceChanges == [monitor.id],
              "a reconcile and a switch neither close it again nor loop")
    }
}

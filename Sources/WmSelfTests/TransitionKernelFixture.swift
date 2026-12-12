import Foundation
@testable import WmCore
@testable import WmKernel

/// A kernel for a plugin suite: one isolated display with tiled windows on two workspaces
/// and the host handle a plugin gets, so that a transition provider runs against the real
/// engine on the public API alone. All but the last window sit on the first workspace.
/// The engine itself is not exposed: a suite sees what a plugin sees.
public final class TransitionKernelFixture {
    public let host: any PluginHost
    public let monitor: MonitorInfo
    public let windows: [WindowId]

    private let engine: Engine
    private let handle: PluginHostHandle
    private let uptime: Uptime
    private let deadlines: RecordingDeadlines

    public init(windows count: Int = 3) {
        let monitor = SelfTest.isolatedDisplay(905, x: 104_000)
        var config = Config()
        config.animationDurationMs = 300
        let uptime = Uptime()
        let deadlines = RecordingDeadlines()
        let engine = SelfTest.isolatedEngine(
            config: config, monitors: [monitor], uptime: { uptime.now }, deadlines: deadlines.scheduler)
        // The slot is free, as it is when a daemon starts and its plugins claim.
        engine.transitionExtension = nil
        engine.stateWriter = StateWriter { _ in true }
        let windows = (0..<count).map { WindowId(998_401 + UInt64($0)) }
        let home = engine.store.activeWorkspace(for: monitor.id)!
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        let away = engine.store.workspace(id: 2, for: monitor.id)!
        for (index, id) in windows.enumerated() {
            let record = SelfTest.isolatedRecord(id, on: monitor, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
            Model.insert(&(index < count - 1 ? home : away).state, id, nil, policy: engine.modelPolicy())
        }
        engine.focusedWindowID = windows.first
        home.state.focused = windows.first
        engine.relayout(monitor: monitor, animated: false)
        self.engine = engine
        let handle = PluginHostHandle(engine: engine, owner: "fixture")
        self.handle = handle
        host = handle
        self.monitor = monitor
        self.windows = windows
        self.uptime = uptime
        self.deadlines = deadlines
    }

    /// Whether `provider` took the transition slot, claimed as a plugin's `init` claims it.
    @discardableResult public func claim(_ provider: any TransitionExtension) -> Bool {
        construct { host.claim(transitionExtension: provider) }
    }

    /// Runs `body` as the plugin's construction: the window in which it claims and registers.
    public func construct<T>(_ body: () -> T) -> T {
        engine.serving("fixture", body)
    }

    /// The engine, for the kit's own self-tests; a plugin suite never sees it.
    var underlyingEngine: Engine { engine }

    /// A relayout that moves the windows: one more visible column, wrapping at four.
    public func stir() {
        engine.setColumns(.next, monitorID: monitor.id)
    }

    @discardableResult public func switchWorkspace(toIndex: Int, forceInstant: Bool = false) -> Engine.MutationOutcome {
        engine.switchWorkspace(monitorID: monitor.id, toIndex: toIndex, forceInstant: forceInstant)
    }

    /// The frames the engine last wrote or queued, per window.
    public func frames() -> [WindowId: Box] {
        windows.reduce(into: [:]) { $0[$1] = engine.lastApplied[$1] }
    }

    /// The layout's resolved frames on the active workspace, for the fixture's windows.
    public func layoutTargets() -> [WindowId: Box] {
        let index = engine.store.activeWorkspaceIndex(for: monitor.id)
        return engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: index)
            .filter { windows.contains($0.key) }
    }

    /// Whether the last applied frame of every window of the active workspace is its
    /// resolved frame.
    public var layoutLanded: Bool {
        let index = engine.store.activeWorkspaceIndex(for: monitor.id)
        let targets = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: index)
        return targets.allSatisfy { engine.lastApplied[$0.key] == $0.value }
    }

    /// Whether the kernel holds a transition on the display.
    public var hasActiveTransition: Bool {
        engine.hasActiveTransition(on: monitor.id)
    }

    /// Ends every live transition with its landing, as the kernel does when it stops.
    public func stopTransitions() {
        engine.stopTransitions()
    }

    /// Moves the monotonic clock onto the deadline of every live operation (each began
    /// at the clock's start) and runs the kernel's expiry: the deadline is the last
    /// instant at which an operation may still be live.
    public func passDeadlines() {
        uptime.now = LayoutPublicationCoordinator.transitionDeadline
        engine.expireTransitions()
    }

    /// How many deadlines the kernel armed.
    public var deadlineArms: Int { deadlines.armed.count }

    /// How many of them it cancelled.
    public var deadlineCancellations: Int { deadlines.cancelled.count }

    /// Runs the main queue until `condition` holds, or two seconds pass.
    public func pump(until condition: @escaping () -> Bool) {
        SelfTest.pumpRunLoop { condition() }
    }
}

import Foundation
import WmCore
import WmKernel
import WmRuntime

/// A plugin part that claims every extension, counts the kernel's asks, and claims again from
/// inside the callback a test names.
final class LifetimeClaimant: LayoutExtension, InputExtension, OverviewPresenting {
    var dismissals = 0
    var asks = 0
    /// Runs inside the next `overlayDismissed`, the way a panel's handler runs inside a kernel ask.
    var fromCallback: (() -> Void)?

    func expectsNewcomer(_ record: WindowRecord) -> Bool { false }

    func interactionFrame() -> Box? { nil }

    func overlayDismissed() {
        dismissals += 1
        let body = fromCallback
        fromCallback = nil
        body?()
    }

    func holdsFocus() -> Bool { false }

    func releaseFocusHold() { asks += 1 }

    var isOpen = false

    func close(immediate: Bool) { asks += 1 }

    func refresh() { asks += 1 }

    func contextWillChange(on monitor: MonitorId) { asks += 1 }

    func workspaceChanged(monitorID: MonitorId) { asks += 1 }
}

/// A daemon plugin that registers a chord and claims the overview in `init`, and answers a
/// command only when its test says so.
final class LifetimePlugin: WmPlugin {
    static let commands = [
        PluginCommandSpec(usage: "lifetime:later", answersLater: { plugin, _, respond in
            (plugin as? LifetimePlugin)?.pending.append(respond)
        })
    ]

    private(set) var pending: [(Ipc.Response) -> Void] = []
    private(set) var closes = 0
    private(set) var starts = 0
    private(set) var stops = 0
    let host: any PluginHost

    init(context: PluginContext) {
        host = context.host
        _ = host.add(chord: PluginChordSpec(
            keyCode: 57, modifiers: [], request: Ipc.Request(command: "lifetime:later"), isEnabled: { true }
        ))
        _ = host.claim(overview: self)
    }

    func start() { starts += 1 }

    func stop() { stops += 1 }
}

extension LifetimePlugin: OverviewPresenting {
    var isOpen: Bool { false }

    func close(immediate: Bool) { closes += 1 }

    func refresh() {}

    func contextWillChange(on monitor: MonitorId) {}

    func workspaceChanged(monitorID: MonitorId) {}
}

extension SelfTest {
    /// A plugin's registrations live from its construction to the daemon's `resign()`: each
    /// claim is made in the construction window alone, each registration ends with the plugin,
    /// a stopped host registers nothing, and a plugin that stopped is asked nothing.
    mutating func pluginLifetime() {
        pluginClaimWindow()
        refusedClaimsGiveNoAuthority()
        pluginClaimFromACallback()
        aPluginsFocusRequestShowsAHiddenWorkspace()
        aPluginAddsOneLayoutOverride()
        pluginResignReleasesEveryRegistration()
        resignHoldsNothingOfThePlugin()
        pluginObservationIsOnePerPlugin()
        daemonStopsPluginsBeforeTheRestore()
        aDaemonThatNeverStartedShutsDownAsIfItNeverRan()
    }

    mutating func refusedClaimsGiveNoAuthority() {
        let engine = Self.isolatedEngine(config: Config(), monitors: [])
        engine.transitionExtension = nil
        let unnamed = PluginHostHandle(engine: engine, owner: "")
        check(unnamed.claimFloatingWindow(91) == nil, "a refused claim gives no window handle")
        let host = PluginHostHandle(engine: engine, owner: "owner")
        engine.serving("owner") {
            check(host.claimFloatingWindow(92) != nil, "fixture: the plugin owns a window")
            check(!host.claim(transitionExtension: ScriptedTransitions()),
                  "a plugin already placing a window cannot claim transitions")
        }
        host.resign()
        var events = 0
        host.windowDecorations.observe { _ in events += 1 }
        engine.noteDecoration(.hide)
        check(events == 0 && engine.decorationPorts.isEmpty, "a stopped plugin cannot resume decoration events")
    }

    /// Each of the four claims is refused outside a plugin's construction, by one line that
    /// names the claimant and the extension.
    mutating func pluginClaimWindow() {
        let engine = Self.isolatedEngine(config: Config(), monitors: [])
        let host = PluginHostHandle(engine: engine, owner: "late")
        let claimant = LifetimeClaimant()
        var took = [Bool](repeating: true, count: 3)
        var source: (any OverviewSource)?
        let lines = capturedStderr {
            took[0] = host.claim(layoutExtension: claimant)
            took[1] = host.claim(inputExtension: claimant)
            took[2] = host.claim(transitionExtension: ScriptedTransitions())
            source = host.claim(overview: claimant)
        }
        check(took == [false, false, false] && source == nil && engine.layoutExtension == nil
              && engine.transitionExtension == nil && engine.overlay == nil,
              "a claim outside the plugin's construction takes no extension (took \(took), source \(source == nil), layout \(engine.layoutExtension == nil), transitions \(engine.transitionExtension == nil), overview \(engine.overlay == nil))")
        check(lines == [
            "[wm] LifetimeClaimant cannot claim the layout extension: a plugin claims its extension while it is constructed",
            "[wm] LifetimeClaimant cannot claim the input extension: a plugin claims its extension while it is constructed",
            "[wm] ScriptedTransitions cannot claim the transition extension: a plugin claims its extension while it is constructed",
            "[wm] LifetimeClaimant cannot claim the overview: a plugin claims its extension while it is constructed",
        ], "each refusal names the claimant and the extension in one line (got \(lines))")
    }

    /// The kernel's callbacks run with no construction window: a plugin that claims from inside
    /// a transition's end, an overlay dismissal or a drop report is refused like one outside.
    mutating func pluginClaimFromACallback() {
        let kernel = TransitionKernelFixture()
        let claimant = LifetimeClaimant()
        var took = true
        kernel.construct { _ = kernel.host.claim(transitionExtension: ScriptedTransitions()) }
        kernel.stir()
        kernel.underlyingEngine.transitionEndObserver = { _, _ in
            took = kernel.host.claim(layoutExtension: claimant)
        }
        kernel.passDeadlines()
        kernel.underlyingEngine.transitionEndObserver = nil
        check(!took && kernel.underlyingEngine.layoutExtension == nil, "a claim from inside a transition's end is refused")

        let monitor = Self.isolatedDisplay(942, x: 111_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        engine.transitionExtension = nil
        let host = PluginHostHandle(engine: engine, owner: "panel")
        engine.serving("panel") { _ = host.claim(layoutExtension: claimant) }
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        engine.setOverlayRetreat(on: true, monitorID: monitor.id)
        var tookFromDismissal = true
        claimant.fromCallback = { tookFromDismissal = host.claim(transitionExtension: ScriptedTransitions()) }
        engine.switchWorkspace(monitorID: monitor.id, toIndex: 1)
        check(claimant.dismissals == 1 && !tookFromDismissal && engine.transitionExtension == nil,
              "a claim from inside the overlay's dismissal is refused")
        var drops = 0
        var tookFromDrop = true
        host.observeDropTargets { _ in
            drops += 1
            tookFromDrop = host.claim(inputExtension: claimant)
        }
        engine.reportDropTarget(nil)
        check(drops == 1 && !tookFromDrop && engine.input == nil,
              "a claim from inside a drop report is refused")
    }

    /// `resign()` ends the plugin's live transition, its claims, its chord, tap, hold and
    /// layout override with the override's pin, its drop observation, its decoration port and
    /// its floating claim with the window it answered; a stopped host registers nothing, and
    /// the next plugin takes freely.
    /// A plugin's focus request reaches a window of a hidden workspace as a command would: the
    /// workspace is shown first, so the keyboard never lands on a window the display does not show.
    mutating func aPluginsFocusRequestShowsAHiddenWorkspace() {
        let monitor = Self.isolatedDisplay(943, x: 112_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        let shown = Self.isolatedRecord(997_811, on: monitor, space: 0)
        let hidden = Self.isolatedRecord(997_812, on: monitor, space: 0)
        for record in [shown, hidden] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        engine.store.activeWorkspace(for: monitor.id)!.state.columns = [[shown.windowID]]
        let other = engine.store.ensureWorkspace(id: 2, for: monitor.id)!
        other.state.columns = [[hidden.windowID]]
        engine.focusedWindowID = shown.windowID
        let host = PluginHostHandle(engine: engine, owner: "focus")
        check(host.requestFocus(hidden.windowID), "the plugin's focus request applies")
        check(engine.store.activeWorkspace(for: monitor.id) === other && engine.focusedWindowID == hidden.windowID,
              "focusing a window of a hidden workspace shows that workspace first")
    }

    /// A plugin adds one layout override: a second is refused, so resign detaches all it added.
    mutating func aPluginAddsOneLayoutOverride() {
        let monitor = Self.isolatedDisplay(944, x: 113_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.transitionExtension = nil
        let host = PluginHostHandle(engine: engine, owner: "double")
        let first = StaticLayoutPins()
        let second = StaticLayoutPins()
        let added = engine.serving("double") { () -> [Bool] in
            [host.add(layoutOverride: first), host.add(layoutOverride: second)]
        }
        check(added == [true, false] && engine.pins.providers.count == 1 && engine.pins.providers.first === first,
              "a plugin adds one layout override; a second is refused")
        host.resign()
        check(engine.pins.providers.isEmpty && host.layoutOverride == nil, "resign detaches the one it added")
    }

    mutating func pluginResignReleasesEveryRegistration() {
        let monitor = Self.isolatedDisplay(943, x: 112_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        engine.transitionExtension = nil
        let input = InputController()
        engine.input = input
        let record = Self.isolatedRecord(997_701, on: monitor, space: 8)
        record.offScreen = false
        engine.catalog.register(record)
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[997_701]])
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        engine.relayout(monitor: monitor, animated: false)

        let mover = PluginHostHandle(engine: engine, owner: "transitions")
        engine.serving("transitions") { _ = mover.claim(transitionExtension: ScriptedTransitions()) }
        let host = PluginHostHandle(engine: engine, owner: "zen")
        let claimant = LifetimeClaimant()
        let pins = StaticLayoutPins()
        pins.pin = LayoutPin(window: 997_701, solitary: false, releasedByPan: false)
        var drops = 0
        var decorations = 0
        var source: (any OverviewSource)?
        var owned: OwnedWindow?
        engine.serving("zen") {
            _ = host.add(chord: PluginChordSpec(
                keyCode: 57, modifiers: [], request: Ipc.Request(command: "zen:toggle"), isEnabled: { true }
            ))
            _ = host.add(optionTap: PluginTapSpec(count: 2, request: Ipc.Request(command: "zen:tap"), isEnabled: { true }))
            _ = host.add(hold: PluginHoldSpec(keyCode: 5, window: 0.25, request: { _ in nil }))
            _ = host.add(layoutOverride: pins)
            _ = host.claim(layoutExtension: claimant)
            _ = host.claim(inputExtension: claimant)
            source = host.claim(overview: claimant)
            owned = host.claimFloatingWindow(997_702)
            _ = host.observeDropTargets { _ in drops += 1 }
            host.windowDecorations.observe { _ in decorations += 1 }
        }
        engine.relayout(monitor: monitor, animated: true)
        let registered = engine.layoutExtension === claimant && engine.transitionExtension != nil
            && engine.overlay === claimant && input.inputExtension === claimant
            && engine.chords.entry(for: Chord(modifiers: [], keyCode: 57)) != nil
            && engine.optionTaps.request(count: 2) != nil && engine.holds.spec != nil
            && host.layoutPin(monitor: monitor.id, workspaceIndex: 0) == pins.pin
            && engine.catalog.floatingOwners[997_702] == ["zen"] && engine.decorationPorts.count == 1
            && engine.activeTransitions().count == 1
        check(registered, "inside its construction the plugin holds every registration, with one live transition")

        mover.resign()
        check(engine.transitionExtension == nil && engine.activeTransitions().isEmpty,
              "resign ends the transition provider's live operation and its claim")
        let nextProvider = PluginHostHandle(engine: engine, owner: "next-provider")
        let reclaimed = engine.serving("next-provider") { nextProvider.claim(transitionExtension: ScriptedTransitions()) }
        check(reclaimed && engine.transitionExtension != nil, "and the transition slot is the next claimant's")

        host.resign()
        let decorationsAtResign = decorations

        let released = engine.layoutExtension == nil
            && engine.overlay == nil && engine.overviewClaim == nil && input.inputExtension == nil
            && engine.chords.entry(for: Chord(modifiers: [], keyCode: 57)) == nil
            && engine.optionTaps.request(count: 2) == nil && engine.holds.spec == nil
            && host.layoutOverride == nil && engine.layoutPin(monitor: monitor.id, workspaceIndex: 0) == nil
            && pins.released.isEmpty && engine.catalog.floatingOwners.isEmpty
            && engine.decorationPorts.isEmpty
        check(released && owned?.applyFrame(Box()) == false,
              "resign ends the claims, the chord, the tap, the hold and the floating claim; the override is detached without forgetting its pin (a daemon stop keeps what the plugin remembers)")

        engine.reportDropTarget(nil)
        engine.noteDecoration(.hide)
        source?.switchToWorkspace(id: 2, monitorID: monitor.id)
        engine.switchWorkspace(monitorID: monitor.id, toIndex: 1)
        engine.switchWorkspace(monitorID: monitor.id, toIndex: 0)
        _ = engine.requestFocus(997_701)
        check(drops == 0 && decorations == decorationsAtResign && claimant.asks == 0 && claimant.dismissals == 0
              && engine.store.activeWorkspaceIndex(for: monitor.id) == 0,
              "after resign the kernel asks the plugin nothing: no drop, no decoration, no overview ask, and the source it holds switches no workspace "
              + "(drops \(drops), decorations \(decorations), asks \(claimant.asks), dismissals \(claimant.dismissals), index \(engine.store.activeWorkspaceIndex(for: monitor.id)))")

        var refused = [Bool](repeating: true, count: 4)
        var lateSource: (any OverviewSource)?
        let lines = capturedStderr {
            refused[0] = host.add(chord: PluginChordSpec(
                keyCode: 58, modifiers: [], request: Ipc.Request(command: "zen:x"), isEnabled: { true }
            ))
            refused[1] = host.claim(layoutExtension: LifetimeClaimant())
            lateSource = host.claim(overview: LifetimeClaimant())
            refused[2] = host.claimFloatingWindow(997_703) != nil
            _ = host.observeDropTargets { _ in drops += 1 }
            refused[3] = engine.serving("zen") { host.add(optionTap: PluginTapSpec(count: 3, request: Ipc.Request(command: "zen:y"), isEnabled: { true })) }
        }
        engine.reportDropTarget(nil)
        check(refused == [false, false, false, false] && lateSource == nil && drops == 0
              && engine.catalog.floatingOwners.isEmpty && engine.overlay == nil && lines.count == 6
              && Set(lines) == ["[wm] plugin zen registers nothing after it stopped"],
              "a stopped host registers nothing, inside a construction window or out, and says so once per try "
              + "(refused \(refused), source \(lateSource == nil), drops \(drops), lines \(lines))")

        let next = PluginHostHandle(engine: engine, owner: "maximize")
        let probe = LifetimeClaimant()
        let took = engine.serving("maximize") { next.claim(layoutExtension: probe) }
        host.resign()
        check(took && engine.layoutExtension === probe && engine.serving("zen") { host.claim(layoutExtension: LifetimeClaimant()) } == false,
              "after resign the next plugin claims what the stopped one held, and a second resign changes nothing")
    }

    /// A plugin has one drop observation: a second `start` replaces the first body instead of
    /// `resign()` keeps nothing of the plugin. The host held the extensions it had claimed
    /// after it released them, and a controller that holds its host closes a cycle through them:
    /// the plugin's objects lived as long as the daemon. (Dec 18.)
    mutating func resignHoldsNothingOfThePlugin() {
        let monitor = Self.isolatedDisplay(943, x: 112_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.transitionExtension = nil
        weak var claimant: LifetimeClaimant?
        weak var transitions: ScriptedTransitions?
        weak var pins: StaticLayoutPins?
        let host = PluginHostHandle(engine: engine, owner: "lifecycle")
        do {
            let plugin = LifetimeClaimant()
            let controller = ScriptedTransitions()
            let layoutPins = StaticLayoutPins()
            engine.serving("lifecycle") {
                _ = host.claim(layoutExtension: plugin)
                _ = host.claim(inputExtension: plugin)
                _ = host.claim(overview: plugin)
                _ = host.claim(transitionExtension: controller)
                _ = host.add(layoutOverride: layoutPins)
            }
            claimant = plugin
            transitions = controller
            pins = layoutPins
        }
        check(claimant != nil && transitions != nil && pins != nil,
              "fixture: the plugin's objects live while it is registered")
        host.resign()
        check(claimant == nil && transitions == nil && pins == nil,
              "resign keeps nothing of the plugin (claimant \(claimant != nil), transitions \(transitions != nil), pins \(pins != nil))")
    }

    /// doubling it, `end()` stops the reports, and `resign()` ends the last one.
    mutating func pluginObservationIsOnePerPlugin() {
        let engine = Self.isolatedEngine(config: Config(), monitors: [])
        let host = PluginHostHandle(engine: engine, owner: "drop-indicator")
        var first = 0
        var second = 0
        let firstObservation = host.observeDropTargets { _ in first += 1 }
        let secondObservation = host.observeDropTargets { _ in second += 1 }
        engine.reportDropTarget(nil)
        check(first == 0 && second == 1, "a second observation ends the first: one body hears the kernel")
        firstObservation.end()
        engine.reportDropTarget(nil)
        check(second == 2, "ending the observation that was replaced changes nothing")
        secondObservation.end()
        secondObservation.end()
        engine.reportDropTarget(nil)
        check(second == 2, "end() stops the reports, once")
        _ = host.observeDropTargets { _ in second += 1 }
        host.resign()
        engine.reportDropTarget(nil)
        check(second == 2, "resign ends the observation the plugin still held")
    }

    /// The daemon stops its plugins and ends their registrations before the kernel's restore:
    /// a late answer of a stopped plugin reaches nobody, and the restore asks nothing of it.
    mutating func daemonStopsPluginsBeforeTheRestore() {
        let monitor = Self.isolatedDisplay(944, x: 113_000)
        let daemon = Self.isolatedDaemon(
            load: ConfigLoad(), configPath: "", plugins: [("lifetime", LifetimePlugin.self, nil)], monitors: [monitor]
        )
        guard let plugin = daemon.plugins.first?.plugin as? LifetimePlugin else {
            return check(false, "the daemon builds the plugin")
        }
        var answer: Ipc.Response?
        daemon.handlerBox.handler?(Ipc.Request(command: "lifetime:later", args: [])) { response in
            DispatchQueue.main.async { answer = response }
        }
        SelfTest.drainMainQueue()
        check(plugin.pending.count == 1 && answer == nil,
              "the plugin keeps the answer for later (pending \(plugin.pending.count), answer \(String(describing: answer)))")
        guard plugin.pending.count == 1 else { return }
        let refused = daemon.perform(Ipc.Request(command: "lifetime:later"))
        check(!refused.ok && plugin.pending.count == 1,
              "refusing an IPC-only command from a key must not start the plugin's work")

        daemon.stopPlugins()

        let ended = daemon.engine.overlay == nil
            && daemon.engine.chords.entry(for: Chord(modifiers: [], keyCode: 57)) == nil
        check(ended, "the daemon's stop ends the plugin's claim and its chord")
        plugin.pending[0](.success())
        SelfTest.pumpRunLoop(until: { answer != nil })
        check(answer?.error == "lifetime:later: plugin stopped",
              "a late answer of a stopped plugin reaches nobody, by name: \(String(describing: answer?.error))")
        daemon.engine.shutdownRestore()
        check(plugin.closes == 0 && daemon.engine.overlay == nil, "the restore finds no outlet to ask")
    }

    /// A daemon whose engine never started, for want of accessibility, shuts down as one that
    /// ran: it saved the state it never restored, an empty one over the user's, stopped plugins
    /// that never started, and restored windows it never placed. (Dec 18.)
    mutating func aDaemonThatNeverStartedShutsDownAsIfItNeverRan() {
        let monitor = Self.isolatedDisplay(944, x: 113_000)
        let daemon = Self.isolatedDaemon(
            load: ConfigLoad(), configPath: "", plugins: [("lifetime", LifetimePlugin.self, nil)], monitors: [monitor]
        )
        guard let plugin = daemon.plugins.first?.plugin as? LifetimePlugin else {
            return check(false, "the daemon builds the plugin")
        }
        var saves = 0
        daemon.engine.stateWriter = StateWriter { _ in
            saves += 1
            return true
        }
        var finished = false
        daemon.shutDown(handover: false) { finished = true }
        SelfTest.drainMainQueue()
        check(finished, "the shutdown finishes")
        check(saves == 0, "a daemon whose engine never started saves no state (saves \(saves))")
        check(plugin.stops == 0, "and stops no plugin that never started (stops \(plugin.stops))")
    }
}

import Cocoa

enum DaemonMain {

    static func run(
        configPath: String,
        lockPath: String,
        plugins: [(name: String, daemon: (any WmPlugin.Type)?, bar: (any BarPlugin.Type)?)]
    ) {
        redirectStderrToFile()
        startDaemonLogCapWatch()

        guard SingleInstance.becomePrimaryIfFree(lockPath: lockPath) else {
            FileHandle.standardError.write(
                Data("[wm] primary daemon already running; exiting\n".utf8)
            )
            exit(0)
        }

        var load = ConfigLoad()
        do {
            load = try Config.load(path: configPath)
        } catch {
            let issue = ConfigIssue(line: 0, section: "root", message: "cannot read the config file: \(error); using defaults")
            load = ConfigLoad(issues: [issue])
        }

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let delegate = DaemonDelegate(load: load, configPath: configPath, plugins: plugins)
        app.delegate = delegate

        var retainedSignalSources: [DispatchSourceSignal] = []
        for sig in [SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler {
                delegate.shutDown(handover: false) { exit(0) }
            }
            source.resume()
            retainedSignalSources.append(source)
        }

        app.run()
        withExtendedLifetime(retainedSignalSources) {}
    }

    static func halves(
        _ plugins: [(name: String, daemon: (any WmPlugin.Type)?, bar: (any BarPlugin.Type)?)]
    ) -> (daemon: [(name: String, type: any WmPlugin.Type)], names: [String]) {
        (
            plugins.compactMap { entry -> (name: String, type: any WmPlugin.Type)? in
                guard let type = entry.daemon else { return nil }
                return (name: entry.name, type: type)
            },
            plugins.map(\.name)
        )
    }
}

final class DaemonDelegate: NSObject, NSApplicationDelegate {
    let engine: Engine
    let overlay: OverviewCoordinator
    let sidePanelButton = SidePanelButtonController()
    let server: Ipc.Server
    var plugins: [(name: String, plugin: any WmPlugin, settings: PluginSettings, host: PluginHostHandle)]
    var configIssues = ConfigIssueReport()

    private var settingsReports: [ConfigIssue] {
        plugins.flatMap { $0.settings.report }
    }
    let configPath: String
    let pluginNames: [String]
    let input = InputController()
    var liveTimer: Timer?
    var handoverRequested = false
    private var shuttingDown = false

    private final class HandlerBox {
        var handler: ((Ipc.Request, @escaping (Ipc.Response) -> Void) -> Void)?
    }

    private let handlerBox = HandlerBox()

    init(
        load: ConfigLoad,
        configPath: String,
        plugins installed: [(name: String, daemon: (any WmPlugin.Type)?, bar: (any BarPlugin.Type)?)] = [],
        monitors: [MonitorInfo] = MonitorInfo.all()
    ) {
        let config = load.config
        let engine = Engine(config: config, monitors: monitors)
        self.engine = engine
        engine.input = input
        overlay = OverviewCoordinator(engine: engine)
        self.configPath = configPath
        let box = handlerBox
        server = Ipc.Server { request, respond in
            box.handler?(request, respond) ?? respond(.failure("daemon not ready"))
        }
        let halves = DaemonMain.halves(installed)
        pluginNames = halves.names
        for entry in halves.daemon {
            for command in entry.type.commands {
                engine.add(command: command, owner: entry.name)
            }
        }
        plugins = halves.daemon.map { entry in
            let host = PluginHostHandle(engine: engine, owner: entry.name)
            let context = PluginContext(
                config: config, host: host, settings: load.settings(for: entry.name),
                stateDirectory: PluginContext.stateDirectory(for: entry.name)
            )
            let plugin = engine.serving(entry.name) { entry.type.init(context: context) }
            return (entry.name, plugin, context.settings, host)
        }
        super.init()
        handlerBox.handler = { [weak self] request, respond in
            self?.handle(request, respond: respond) ?? respond(.failure("daemon gone"))
        }
        let binds = KeyBindings.resolve(load.binds, pluginCommands: engine.commands.names)
        input.keyMap = KeyMap(user: binds.table, plugins: engine.chords)
        input.holds = engine.holds
        input.pointers = engine.pointers
        noteConfigIssues(
            load.issues + load.unclaimedSections(plugins: halves.names) + settingsReports + binds.issues
        )
        engine.overlay = overlay
        engine.capture.onFrameArrival = { [weak overlay] id in
            overlay?.noteCaptureFrame(id: id)
        }
        engine.capture.onImageRefused = { [weak overlay] in
            overlay?.noteCaptureRefused()
        }
    }

    func noteConfigIssues(_ issues: [ConfigIssue]) {
        let ordered = ConfigIssueReport.ordered(issues)
        configIssues = ConfigIssueReport(ordered)
        for issue in ordered {
            Trace.log("config: \(issue)")
            FileHandle.standardError.write(Data("[wm] config: \(issue)\n".utf8))
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard engine.start(promptForAccessibility: false) else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                NSApp.terminate(nil)
            }
            return
        }

        guard server.start() else {
            FileHandle.standardError.write(
                Data("[wm] cannot listen on \(Ipc.socketPath); exiting\n".utf8)
            )
            engine.shutdownRestore()
            NSApp.terminate(nil)
            return
        }

        input.start(engine: engine) { [weak self] request in
            guard let self, !self.shuttingDown else { return }
            let response = self.perform(request)
            if !response.ok {
                FileHandle.standardError.write(
                    Data("[wm] chord \(request.command) \(request.args.joined(separator: " ")) failed: \(response.error ?? "unknown")\n".utf8)
                )
            }
        }

        for installed in plugins {
            installed.plugin.start()
        }

        overlay.onOpennessChanged = { [weak self] open in
            guard let self else { return }
            if open, self.liveTimer == nil {
                self.liveTimer = Timer.scheduledTimer(
                    withTimeInterval: InteractionLatencyPolicy.overviewRefreshInterval,
                    repeats: true
                ) { [weak self] _ in
                    guard let self, self.overlay.isOpen else { return }
                    self.overlay.refresh()
                }
                RunLoop.main.add(self.liveTimer!, forMode: .common)
            } else if !open, self.liveTimer != nil {
                self.liveTimer?.invalidate()
                self.liveTimer = nil
            }
        }

        sidePanelButton.start(
            onToggle: { [weak self] in
                _ = self?.engine.setPanel(.toggle)
            },
            onScroll: { [weak self] delta in
                self?.engine.cyclePanel(delta)
            }
        )
        engine.panelChanged.add { [weak self] in
            self?.refreshSidePanelButton()
        }
        refreshSidePanelButton()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, !self.shuttingDown else { return }
            self.overlay.prewarm()
            self.engine.prewarmWallpapers()
            self.plugins.forEach { $0.plugin.prewarm() }
        }

        FileHandle.standardError.write(
            Data("[wm] daemon ready on \(Ipc.socketPath)\n".utf8)
        )
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        shutDown(handover: false) { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func shutDown(handover: Bool, then finish: @escaping () -> Void) {
        guard !shuttingDown else { return }
        shuttingDown = true
        stopServices()
        if !handover {
            engine.shutdownRestore()
            engine.waitForWrites()
        }
        engine.capture.drainForShutdown { drained in
            Trace.log(drained ? "overview capture drained before exit" : "overview capture drain timed out")
            finish()
        }
    }

    private func stopServices() {
        liveTimer?.invalidate()
        input.stop()
        server.stop()
        sidePanelButton.stop()
        for installed in plugins.reversed() { installed.plugin.stop() }
    }

    private func refreshSidePanelButton() {
        let panelMonitor = engine.panelMonitor()
        let monitors = engine.store.monitors.filter { $0.id != panelMonitor?.id }
            .reduce(into: panelMonitor.map { [$0] } ?? []) { $0.append($1) }
        sidePanelButton.refresh(
            visible: engine.panelEnabled,
            monitors: monitors,
            innerGap: engine.config.innerGap,
            outerGap: engine.config.outerGap
        )
    }

    private func handle(_ request: Ipc.Request, respond: @escaping (Ipc.Response) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.shuttingDown else { return respond(.failure("daemon stopping")) }
            if let command = self.engine.commands.command(named: request.command),
               let answersLater = command.spec.answersLater {
                guard let plugin = self.plugins.first(where: { $0.name == command.owner }) else {
                    return respond(.failure("\(request.command): no plugin owns this command"))
                }
                answersLater(plugin.plugin, request.args, respond)
                return
            }
            let response = self.perform(request)
            if request.command == "prepare-restart", self.handoverRequested {
                self.shutDown(handover: true) {
                    respond(response)
                    exit(0)
                }
            } else {
                respond(response)
            }
        }
    }

    // A display id a script kept goes stale when the display is unplugged and plugged back in;
    // the engine would answer "unchanged", which reads as success.
    private func staleDisplay(_ monitorID: MonitorId?, _ command: String) -> Ipc.Response? {
        guard let monitorID, engine.store.monitor(with: monitorID) == nil else { return nil }
        return .failure("\(command): display \(monitorID) is not connected; nothing changed")
    }

    private func answer(_ outcome: Engine.MutationOutcome, _ command: String) -> Ipc.Response {
        switch outcome {
        case .applied, .unchanged: return .success()
        case .refusedSuspended(let monitor):
            return .failure("\(command): display \(monitor) is suspended; nothing changed")
        }
    }

    func perform(_ request: Ipc.Request) -> Ipc.Response {
        let args = request.args
        if let command = engine.commands.command(named: request.command) {
            guard let plugin = plugins.first(where: { $0.name == command.owner }) else {
                return .failure("\(request.command): no plugin owns this command")
            }
            return command.spec.run(plugin.plugin, args)
        }
        switch request.command {
        case "status":
            return .success(engine.statusJSON(configIssues: configIssues))

        case "focus":
            guard let first = args.first else { return .failure("focus requires a direction or window id") }
            switch first {
            case "left":
                return answer(engine.focus(direction: .left), request.command)
            case "right":
                return answer(engine.focus(direction: .right), request.command)
            case "up":
                return answer(engine.focus(direction: .up), request.command)
            case "down":
                return answer(engine.focus(direction: .down), request.command)
            default:
                guard let id = UInt64(first) else {
                    return .failure("focus: unknown direction `\(first)`")
                }
                guard engine.catalog.records[id] != nil else {
                    return .failure("focus: no window has id \(id)")
                }
                return answer(engine.focusWindow(id), request.command)
            }

        case "close":
            engine.closeFocusedWindow()
            return .success()

        case "workspace":
            guard let first = args.first else { return .failure("workspace requires next|prev|N") }
            var monitorID: MonitorId?
            if args.count > 1 {
                guard args.count == 3, args[1] == "--monitor", let parsed = MonitorId(args[2]) else {
                    return .failure("workspace: expected [--monitor DISPLAY_ID]")
                }
                monitorID = parsed
            }
            if let stale = staleDisplay(monitorID, request.command) { return stale }
            switch first {
            case "next":
                return answer(engine.switchToWorkspace(target: .next, monitorID: monitorID), request.command)
            case "prev", "previous":
                return answer(engine.switchToWorkspace(target: .previous, monitorID: monitorID), request.command)
            default:
                guard let id = Int(first), id >= 1 else {
                    return .failure("workspace: expected next|prev|N (N >= 1), got `\(first)`")
                }
                return answer(engine.switchToWorkspace(target: .id(id), monitorID: monitorID), request.command)
            }

        case "move":
            guard let first = args.first else { return .failure("move requires a direction") }
            switch first {
            case "left":
                engine.moveWindow(direction: .left)
            case "right":
                engine.moveWindow(direction: .right)
            case "up":
                engine.moveWindow(direction: .up)
            case "down":
                engine.moveWindow(direction: .down)
            default:
                return .failure("move: unknown direction `\(first)`")
            }
            return .success()

        case "move-node-to-workspace":
            guard let first = args.first else {
                return .failure("move-node-to-workspace requires N|next|prev")
            }
            let follow = args.contains("--follow")
            switch first {
            case "next":
                return answer(engine.moveNodeToWorkspace(target: .next, follow: follow), request.command)
            case "prev", "previous":
                return answer(engine.moveNodeToWorkspace(target: .previous, follow: follow), request.command)
            default:
                guard let id = Int(first), id >= 1 else {
                    return .failure("move-node-to-workspace: expected N (N >= 1)|next|prev, got `\(first)`")
                }
                return answer(engine.moveNodeToWorkspace(target: .id(id), follow: follow), request.command)
            }

        case "pan":
            guard let first = args.first else { return .failure("pan requires +N or -N") }
            guard (first.hasPrefix("+") || first.hasPrefix("-")),
                let steps = Int(first.dropFirst()), steps > 0
            else {
                return .failure("pan requires +N or -N (e.g. +1, -2)")
            }
            let monitorID = engine.inputMonitorID()
            return answer(
                engine.pan(
                    monitorID: monitorID,
                    direction: first.hasPrefix("+") ? 1 : -1,
                    steps: steps
                ),
                request.command
            )
        case "columns":
            guard !args.isEmpty else { return .failure("columns requires 2|3|4|next|prev") }
            var monitorID: MonitorId?
            var targetArgs = args
            if let flagIndex = args.firstIndex(of: "--monitor") {
                guard args.count == flagIndex + 2, let parsed = MonitorId(args[flagIndex + 1]) else {
                    return .failure("columns: expected [--monitor DISPLAY_ID]")
                }
                monitorID = parsed
                targetArgs = Array(args[0..<flagIndex])
            }
            if let stale = staleDisplay(monitorID, request.command) { return stale }
            guard let target = targetArgs.first else { return .failure("columns requires 2|3|4|next|prev") }
            switch target {
            case "next":
                return answer(engine.setColumns(.next, monitorID: monitorID), request.command)
            case "prev", "previous":
                return answer(engine.setColumns(.previous, monitorID: monitorID), request.command)
            default:
                guard let count = Int(target), (2...4).contains(count) else {
                    return .failure("columns: expected 2|3|4|next|prev, got `\(target)`")
                }
                return answer(engine.setColumns(.count(count), monitorID: monitorID), request.command)
            }

        case "grid":
            var monitorID: MonitorId?
            var targetArgs = args
            if let flagIndex = args.firstIndex(of: "--monitor") {
                guard args.count == flagIndex + 2, let parsed = MonitorId(args[flagIndex + 1]) else {
                    return .failure("grid: expected [--monitor DISPLAY_ID]")
                }
                monitorID = parsed
                targetArgs = Array(args[0..<flagIndex])
            }
            if let stale = staleDisplay(monitorID, request.command) { return stale }
            guard let target = Engine.GridTarget.parse(targetArgs) else {
                return .failure("grid: expected on|off|toggle")
            }
            return answer(engine.setGrid(target, monitorID: monitorID), request.command)

        case "panel":
            let action = args.first ?? "toggle"
            switch action {
            case "on":
                engine.setPanel(.on)
            case "off":
                engine.setPanel(.off)
            case "toggle":
                engine.setPanel(.toggle)
            case "next":
                engine.cyclePanel(1)
            case "prev", "previous":
                engine.cyclePanel(-1)
            default:
                return .failure("panel: expected toggle|on|off|next|prev, got `\(action)`")
            }
            return .success()

        case "overview":
            let action = args.first ?? "toggle"
            let opening = action == "on" || (action == "toggle" && !overlay.isOpen)
            if opening, !CaptureManager.requestAuthorization() {
                PermissionBroker.presentGrantFlow(for: .screenRecording)
                return .failure(
                    "overview requires Screen Recording permission; \(PermissionBroker.line(for: .screenRecording))"
                        + " (the pane and the app are open in Finder); retry once it is on"
                )
            }
            switch action {
            case "on":
                overlay.open()
            case "off":
                overlay.close()
            case "toggle":
                overlay.toggle()
            default:
                return .failure("overview: expected toggle|on|off, got `\(action)`")
            }
            return .success()

        case "prepare-restart":
            handoverRequested = engine.prepareHandover()
            return handoverRequested
                ? .success("state on disk; handing over")
                : .failure("prepare-restart: could not persist state")

        case "reload-config":
            let load: ConfigLoad
            do {
                load = try Config.load(path: configPath)
            } catch {
                return .failure("reload-config: \(error)")
            }
            engine.reloadConfig(load.config)
            let binds = KeyBindings.resolve(load.binds, pluginCommands: engine.commands.names)
            input.keyMap = KeyMap(user: binds.table, plugins: engine.chords)
            for index in plugins.indices {
                let settings = load.settings(for: plugins[index].name)
                plugins[index].plugin.reload(
                    context: PluginContext(
                        config: load.config, host: plugins[index].host, settings: settings,
                        stateDirectory: PluginContext.stateDirectory(for: plugins[index].name)
                    )
                )
                plugins[index].settings = settings
            }
            noteConfigIssues(
                load.issues + load.unclaimedSections(plugins: pluginNames) + settingsReports + binds.issues
            )
            refreshSidePanelButton()
            return .success()

        default:
            return .failure("unknown command `\(request.command)`")
        }
    }
}

private func redirectStderrToFile() {
    let directory = NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview"
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    let path = directory + "/daemon.log"
    let cap = 4 << 20
    let mode: String
    if let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int, size >= cap {
        mode = "w"
    } else {
        mode = "a"
    }
    freopen(path, mode, stderr)
}

private func startDaemonLogCapWatch() {
    let path = NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview/daemon.log"
    let cap = 4 << 20
    let timer = Timer(timeInterval: 60, repeats: true) { _ in
        if let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int,
            size >= cap
        {
            freopen(path, "w", stderr)
        }
    }
    RunLoop.main.add(timer, forMode: .common)
}


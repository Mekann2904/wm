import Cocoa
import WmCore
import WmDarwin
import WmKernel

package enum DaemonMain {

    static func run(
        configPath: String,
        lockPath: String,
        plugins: [(name: String, daemon: (any WmPlugin.Type)?, bar: (any BarPlugin.Type)?)]
    ) {
        redirectStderrToFile()
        startDaemonLogCapWatch()
        PermissionHost.install()

        guard SingleInstance.becomePrimaryIfFree(lockPath: lockPath) else {
            FileHandle.standardError.write(
                Data("[wm] primary daemon already running; exiting\n".utf8)
            )
            exit(0)
        }

        let load = ConfigLoad.open(configPath)

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let delegate = DaemonDelegate(load: load, configPath: configPath, plugins: plugins)
        app.delegate = delegate

        var retainedSignalSources: [DispatchSourceSignal] = []
        for sig in [SIGTERM, SIGHUP, SIGINT] {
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

    package static func halves(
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

package final class DaemonDelegate: NSObject, NSApplicationDelegate {
    package let engine: Engine
    let server: Ipc.Server
    package var plugins: [(name: String, plugin: any WmPlugin, settings: PluginSettings, host: PluginHostHandle)]
    package var configIssues = ConfigIssueReport()

    let configPath: String
    let pluginNames: [String]
    let commands: CommandRegistry
    package let input = InputController()
    private var shuttingDown = false
    /// Whether the engine started and the plugins did: a launch that failed before then shuts
    /// down without the restore, the save and the stops.
    private let gameFocus = GameFocus()
    private var engineStarted = false
    private var pluginsStarted = false

    package final class HandlerBox {
        package var handler: ((Ipc.Request, @escaping (Ipc.Response) -> Void) -> Void)?
    }

    package let handlerBox = HandlerBox()

    package init(
        load: ConfigLoad,
        configPath: String,
        plugins installed: [(name: String, daemon: (any WmPlugin.Type)?, bar: (any BarPlugin.Type)?)] = [],
        ports: KernelPorts = KernelPorts(
            platform: DarwinPlatform(), writer: DarwinWindowWriter(), pictures: DarwinPictures(),
            watch: WindowObserver()),
        monitors: [MonitorInfo]? = nil
    ) {
        let config = load.config
        let engine = Engine(ports: ports, config: config, monitors: monitors)
        self.engine = engine
        engine.input = input
        self.configPath = configPath
        let box = handlerBox
        server = Ipc.Server { request, respond in
            box.handler?(request, respond) ?? respond(.failure("daemon not ready"))
        }
        let halves = DaemonMain.halves(installed)
        pluginNames = halves.names
        commands = CommandRegistry(
            halves.daemon.map { (name: $0.name, daemon: $0.type) },
            report: { refusePluginRegistration($0.line) }
        )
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
        let review = ConfigurationReview.review(
            load, linked: halves.names, settings: plugins.map(\.settings), registry: commands
        )
        input.keyMap = KeyMap(user: review.binds.table, plugins: engine.chords)
        input.holds = engine.holds
        noteConfigIssues(review.issues)
        input.overviewLinked = engine.overlay != nil
    }

    func noteConfigIssues(_ issues: [ConfigIssue]) {
        let ordered = ConfigIssueReport.ordered(issues)
        configIssues = ConfigIssueReport(ordered)
        for issue in ordered {
            Trace.log("config: \(issue)")
            FileHandle.standardError.write(Data("[wm] config: \(issue)\n".utf8))
        }
    }

    package func applicationDidFinishLaunching(_ notification: Notification) {
        guard engine.start(promptForAccessibility: false) else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                NSApp.terminate(nil)
            }
            return
        }

        engineStarted = true
        guard server.start() else {
            FileHandle.standardError.write(
                Data("[wm] cannot listen on \(Ipc.socketPath); exiting\n".utf8)
            )
            NSApp.terminate(nil)
            return
        }

        input.start(engine: engine) { [weak self] request in
            // A command run on the callback holds the event it rode in on, and the system disables
            // a tap held too long.
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.shuttingDown else { return }
                let response = self.perform(request)
                if !response.ok {
                    FileHandle.standardError.write(
                        Data("[wm] chord \(request.command) \(request.args.joined(separator: " ")) failed: \(response.error ?? "unknown")\n".utf8)
                    )
                }
            }
        }

        for installed in plugins {
            installed.plugin.start()
        }
        pluginsStarted = true

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self, !self.shuttingDown else { return }
            self.plugins.forEach { $0.plugin.prewarm() }
        }

        FileHandle.standardError.write(
            Data("[wm] daemon ready on \(Ipc.socketPath)\n".utf8)
        )
    }

    package func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        shutDown(handover: false) { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    package func shutDown(handover: Bool, then finish: @escaping () -> Void) {
        guard !shuttingDown else { return }
        shuttingDown = true
        stopServices()
        // Release is read here, after every service stopped and before the drain forces the streams:
        // the counts say what the stops left behind.
        let left = engine.registrationCounts
        FileHandle.standardError.write(
            Data("[wm] stopped: observers=\(left.observers) streams=\(left.streams)\n".utf8)
        )
        if let leak = left.leakLine {
            FileHandle.standardError.write(Data((leak + "\n").utf8))
        }
        // A daemon whose engine never started has no state to save, no window it placed to
        // restore and no plugin it started to stop: it saves an empty state over the user's.
        if !handover && engineStarted {
            engine.shutdownRestore()
            engine.waitForWrites()
        }
        engine.pictures.drain { drained in
            Trace.log(drained ? "overview capture drained before exit" : "overview capture drain timed out")
            finish()
        }
    }

    private func stopServices() {
        engine.stopObservation()
        engine.captureRegionRestoration()
        input.stop()
        server.stop()
        // The plugins that never started have nothing to stop.
        if pluginsStarted { stopPlugins() }
    }

    /// Stops every plugin, the last built first, and ends its registrations: nothing the
    /// kernel does after this point asks a plugin that stopped. The shutdown restore of the
    /// region's windows runs from the plan captured above.
    package func stopPlugins() {
        for installed in plugins.reversed() {
            installed.plugin.stop()
            installed.host.resign()
        }
    }


    private func handle(_ request: Ipc.Request, respond: @escaping (Ipc.Response) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.shuttingDown else { return Self.deliver(.failure("daemon stopping"), to: respond) }
            if let command = self.commands.command(named: request.command),
               let answersLater = command.spec.answersLater {
                guard let plugin = self.plugins.first(where: { $0.name == command.owner }) else {
                    return Self.deliver(.failure("\(request.command): no plugin owns this command"), to: respond)
                }
                answersLater(plugin.plugin, request.args) { response in
                    guard !plugin.host.isResigned else {
                        return Self.deliver(.failure("\(request.command): plugin stopped"), to: respond)
                    }
                    Self.deliver(response, to: respond)
                }
                return
            }
            let (response, handover) = self.performIPC(request)
            if handover {
                self.shutDown(handover: true) {
                    Self.deliver(response, to: respond) { exit(0) }
                }
            } else {
                Self.deliver(response, to: respond)
            }
        }
    }

    /// A reply leaves from a background concurrent queue. A client that reads late holds the socket
    /// for the send timeout per buffer, and the main thread runs the event tap and every glide.
    private static let replyQueue = DispatchQueue(
        label: "wm.ipc.reply", qos: .userInitiated, attributes: .concurrent
    )

    private static func deliver(
        _ response: Ipc.Response, to respond: @escaping (Ipc.Response) -> Void, then after: @escaping () -> Void = {}
    ) {
        replyQueue.async {
            respond(response)
            after()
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

    package func performIPC(_ request: Ipc.Request) -> (response: Ipc.Response, handover: Bool) {
        let response = perform(request)
        return (response, response.ok && request.command == CoreCommand.prepareRestart.rawValue)
    }

    package func perform(_ request: Ipc.Request) -> Ipc.Response {
        let args = request.args
        if let refusal = commands.refusal(for: [request.command] + args) {
            return .failure("\(request.command) \(refusal)")
        }
        if let command = commands.command(named: request.command) {
            guard let plugin = plugins.first(where: { $0.name == command.owner }) else {
                return .failure("\(request.command): no plugin owns this command")
            }
            return command.spec.run(plugin.plugin, command.spec.arguments.accepted(args))
        }
        switch CoreCommand(rawValue: request.command) {
        case .status:
            return .success(engine.statusJSON(configIssues: configIssues))

        case .focus:
            guard let first = args.first else { return .failure("focus requires a direction, game or window id") }
            guard args.count == 1 else { return .failure("focus: expected <left|right|up|down|game|window-id>") }
            switch first {
            case "game":
                guard !engine.platform.sessionIsBlind else { return .failure("focus game: session unavailable") }
                let previous = engine.focusedWindowID.flatMap { engine.catalog.records[$0] }
                return gameFocus.toggle(previous: previous) { id, pid in
                    guard let record = engine.catalog.records[id], record.pid == pid,
                        engine.canPublish(record) else { return nil }
                    return answer(engine.focusWindow(id), request.command)
                }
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

        case .close:
            engine.closeFocusedWindow()
            return .success()

        case .workspace:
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

        case .move:
            guard let first = args.first else { return .failure("move requires a direction") }
            guard args.count == 1 else { return .failure("move: expected <left|right|up|down>") }
            switch first {
            case "left":
                return answer(engine.moveWindow(direction: .left), request.command)
            case "right":
                return answer(engine.moveWindow(direction: .right), request.command)
            case "up":
                return answer(engine.moveWindow(direction: .up), request.command)
            case "down":
                return answer(engine.moveWindow(direction: .down), request.command)
            default:
                return .failure("move: unknown direction `\(first)`")
            }

        case .moveNodeToWorkspace:
            guard let first = args.first else {
                return .failure("move-node-to-workspace requires N|next|prev")
            }
            guard args.count == 1 || (args.count == 2 && args[1] == "--follow") else {
                return .failure("move-node-to-workspace: expected N (N >= 1)|next|prev [--follow]")
            }
            let follow = args.count == 2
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

        case .pan:
            guard let first = args.first else { return .failure("pan requires +N or -N") }
            guard args.count == 1,
                (first.hasPrefix("+") || first.hasPrefix("-")),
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
        case .columns:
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
            guard targetArgs.count == 1, let target = targetArgs.first else {
                return .failure("columns requires 2|3|4|next|prev")
            }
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

        case .grid:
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

        case .prepareRestart:
            return engine.prepareHandover()
                ? .success("state on disk; handing over")
                : .failure("prepare-restart: could not persist state")

        case .reloadConfig:
            let load: ConfigLoad
            do {
                load = try Config.load(path: configPath)
            } catch {
                return .failure("reload-config: \(error)")
            }
            let settings = engine.reload(load, plugins: plugins.map { (name: $0.name, plugin: $0.plugin, host: $0.host) })
            for (index, cursor) in settings.enumerated() {
                plugins[index].settings = cursor
            }
            let review = ConfigurationReview.review(
                load, linked: pluginNames, settings: plugins.map(\.settings), registry: commands
            )
            input.keyMap = KeyMap(user: review.binds.table, plugins: engine.chords)
            noteConfigIssues(review.issues)
            return .success()

        case nil:
            return .failure("unknown command `\(request.command)`")
        }
    }
}

private func redirectStderrToFile() {
    let directory = NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview"
    try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    let path = directory + "/daemon.log"
    let cap = 4 << 20
    freopen(path, "a", stderr)
    truncateStderrLog(at: path, cap: cap)
}

/// The cap empties the log in place. freopen closed descriptor 2 for a moment, and a write in
/// that moment raised a bad-descriptor exception the process cannot catch, while a descriptor
/// taken by another thread in it moved stderr for good. Descriptor 2 stays append-only, so the
/// next line starts at the beginning of the emptied file. Only the log itself is emptied: when
/// the redirect failed, descriptor 2 is closed or taken, and whatever holds it is left alone.
private func truncateStderrLog(at path: String, cap: Int) {
    guard let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int, size >= cap,
        descriptor(STDERR_FILENO, isFileAt: path)
    else { return }
    _ = ftruncate(STDERR_FILENO, 0)
}

private func descriptor(_ fd: Int32, isFileAt path: String) -> Bool {
    var ofDescriptor = stat(), ofPath = stat()
    guard fstat(fd, &ofDescriptor) == 0, stat(path, &ofPath) == 0 else { return false }
    return ofDescriptor.st_ino == ofPath.st_ino && ofDescriptor.st_dev == ofPath.st_dev
}

private func startDaemonLogCapWatch() {
    let path = NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview/daemon.log"
    let cap = 4 << 20
    let timer = Timer(timeInterval: 60, repeats: true) { _ in
        truncateStderrLog(at: path, cap: cap)
    }
    timer.tolerance = 10
    RunLoop.main.add(timer, forMode: .common)
}


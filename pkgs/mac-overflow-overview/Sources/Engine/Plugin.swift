import Foundation

public protocol OverflowPlugin: AnyObject {
    init(context: PluginContext)
    static var commands: [PluginCommandSpec] { get }
    func start()
    func stop()
    func prewarm()
    func reload(config: Config, monitors: [MonitorInfo])
}

public extension OverflowPlugin {
    static var commands: [PluginCommandSpec] { [] }

    static func make(
        _ usage: String,
        on _: Self.Type,
        _ run: @escaping (Self, [String]) -> Ipc.Response
    ) -> PluginCommandSpec {
        PluginCommandSpec(usage: usage) { plugin, arguments in
            guard let plugin = plugin as? Self else {
                return .failure("\(usage): plugin mismatch")
            }
            return run(plugin, arguments)
        }
    }

    func stop() {}
    func prewarm() {}
    func reload(config: Config, monitors: [MonitorInfo]) {}
}

public struct PluginCommandSpec {
    public let usage: String
    public var name: String { usage.split(separator: " ").first.map(String.init) ?? usage }
    public let run: (any OverflowPlugin, [String]) -> Ipc.Response

    public init(usage: String, run: @escaping (any OverflowPlugin, [String]) -> Ipc.Response) {
        self.usage = usage
        self.run = run
    }
}

public struct PluginEvents {
    public let panelChanged: Observers
    public let freshKittyLaunch: Observers
    public let backgroundChanged: ObserversOf<URL>

    public init(
        panelChanged: Observers,
        freshKittyLaunch: Observers,
        backgroundChanged: ObserversOf<URL>
    ) {
        self.panelChanged = panelChanged
        self.freshKittyLaunch = freshKittyLaunch
        self.backgroundChanged = backgroundChanged
    }
}

public struct PluginContext {
    public let config: Config
    public let events: PluginEvents
    public let host: any PluginHost

    public init(config: Config, events: PluginEvents, host: any PluginHost) {
        self.config = config
        self.events = events
        self.host = host
    }
}

public protocol PluginHost: AnyObject {
    var monitors: [MonitorInfo] { get }
    var focusedWindowID: WindowId? { get }
    func claim(layoutExtension: any LayoutExtension) -> Bool
    func claim(inputExtension: any InputExtension) -> Bool
    @discardableResult func add(command: PluginCommandSpec) -> Bool
    func setOverlayRetreat(on: Bool, monitorID: MonitorId)
    func noteWallpaperApplied(_ url: URL)
}

public protocol LayoutExtension: AnyObject {
    func expectsNewcomer(_ record: WindowRecord) -> Bool
    func interactionFrame() -> Box?
    func overlayDismissed()
}

public protocol InputExtension: AnyObject {
    func holdsFocus() -> Bool
    func releaseFocusHold()
}

public final class PluginCommands {
    private var specs: [String: PluginCommandSpec] = [:]

    public init() {}

    @discardableResult public func add(_ command: PluginCommandSpec) -> Bool {
        guard specs[command.name] == nil else { return false }
        specs[command.name] = command
        return true
    }

    public func command(named name: String) -> PluginCommandSpec? {
        specs[name]
    }
}

extension Engine: PluginHost {
    public var monitors: [MonitorInfo] { store.monitors }

    public func claim(layoutExtension entry: any LayoutExtension) -> Bool {
        guard layoutExtension == nil else { return false }
        layoutExtension = entry
        return true
    }

    public func claim(inputExtension entry: any InputExtension) -> Bool {
        guard inputExtension == nil else { return false }
        inputExtension = entry
        return true
    }

    @discardableResult public func add(command: PluginCommandSpec) -> Bool {
        commands.add(command)
    }

    public func noteWallpaperApplied(_ url: URL) {
        backgroundChanged.send(url)
    }
}

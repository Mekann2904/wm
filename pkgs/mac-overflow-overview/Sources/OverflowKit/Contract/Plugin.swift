import Foundation

public protocol OverflowPlugin: AnyObject {
    init(context: PluginContext)
    static var commands: [PluginCommandSpec] { get }
    func start()
    func stop()
    func prewarm()
    func reload(context: PluginContext)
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
    func reload(context: PluginContext) {}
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
    public let desktopImageChanged: ObserversOf<URL>

    public init(
        panelChanged: Observers,
        freshKittyLaunch: Observers,
        desktopImageChanged: ObserversOf<URL>
    ) {
        self.panelChanged = panelChanged
        self.freshKittyLaunch = freshKittyLaunch
        self.desktopImageChanged = desktopImageChanged
    }
}

public struct PluginContext {
    public let config: Config
    public let events: PluginEvents
    public let host: any PluginHost
    public let settings: PluginSettings

    public init(config: Config, events: PluginEvents, host: any PluginHost, settings: PluginSettings) {
        self.config = config
        self.events = events
        self.host = host
        self.settings = settings
    }
}

public protocol PluginHost: AnyObject {
    var monitors: [MonitorInfo] { get }
    var focusedWindowID: WindowId? { get }
    var records: [WindowId: WindowRecord] { get }
    func workspaces(for monitor: MonitorId) -> [Workspace]
    func activeWorkspace(for monitor: MonitorId) -> Workspace?
    func claim(layoutExtension: any LayoutExtension) -> Bool
    func claim(inputExtension: any InputExtension) -> Bool
    @discardableResult func add(chord: PluginChordSpec) -> Bool
    func applyFrame(_ id: WindowId, _ frame: Box, on monitor: MonitorId?, forceSize: Bool)
    func parkFrame(for record: WindowRecord, monitor: MonitorInfo, corner: ParkCorner?) -> Box
    func parkFrame(windowSize: (width: Double, height: Double), monitor: MonitorInfo, corner: ParkCorner?) -> Box
    func zenArea(for monitor: MonitorInfo) -> Box
    func isPanelWindow(_ id: WindowId) -> Bool
    @discardableResult func claimFloatingWindow(_ id: WindowId) -> Bool
    func releaseFloatingWindow(_ id: WindowId)
    func isFloatingWindow(_ id: WindowId) -> Bool
    func detachOwnedWindow(_ record: WindowRecord)
    func releaseOwnedWindow(_ id: WindowId)
    @discardableResult func setZen(on: Bool) -> Bool
    func setOverlayRetreat(on: Bool, monitorID: MonitorId)
    func refreshDesktopImage()
}


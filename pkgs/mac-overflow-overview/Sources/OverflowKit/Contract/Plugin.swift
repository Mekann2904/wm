import AppKit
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
    public let answersLater: ((any OverflowPlugin, [String], @escaping (Ipc.Response) -> Void) -> Void)?

    public init(usage: String, run: @escaping (any OverflowPlugin, [String]) -> Ipc.Response) {
        self.usage = usage
        self.run = run
        answersLater = nil
    }

    public init(
        usage: String,
        answersLater: @escaping (any OverflowPlugin, [String], @escaping (Ipc.Response) -> Void) -> Void
    ) {
        self.usage = usage
        run = { plugin, arguments in
            answersLater(plugin, arguments) { _ in }
            return .failure("\(usage) answers only a request, not a key")
        }
        self.answersLater = answersLater
    }
}

public struct PluginContext {
    public let config: Config
    public let host: any PluginHost
    public let settings: PluginSettings
    /// The directory the plugin owns for the state it persists itself; `PluginState` keeps its file in it.
    public let stateDirectory: URL

    public init(config: Config, host: any PluginHost, settings: PluginSettings, stateDirectory: URL) {
        self.config = config
        self.host = host
        self.settings = settings
        self.stateDirectory = stateDirectory
    }

    /// `<Application Support>/mac-overflow-overview/plugins/<plugin>`; the daemon passes it for the plugin's public name.
    public static func stateDirectory(for plugin: String) -> URL {
        URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/mac-overflow-overview/plugins/\(plugin)", isDirectory: true)
    }
}

public protocol PluginHost: AnyObject {
    var monitors: [MonitorInfo] { get }
    var windowDecorations: any WindowDecorationObservation { get }
    var focusedWindowID: WindowId? { get }
    var records: [WindowId: WindowRecord] { get }
    func workspaces(for monitor: MonitorId) -> [Workspace]
    func activeWorkspace(for monitor: MonitorId) -> Workspace?
    func claim(layoutExtension: any LayoutExtension) -> Bool
    func claim(inputExtension: any InputExtension) -> Bool
    func claim(transitionExtension: any TransitionExtension) -> Bool
    /// Registers a layout override provider for the plugin; false outside the plugin's construction.
    @discardableResult func add(layoutOverride: any LayoutOverride) -> Bool
    /// The effective pin of the workspace at `index` on `monitor`, nil when the columns rule alone.
    func layoutPin(monitor: MonitorId, workspaceIndex: Int) -> LayoutPin?
    /// The frame the effective pin of the workspace takes on screen.
    func layoutPinFrame(monitor: MonitorId, workspaceIndex: Int) -> Box?
    @discardableResult func add(chord: PluginChordSpec) -> Bool
    @discardableResult func add(optionTap: PluginTapSpec) -> Bool
    @discardableResult func add(hold: PluginHoldSpec) -> Bool
    @discardableResult func add(pointer: PluginPointerSpec) -> Bool
    func applyFrame(_ id: WindowId, _ frame: Box, on monitor: MonitorId?, forceSize: Bool)
    func dispatchFrame(_ id: WindowId, _ frame: Box, on monitor: MonitorId) -> Bool
    func parkFrame(for record: WindowRecord, monitor: MonitorInfo, corner: ParkCorner?) -> Box
    func parkFrame(windowSize: (width: Double, height: Double), monitor: MonitorInfo, corner: ParkCorner?) -> Box
    func zenArea(for monitor: MonitorInfo) -> Box
    func isPanelWindow(_ id: WindowId) -> Bool
    func desktopImage(for screen: NSScreen) -> CGImage?
    @discardableResult func claimFloatingWindow(_ id: WindowId) -> Bool
    func releaseFloatingWindow(_ id: WindowId)
    func isFloatingWindow(_ id: WindowId) -> Bool
    func detachOwnedWindow(_ record: WindowRecord)
    func releaseOwnedWindow(_ id: WindowId)
    @discardableResult func setZen(on: Bool) -> Bool
    func setOverlayRetreat(on: Bool, monitorID: MonitorId)
}


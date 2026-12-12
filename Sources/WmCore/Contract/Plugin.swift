import AppKit
import Foundation

public protocol WmPlugin: AnyObject {
    init(context: PluginContext)
    static var commands: [PluginCommandSpec] { get }
    func start()
    func stop()
    func prewarm()
    func reload(context: PluginContext)
}

public extension WmPlugin {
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
    /// How many words follow the name. The daemon judges every request under the rule, from a
    /// command line, a bind, a chord or a socket client alike: one that breaks it is refused
    /// before the command runs, and one that leaves out the word of `oneWord` carries it, so a
    /// command runs with words that follow its rule.
    public let arguments: CommandArguments
    public let run: (any WmPlugin, [String]) -> Ipc.Response
    public let answersLater: ((any WmPlugin, [String], @escaping (Ipc.Response) -> Void) -> Void)?

    /// A command that takes any words and judges them itself.
    public init(usage: String, run: @escaping (any WmPlugin, [String]) -> Ipc.Response) {
        self.init(usage: usage, arguments: .manyWords, run: run)
    }

    public init(
        usage: String, arguments: CommandArguments, run: @escaping (any WmPlugin, [String]) -> Ipc.Response
    ) {
        self.usage = usage
        self.arguments = arguments
        self.run = run
        answersLater = nil
    }

    public init(
        usage: String,
        answersLater: @escaping (any WmPlugin, [String], @escaping (Ipc.Response) -> Void) -> Void
    ) {
        self.usage = usage
        arguments = .manyWords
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

    /// `~/Library/Application Support/mac-overflow-overview/plugins/<plugin>`; the daemon passes it for the plugin's public name.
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
    /// Each claim takes its extension for the plugin and answers false outside the plugin's
    /// construction or when another plugin holds the extension. Every claim ends when the
    /// daemon stops the plugin.
    func claim(layoutExtension: any LayoutExtension) -> Bool
    func claim(inputExtension: any InputExtension) -> Bool
    func claim(transitionExtension: any TransitionExtension) -> Bool
    /// Claims the overview for the plugin: the kernel asks `outlet` from then on, and the
    /// plugin reads and asks the kernel through the source the claim answers. The source's
    /// asks are refused once the claim ended. Nil when another plugin holds the overview.
    func claim(overview outlet: any OverviewPresenting) -> (any OverviewSource)?
    /// Claims the reserved region for the owner `make` builds with the source the plugin reads
    /// and asks the kernel through. The region is vacant until a plugin claims it, and again
    /// once the claim ended. Nil when another plugin holds the region or outside the plugin's
    /// construction, and nothing is built.
    func claim<Owner: RegionExtension>(region make: (any RegionSource) -> Owner) -> Owner?
    /// The same claim for an owner that exists before its source does; answers the source.
    func claim(region owner: any RegionExtension) -> (any RegionSource)?
    /// Registers a layout override provider for the plugin; false outside the plugin's construction.
    @discardableResult func add(layoutOverride: any LayoutOverride) -> Bool
    /// The effective pin of the workspace at `index` on `monitor`, nil when the columns rule alone.
    func layoutPin(monitor: MonitorId, workspaceIndex: Int) -> LayoutPin?
    /// `fullscreen` reached the effective pin of the workspace; false when there is none.
    @discardableResult func setLayoutPinFill(_ action: FillAction, monitor: MonitorId, workspaceIndex: Int) -> Bool
    /// Ends every pin in the workspace except the caller's own (a plugin taking the workspace over).
    @discardableResult func displaceLayoutPins(monitor: MonitorId, workspaceIndex: Int) -> Bool
    /// Ends every pin in the workspace, whoever owns it.
    @discardableResult func releaseLayoutPins(monitor: MonitorId, workspaceIndex: Int) -> Bool
    /// The monitor and workspace index when a workspace holds `window` as a layout member, a column
    /// or, while its grid is off, a float; nil otherwise.
    func assignment(of window: WindowId) -> (monitor: MonitorId, index: Int)?
    /// The native Space the monitor shows, nil when the session has none.
    func spaceID(for monitor: MonitorId) -> Int?
    /// Moves the input focus to the window the pointer is on before a command acts on the focused window.
    func alignInputFocusToPointer()
    /// The pointer in the engine's screen coordinates, nil when it cannot be read.
    func pointerLocation() -> Point?
    /// Records a user's input on the monitor and relayouts it with the build's transitions.
    func relayout(monitor: MonitorId)
    /// Asks the engine to focus `window` as a command would; false when it was refused.
    @discardableResult func requestFocus(_ window: WindowId) -> Bool
    /// The monitor whose reserved region shows `window` or contains `point`, nil when neither.
    func reservedRegionMonitor(window: WindowId?, at point: Point?) -> MonitorId?
    /// `fullscreen` reached the reserved region on `monitor`: it covers the whole tiling area or returns to its dock.
    func setReservedRegionFill(_ action: FillAction, on monitor: MonitorId)
    @discardableResult func add(chord: PluginChordSpec) -> Bool
    @discardableResult func add(optionTap: PluginTapSpec) -> Bool
    @discardableResult func add(hold: PluginHoldSpec) -> Bool
    /// Where a window of the size parks on `monitor`; a plugin that places a window before it
    /// can claim one asks with the size it will have.
    func parkFrame(windowSize: (width: Double, height: Double), monitor: MonitorInfo, corner: ParkCorner?) -> Box
    /// The monitor a command acts on: the focused window's, else the first.
    func focusedMonitor() -> MonitorId?
    /// The index of the monitor's active workspace in `workspaces(for:)`.
    func activeWorkspaceIndex(for monitor: MonitorId) -> Int?
    /// Ends every solitary pin on every workspace of every monitor and relayouts the
    /// monitors whose active workspace held one; true when something ended.
    @discardableResult func releaseSolitaryLayoutPins() -> Bool
    /// Closes the reserved region on the monitor (the side panel's dock).
    func dismissReservedRegion(on monitor: MonitorId)
    func isPanelWindow(_ id: WindowId) -> Bool
    /// Adds a body the kernel calls with every change of a dragged window's landing slot,
    /// and with nil when the pointer judges none or the drag is over. A plugin that draws
    /// feedback adds its body in `start`. A plugin has one observation: a new one ends the
    /// previous, `end()` ends it early, and the daemon's stop ends it.
    @discardableResult func observeDropTargets(_ body: @escaping (DropTarget?) -> Void) -> DropObservation
    func desktopImage(for screen: NSScreen) -> CGImage?
    /// Claims `id` as a floating window of the plugin, at any time, and answers the window
    /// with its frame writes; the kernel knows the id before or after the claim. Nil once the
    /// plugin stopped and for the plugin that holds the transition extension, whose frames go
    /// through its operations alone. A second claim of a window the plugin holds answers the
    /// same window.
    @discardableResult func claimFloatingWindow(_ id: WindowId) -> OwnedWindow?
    /// Ends the plugin's claim of `id`; the window it answered ends with it.
    func releaseFloatingWindow(_ id: WindowId)
    func setOverlayRetreat(on: Bool, monitorID: MonitorId)
}


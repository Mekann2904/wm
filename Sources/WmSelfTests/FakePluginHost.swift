import AppKit
import ApplicationServices
import Foundation
import WmCore

/// A `PluginHost` a plugin's self-test drives by hand: every registry keeps
/// what was added, every command records what it was asked, and the pin
/// resolves the way the engine resolves it (the live pin of the highest
/// precedence). Subclass it to answer a plugin's questions.
public class FakePluginHost: PluginHost {
    public final class Decorations: WindowDecorationObservation {
        public var snapshot = WindowDecorationSnapshot()
        public var parked: (Box) -> Bool = { _ in false }
        public func facts(for id: WindowId?) -> WindowDecorationFacts { WindowDecorationFacts() }
        public func hoverTarget(at point: Point?) -> WindowId? { nil }
        public func windowFrame(_ id: WindowId) -> Box? { nil }
        public func isParked(_ frame: Box) -> Bool { parked(frame) }
        public func interactionFrame() -> Box? { nil }
        public func observe(_ handler: @escaping (WindowDecorationEvent) -> Void) {}
    }

    public var monitors: [MonitorInfo] = []
    public let decorations = Decorations()
    public var windowDecorations: any WindowDecorationObservation { decorations }
    public var focusedWindowID: WindowId?
    public var records: [WindowId: WindowRecord] = [:]
    public var workspacesByMonitor: [MonitorId: [Workspace]] = [:]
    public var spaceIDs: [MonitorId: Int] = [:]
    public var assignments: [WindowId: (monitor: MonitorId, index: Int)] = [:]
    public var pointer: Point?
    public var acceptedLayoutExtensions: [any LayoutExtension] = []
    public var acceptedInputExtensions: [any InputExtension] = []
    public var acceptedTransitionExtensions: [any TransitionExtension] = []
    public var acceptedOverviews: [any OverviewPresenting] = []
    /// The source a claim of the overview answers; nil refuses every claim.
    public var overviewSource: (any OverviewSource)?
    public var layoutOverrides: [any LayoutOverride] = []
    public var fills: [(action: FillAction, monitor: MonitorId, index: Int)] = []
    public var displaced: [(monitor: MonitorId, index: Int)] = []
    public var released: [(monitor: MonitorId, index: Int)] = []
    public var alignedInputFocus = false
    public var relayouts: [MonitorId] = []
    public var focusRequests: [WindowId] = []
    public var focusRefused: Set<WindowId> = []
    public var reservedRegionMonitor: MonitorId?
    public var reservedFills: [(action: FillAction, monitor: MonitorId)] = []
    public var chords: [PluginChordSpec] = []
    public var optionTaps: [PluginTapSpec] = []
    public var holds: [PluginHoldSpec] = []
    private var dropEntries: [(observation: DropObservation, body: (DropTarget?) -> Void)] = []
    /// The live drop bodies, as the kernel keeps them: one per plugin.
    public var dropTargetObservers: [(DropTarget?) -> Void] { dropEntries.map(\.body) }
    public var appliedFrames: [(id: WindowId, frame: Box, monitor: MonitorId?, forceSize: Bool)] = []
    public var dispatchedFrames: [(id: WindowId, frame: Box, monitor: MonitorId, forceSize: Bool)] = []
    public var floatingClaims: [WindowId] = []
    public var releasedFloating: [WindowId] = []
    public var detached: [WindowRecord] = []
    public var zenRequests: [Bool] = []
    public var overlayRetreats: [(on: Bool, monitor: MonitorId)] = []
    public var refusals: [String] = []

    public init() {}

    public var activeIndices: [MonitorId: Int] = [:]
    public var solitaryReleases: [MonitorId] = []
    public var dismissedRegions: [MonitorId] = []
    /// Monitors whose relayout the fake records on a solitary release (the active workspace held one).
    public var solitaryReleaseRelayouts: [MonitorId] = []

    public func workspaces(for monitor: MonitorId) -> [Workspace] { workspacesByMonitor[monitor] ?? [] }
    public func activeWorkspaceIndex(for monitor: MonitorId) -> Int? {
        let index = activeIndices[monitor] ?? 0
        return workspaces(for: monitor).indices.contains(index) ? index : nil
    }

    public func focusedMonitor() -> MonitorId? {
        focusedWindowID.flatMap { assignments[$0]?.monitor } ?? monitors.first?.id
    }

    @discardableResult public func releaseSolitaryLayoutPins() -> Bool {
        var ended = false
        for monitor in monitors {
            var republish = false
            let active = activeIndices[monitor.id] ?? 0
            for (index, workspace) in workspaces(for: monitor.id).enumerated() {
                for provider in layoutOverrides {
                    if let pin = provider.pin(in: workspace, monitor: monitor), pin.solitary {
                        provider.release(pin, in: workspace, monitor: monitor)
                        ended = true
                        if active == index { republish = true }
                    }
                }
            }
            if republish { solitaryReleaseRelayouts.append(monitor.id) }
        }
        if ended { solitaryReleases.append(0) }
        return ended
    }

    public func dismissReservedRegion(on monitor: MonitorId) { dismissedRegions.append(monitor) }

    public func claim(layoutExtension: any LayoutExtension) -> Bool {
        guard acceptedLayoutExtensions.isEmpty else { return false }
        acceptedLayoutExtensions.append(layoutExtension)
        return true
    }

    public func claim(inputExtension: any InputExtension) -> Bool {
        guard acceptedInputExtensions.isEmpty else { return false }
        acceptedInputExtensions.append(inputExtension)
        return true
    }

    public func claim(transitionExtension: any TransitionExtension) -> Bool {
        guard acceptedTransitionExtensions.isEmpty else { return false }
        acceptedTransitionExtensions.append(transitionExtension)
        return true
    }

    public func claim(overview outlet: any OverviewPresenting) -> (any OverviewSource)? {
        guard let source = overviewSource, acceptedOverviews.isEmpty else { return nil }
        acceptedOverviews.append(outlet)
        return source
    }

    /// The region source a test hands out; nil (refused) unless one was set.
    public var regionSource: (any RegionSource)?
    public private(set) var acceptedRegion: (any RegionExtension)?

    public func claim<Owner: RegionExtension>(region make: (any RegionSource) -> Owner) -> Owner? {
        guard let source = regionSource, acceptedRegion == nil else { return nil }
        let owner = make(source)
        acceptedRegion = owner
        return owner
    }

    public func claim(region owner: any RegionExtension) -> (any RegionSource)? {
        guard let source = regionSource, acceptedRegion == nil else { return nil }
        acceptedRegion = owner
        return source
    }

    @discardableResult public func add(layoutOverride provider: any LayoutOverride) -> Bool {
        guard !layoutOverrides.contains(where: { $0 === provider }) else { return false }
        layoutOverrides.append(provider)
        layoutOverrides.sort { $0.precedence > $1.precedence }
        exempt = provider
        return true
    }

    public func layoutPin(monitor: MonitorId, workspaceIndex: Int) -> LayoutPin? {
        let list = workspaces(for: monitor)
        guard list.indices.contains(workspaceIndex), let info = monitors.first(where: { $0.id == monitor }) else { return nil }
        for provider in layoutOverrides {
            if let pin = provider.pin(in: list[workspaceIndex], monitor: info) { return pin }
        }
        return nil
    }

    @discardableResult public func setLayoutPinFill(_ action: FillAction, monitor: MonitorId, workspaceIndex: Int) -> Bool {
        let list = workspaces(for: monitor)
        guard list.indices.contains(workspaceIndex), let info = monitors.first(where: { $0.id == monitor }) else { return false }
        for provider in layoutOverrides {
            if let pin = provider.pin(in: list[workspaceIndex], monitor: info) {
                fills.append((action, monitor, workspaceIndex))
                provider.setFill(action, for: pin, in: list[workspaceIndex], monitor: info)
                return true
            }
        }
        return false
    }

    @discardableResult public func displaceLayoutPins(monitor: MonitorId, workspaceIndex: Int) -> Bool {
        displaced.append((monitor, workspaceIndex))
        return release(monitor: monitor, workspaceIndex: workspaceIndex, except: exempt)
    }

    @discardableResult public func releaseLayoutPins(monitor: MonitorId, workspaceIndex: Int) -> Bool {
        released.append((monitor, workspaceIndex))
        return release(monitor: monitor, workspaceIndex: workspaceIndex, except: nil)
    }

    private func release(monitor: MonitorId, workspaceIndex: Int, except kept: (any LayoutOverride)?) -> Bool {
        let list = workspaces(for: monitor)
        guard list.indices.contains(workspaceIndex), let info = monitors.first(where: { $0.id == monitor }) else { return false }
        var released = false
        for provider in layoutOverrides where provider !== kept {
            if let pin = provider.pin(in: list[workspaceIndex], monitor: info) {
                provider.release(pin, in: list[workspaceIndex], monitor: info)
                released = true
            }
        }
        return released
    }

    /// The provider a displace keeps: the override added last (the plugin under test's own).
    public var exempt: (any LayoutOverride)?

    public func assignment(of window: WindowId) -> (monitor: MonitorId, index: Int)? { assignments[window] }
    public func spaceID(for monitor: MonitorId) -> Int? { spaceIDs[monitor] }
    public func alignInputFocusToPointer() { alignedInputFocus = true }
    public func pointerLocation() -> Point? { pointer }
    public func relayout(monitor: MonitorId) { relayouts.append(monitor) }

    @discardableResult public func requestFocus(_ window: WindowId) -> Bool {
        focusRequests.append(window)
        if focusRefused.contains(window) { return false }
        focusedWindowID = window
        return true
    }

    public func reservedRegionMonitor(window: WindowId?, at point: Point?) -> MonitorId? {
        window != nil || point != nil ? reservedRegionMonitor : nil
    }

    public func setReservedRegionFill(_ action: FillAction, on monitor: MonitorId) {
        reservedFills.append((action, monitor))
    }

    @discardableResult public func add(chord: PluginChordSpec) -> Bool { chords.append(chord); return true }
    @discardableResult public func add(optionTap: PluginTapSpec) -> Bool { optionTaps.append(optionTap); return true }
    @discardableResult public func add(hold: PluginHoldSpec) -> Bool { holds.append(hold); return true }

    @discardableResult public func observeDropTargets(_ body: @escaping (DropTarget?) -> Void) -> DropObservation {
        dropEntries.first?.observation.end()
        let observation = DropObservation()
        observation.ended = { [weak self, weak observation] in
            guard let self, let observation else { return }
            self.dropEntries.removeAll { $0.observation === observation }
        }
        dropEntries.append((observation, body))
        return observation
    }

    /// A suite's fake transition operation lands its frames here, as a kernel does through a host.
    public func applyFrame(_ id: WindowId, _ frame: Box, on monitor: MonitorId?, forceSize: Bool) {
        appliedFrames.append((id, frame, monitor, forceSize))
    }

    public func register(window id: WindowId, frame: Box, pid: pid_t = 111) {
        records[id] = WindowRecord(
            windowID: id,
            pid: pid,
            ownerName: "Test",
            title: "",
            classification: .tiled,
            frame: frame
        )
    }

    /// A suite's fake transition operation queues its motion frames here.
    public func dispatchFrame(_ id: WindowId, _ frame: Box, on monitor: MonitorId, forceSize: Bool) -> Bool {
        dispatchedFrames.append((id, frame, monitor, forceSize))
        return true
    }

    /// A suite's fake transition operation raises through here.
    public var raised: [[WindowId]] = []
    public func raise(_ windows: [WindowId]) {
        raised.append(windows)
    }

    public func parkFrame(windowSize: (width: Double, height: Double), monitor: MonitorInfo, corner: ParkCorner?) -> Box {
        Box(x: 0, y: 0, width: windowSize.width, height: windowSize.height)
    }

    public func zenArea(for monitor: MonitorInfo) -> Box { monitor.workArea }
    public func isPanelWindow(_ id: WindowId) -> Bool { false }
    public func desktopImage(for screen: NSScreen) -> CGImage? { nil }

    @discardableResult public func claimFloatingWindow(_ id: WindowId) -> OwnedWindow? {
        floatingClaims.append(id)
        return OwnedWindow(
            id: id,
            write: { [weak self] window, frame, monitor, force in
                self?.appliedFrames.append((window.id, frame, monitor, force))
                return true
            },
            park: { [weak self] window, monitor, corner in
                self?.parkFrame(windowSize: (width: 0, height: 0), monitor: monitor, corner: corner)
            },
            detach: { [weak self] window in
                guard let record = self?.records[window.id] else { return false }
                self?.detached.append(record)
                return true
            })
    }

    public func releaseFloatingWindow(_ id: WindowId) { releasedFloating.append(id) }

    @discardableResult public func setZen(on: Bool) -> Bool {
        zenRequests.append(on)
        return true
    }

    public func setOverlayRetreat(on: Bool, monitorID: MonitorId) { overlayRetreats.append((on, monitorID)) }

    /// The monitor of a one-display fixture.
    public static let fixtureMonitor = MonitorInfo(
        id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800), frame: Box(x: 0, y: 0, width: 1000, height: 800)
    )
}

/// A workspace in the state a suite reads it in. The setters of `Workspace` are the kernel's,
/// so a suite builds its fixture here, in the kit, and never through the product module.
public func fixtureWorkspace(id: Int, state: WorkspaceState) -> Workspace {
    let workspace = Workspace(id: id)
    workspace.state = state
    return workspace
}

/// A workspace the allocator put at `address`, which a released workspace held, or nil when
/// none of the tries landed there. A provider keyed by a workspace's address meets a reused one
/// as often as a Space is revisited after a restart of the session.
public func workspaceAtReusedAddress(_ address: ObjectIdentifier, tries: Int = 10_000, id: Int = 3) -> Workspace? {
    // Each candidate stays alive, so the allocator walks its free blocks until it reaches the one
    // the released workspace held; a candidate released at once would take the same block again.
    var alive: [Workspace] = []
    alive.reserveCapacity(tries)
    for _ in 0..<tries {
        let candidate = Workspace(id: id)
        if ObjectIdentifier(candidate) == address { return candidate }
        alive.append(candidate)
    }
    return nil
}

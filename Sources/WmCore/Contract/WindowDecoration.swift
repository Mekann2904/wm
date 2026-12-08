import Foundation

public struct WindowDecorationSnapshot {
    public let monitors: [MonitorInfo]
    public let focusedWindowID: WindowId?
    public let pointer: Point?
    public let overlayOpen: Bool
    public let panelOpen: Bool
    public let panelSelectedWindow: WindowId?
    public let panelMaximized: Bool
    public let layoutGeneration: UInt
    public let layoutBoxes: [WindowId: Box]
    public let workspaceRouting: Int
    public let writesInFlight: Bool
    public let slideInFlight: Bool
    public let slideProxyActive: Bool
    public let dragActive: Bool
    /// The window a drag or a resize is armed on. Reading it needs no hit test:
    /// a dragged window leaves the workspace state for the length of the drag,
    /// so a layout hit test cannot reach it.
    public let draggingWindow: WindowId?
    public let lastInputActivityAt: CFAbsoluteTime?

    public init(
        monitors: [MonitorInfo] = [],
        focusedWindowID: WindowId? = nil,
        pointer: Point? = nil,
        overlayOpen: Bool = false,
        panelOpen: Bool = false,
        panelSelectedWindow: WindowId? = nil,
        panelMaximized: Bool = false,
        layoutGeneration: UInt = 0,
        layoutBoxes: [WindowId: Box] = [:],
        workspaceRouting: Int = 0,
        writesInFlight: Bool = false,
        slideInFlight: Bool = false,
        slideProxyActive: Bool = false,
        dragActive: Bool = false,
        draggingWindow: WindowId? = nil,
        lastInputActivityAt: CFAbsoluteTime? = nil
    ) {
        self.monitors = monitors
        self.focusedWindowID = focusedWindowID
        self.pointer = pointer
        self.overlayOpen = overlayOpen
        self.panelOpen = panelOpen
        self.panelSelectedWindow = panelSelectedWindow
        self.panelMaximized = panelMaximized
        self.layoutGeneration = layoutGeneration
        self.layoutBoxes = layoutBoxes
        self.workspaceRouting = workspaceRouting
        self.writesInFlight = writesInFlight
        self.slideInFlight = slideInFlight
        self.slideProxyActive = slideProxyActive
        self.dragActive = dragActive
        self.draggingWindow = draggingWindow
        self.lastInputActivityAt = lastInputActivityAt
    }
}

public struct WindowDecorationFacts {
    public let isManaged: Bool
    public let overviewOpen: Bool
    /// The window is the solitary pin of its workspace: a plugin took it out of
    /// the column layout and every other tiled window parks.
    public let solitary: Bool
    public let focusedIsForeign: Bool
    public let overlayRetreated: Bool
    public let cornerRadius: Double
    public let layoutBox: Box?
    public let lastAppliedFrame: Box?
    public let inFlightAppliedFrame: Box?
    public let slideInFlight: Bool

    public init(
        isManaged: Bool = false,
        overviewOpen: Bool = false,
        solitary: Bool = false,
        focusedIsForeign: Bool = false,
        overlayRetreated: Bool = false,
        cornerRadius: Double = 0,
        layoutBox: Box? = nil,
        lastAppliedFrame: Box? = nil,
        inFlightAppliedFrame: Box? = nil,
        slideInFlight: Bool = false
    ) {
        self.isManaged = isManaged
        self.overviewOpen = overviewOpen
        self.solitary = solitary
        self.focusedIsForeign = focusedIsForeign
        self.overlayRetreated = overlayRetreated
        self.cornerRadius = cornerRadius
        self.layoutBox = layoutBox
        self.lastAppliedFrame = lastAppliedFrame
        self.inFlightAppliedFrame = inFlightAppliedFrame
        self.slideInFlight = slideInFlight
    }
}

public enum WindowDecorationEvent {
    case hide
    case appearanceChanged(Config)
    case externalFrameChange(WindowId)
    /// A published layout, the focused window or the pointer position changed;
    /// an observer that stopped polling looks again.
    case changed
}

public protocol WindowDecorationObservation: AnyObject {
    var snapshot: WindowDecorationSnapshot { get }
    func facts(for id: WindowId?) -> WindowDecorationFacts
    func hoverTarget(at point: Point?) -> WindowId?
    func windowFrame(_ id: WindowId) -> Box?
    func isParked(_ frame: Box) -> Bool
    func interactionFrame() -> Box?
    func observe(_ handler: @escaping (WindowDecorationEvent) -> Void)
}

import Foundation
import WmCore

extension Engine {
    public static let floatingDropAnchor = (x: 40.0, y: 20.0)

    /// The frame a floating drop stores, in the content coordinates the overview draws: the
    /// anchor under the cursor, kept inside the workspace's pages.
    public func floatingDropContentBox(
        for record: WindowRecord,
        monitor: MonitorInfo,
        contentPoint: Point,
        contentWidth: Double
    ) -> Box {
        let area = tilingArea(for: monitor)
        let contentArea = Box(
            x: 0, y: 0, width: max(contentWidth, area.width), height: area.height)
        return Box(
            x: contentPoint.x - Engine.floatingDropAnchor.x,
            y: contentPoint.y - Engine.floatingDropAnchor.y,
            width: record.frame.width,
            height: record.frame.height
        ).clamped(into: contentArea)
    }

    public func overviewWorkspaces(monitorID: MonitorId) -> (monitor: MonitorInfo, workspaces: [OverviewWorkspace])? {
        guard let monitor = store.monitor(with: monitorID) else { return nil }
        let active = store.activeWorkspaceIndex(for: monitorID)
        let area = tilingArea(for: monitor)
        let list = store.workspaces(for: monitorID)
        var result: [OverviewWorkspace] = []
        result.reserveCapacity(list.count)
        let pinnedOnMonitor: [(id: WindowId, frame: Box)] = pinnedPlacements.isEmpty
            ? []
            : pinnedPlacements.compactMap { id, placement in
                placement.monitor == monitorID ? (id, placement.frame) : nil
            }

        func contentWidth(tiled: [WindowId: Box], floating: [WindowId: Box]) -> Double {
            var width = max(area.width, 1)
            for box in tiled.values {
                let right = box.x + box.width
                if right > width { width = right }
            }
            for box in floating.values {
                let right = box.x + box.width
                if right > width { width = right }
            }
            return width
        }

        for (storeIndex, workspace) in list.enumerated() {
            let geometry = layoutGeometry(workspace.state, monitor: monitor)
            let tiled: [WindowId: Box] = geometry.boxes
            var floating: [WindowId: Box] = [:]
            let floatCount = workspace.floating.count + pinnedOnMonitor.count
            if floatCount > 0 {
                floating.reserveCapacity(floatCount)
                for (id, savedFrame) in workspace.floating where pinnedPlacements[id] == nil {
                    floating[id] = OverviewModel.contentBox(
                        of: savedFrame, in: area, viewport: workspace.state.viewport)
                }
                for (id, _) in pinnedOnMonitor {
                    let frame = workspace.floating[id] ?? lastApplied[id] ?? catalog.records[id]?.frame ?? Box()
                    floating[id] = OverviewModel.contentBox(
                        of: frame, in: area, viewport: workspace.state.viewport)
                }
            }
            let pinned = pinnedFrame(monitor: monitorID, workspaceIndex: storeIndex)
            var boxes = tiled
            if let pinned {
                floating.removeValue(forKey: pinned.pin.window)
                boxes[pinned.pin.window] = OverviewModel.contentBox(of: pinned.frame, in: area, viewport: workspace.state.viewport)
            }
            result.append(
                OverviewWorkspace(
                    workspaceIndex: result.count,
                    address: WorkspaceAddress(monitor: monitorID, workspaceID: workspace.id),
                    workspaceID: workspace.id,
                    active: storeIndex == active,
                    pinned: pinned?.pin.window,
                    tiledBoxes: boxes,
                    floatingBoxes: floating,
                    contentWidth: contentWidth(tiled: boxes, floating: floating)
                )
            )
        }
        return (monitor, result)
    }

    public func planOverviewDrop(
        id: WindowId,
        into address: WorkspaceAddress,
        contentPoint: Point
    ) -> WorkspaceState? {
        guard let index = store.index(ofWorkspace: address.workspaceID, for: address.monitor),
            let context = workspaceContext(monitorID: address.monitor, index: index)
        else { return nil }
        let monitor = context.monitor
        let workspace = context.workspace
        guard let record = catalog.records[id],
            userPlacementTarget(for: record, to: monitor, workspace: address) != nil
        else { return nil }
        let area = tilingArea(for: monitor)
        let geometry = layoutGeometry(workspace.state, monitor: monitor)
        let dropArea = Box(
            x: 0,
            y: 0,
            width: max(geometry.contentWidth, area.width),
            height: area.height
        )
        // The card's tiled boxes: this workspace's layout with the pin's box in its place. The
        // cards of every workspace of the monitor were laid out to use one. (Dec 18)
        var targets = geometry.boxes
        if let pinned = pinnedFrame(monitor: address.monitor, workspaceIndex: index) {
            targets[pinned.pin.window] = OverviewModel.contentBox(
                of: pinned.frame, in: area, viewport: workspace.state.viewport)
        }
        return Model.planMove(
            workspace.state,
            id,
            targets,
            contentPoint,
            dropArea: dropArea,
            policy: modelPolicy(on: monitor.id)
        )
    }

    @discardableResult
    public func overviewDrop(
        id: WindowId,
        into address: WorkspaceAddress,
        contentPoint: Point
    ) -> Bool {
        defer { commit(at: .command) }
        validateTopologyBeforeMutation()
        let monitorID = address.monitor
        guard let workspaceIndex = store.index(ofWorkspace: address.workspaceID, for: monitorID),
            let context = workspaceContext(monitorID: monitorID, index: workspaceIndex)
        else { return false }
        let monitor = context.monitor
        let workspace = context.workspace
        guard let record = catalog.records[id],
            let placement = userPlacementTarget(for: record, to: monitor, workspace: address)
        else { return false }

        if Engine.seat(for: record, in: workspace) == .floating {
            let source = assignment(of: id)
            prepareUserPlacement(record, target: placement, from: source?.monitor)
            let area = tilingArea(for: monitor)
            let geometry = layoutGeometry(workspace.state, monitor: monitor)
            let content = floatingDropContentBox(
                for: record,
                monitor: monitor,
                contentPoint: contentPoint,
                contentWidth: max(geometry.contentWidth, area.width)
            )
            let frame = Box(
                x: area.x + content.x - workspace.state.viewport,
                y: area.y + content.y,
                width: content.width,
                height: content.height
            )
            workspace.floating[id] = frame
            record.tilingMode = Engine.floatingMode(for: record)
            let target = store.activeWorkspaceIndex(for: monitorID) == workspaceIndex
                ? frame : parkFrame(for: record, monitor: monitor)
            applyFrame(id, target, on: monitorID)
            settleOverviewSource(source, destination: (monitorID, workspaceIndex), landingLaidOut: nil)
            pruneEmptyInactiveWorkspaces(on: monitorID)
            if let source, source.monitor != monitorID {
                pruneEmptyInactiveWorkspaces(on: source.monitor)
            }
            refreshCaptureWanted()
            return true
        }

        guard let planned = planOverviewDrop(
            id: id,
            into: address,
            contentPoint: contentPoint
        ) else { return false }

        // Where the window came from, column or float: a float has no column, and its workspace
        // is laid out or parked as any other's.
        let source = assignment(of: id)
        let carried = source.flatMap { location -> (provider: any LayoutOverride, pin: LayoutPin)? in
            guard let context = workspaceContext(monitorID: location.monitor, index: location.index),
                let effective = layoutOverridePin(in: context), effective.pin.window == id
            else { return nil }
            return effective
        }
        // Before the placement's removal: its release of a stale pin would drop the entry a carry moves.
        if let carried {
            carried.provider.carry(carried.pin, from: source.flatMap { workspaceContext(monitorID: $0.monitor, index: $0.index)?.workspace } ?? workspace,
                                   to: workspace, monitor: monitor)
        }
        prepareUserPlacement(record, target: placement, from: source?.monitor)
        workspace.state = planned
        // The destination's grid is on and its layout takes the window, so it is a column
        // again, whatever grid it floated on.
        record.tilingMode = .tiled
        if store.activeWorkspaceIndex(for: monitorID) == workspaceIndex, focusedWindowID == id {
            workspace.state.focused = nil
        }

        relayout(monitor: monitor, animated: false)
        settleOverviewSource(source, destination: (monitorID, workspaceIndex), landingLaidOut: monitorID)
        if store.activeWorkspaceIndex(for: monitorID) != workspaceIndex {
            park(monitorID: monitorID, workspaceIndex: workspaceIndex)
        }
        pruneEmptyInactiveWorkspaces(on: monitorID)
        if let source, source.monitor != monitorID {
            pruneEmptyInactiveWorkspaces(on: source.monitor)
        }
        refreshCaptureWanted()
        return true
    }

    /// The workspace a dropped window left is laid out again: the shown one where it is, and one
    /// that is not shown where it is parked, so the windows that stay take the size of the layout
    /// they keep before the switch that shows them. `landingLaidOut` is the display the landing
    /// laid out already, the destination's; a float landing lays out none, and lays out the
    /// workspace it left where that one is shown, the destination's display too.
    private func settleOverviewSource(
        _ source: (monitor: MonitorId, index: Int)?,
        destination: (monitor: MonitorId, index: Int),
        landingLaidOut: MonitorId?
    ) {
        guard let source, source.monitor != destination.monitor || source.index != destination.index,
            let context = workspaceContext(monitorID: source.monitor, index: source.index)
        else { return }
        if store.activeWorkspaceIndex(for: source.monitor) == source.index {
            if source.monitor != landingLaidOut { relayout(monitor: context.monitor, animated: false) }
        } else {
            park(monitorID: context.monitor.id, workspaceIndex: source.index)
        }
    }

    public func commitOverviewSelection(_ id: WindowId) {
        defer { commit(at: .command) }
        let location = assignment(of: id)
        let browsing = location.flatMap { pair -> (provider: any LayoutOverride, pin: LayoutPin)? in
            let index = store.activeWorkspaceIndex(for: pair.monitor)
            guard let context = workspaceContext(monitorID: pair.monitor, index: index),
                let effective = layoutOverridePin(in: context), effective.pin.solitary
            else { return nil }
            return (effective.provider, effective.pin)
        }
        if let location, location.index >= 0,
            store.workspaces(for: location.monitor).indices.contains(location.index)
        {
            store.workspaces(for: location.monitor)[location.index].state.focused = id
            if location.index != store.activeWorkspaceIndex(for: location.monitor) {
                switchWorkspace(monitorID: location.monitor, toIndex: location.index)
            }
        }
        if let location, let browsing, let info = store.monitor(with: location.monitor) {
            let destination = store.activeWorkspaceIndex(for: location.monitor)
            if store.workspaces(for: location.monitor).indices.contains(destination),
                layoutPin(monitor: location.monitor, workspaceIndex: destination) == nil
            {
                _ = browsing.provider.followsSelection(id, into: store.workspaces(for: location.monitor)[destination], monitor: info)
            }
            if selectIntoSolitaryPin(id, monitor: location.monitor, workspaceIndex: destination) {
                return
            }
        }
        focusWindow(id)
    }

    public func setOverview(open: Bool, monitorID: MonitorId?) {
        defer { commit(at: .command) }
        let wasPresenting = overviewOpenMonitorID != nil
        overviewOpenMonitorID = open ? (monitorID ?? store.monitors.first?.id) : nil
        if open {
            if !wasPresenting {
                refusedPictures.removeAll()
                // The overlay is invisible until its content is ready. A focus the pointer queued on
                // its way to the edge zone would raise a window under it; the open retires that ask
                // and the intent behind it. It is not noted as input: a switch in flight keeps the
                // focus its landing asks for.
                focusArbiter.discardIntent()
            }
            let demand = pictureDemand()
            askPictures(demand, slots: captureSlots(), stage: .open(seeds: pictureSeeds(for: demand.wanted)))
        } else {
            closePictures()
        }
    }

    public func overviewOpen(on monitor: MonitorId) -> Bool {
        overviewOpenMonitorID == monitor
    }

    /// What the kernel has registered with the machine, each count kept by its owner: the watch
    /// counts the observers it attached, the pictures the streams they hold. Start is read as a
    /// count that rose, release as the count after a stop.
    package var registrationCounts: RegistrationCounts {
        RegistrationCounts(observers: ports.watch.registrationCount, streams: pictures.liveStreams)
    }

    /// What is registered with the machine, by owner.
    package struct RegistrationCounts: Codable, Equatable {
        package var observers: Int
        package var streams: Int

        package init(observers: Int, streams: Int) {
            self.observers = observers
            self.streams = streams
        }

        /// The line the daemon writes when it stops with something still registered; nil when
        /// nothing is.
        package var leakLine: String? {
            observers == 0 && streams == 0
                ? nil
                : "[wm] stopped with observers=\(observers) streams=\(streams) still registered"
        }
    }

    public struct Status: Codable {
        public struct WorkspaceStatus: Codable {
            public var id: Int
            public var active: Bool
            public var viewport: Double
            public var columns: [[WindowId]]
            public var floating: [WindowId]
            public var applications: [String]
            public var focused: WindowId?
            public var pinned: WindowId?
            public var grid: String
        }

        public struct MonitorStatus: Codable {
            public var id: MonitorId
            public var displayUUID: String?
            public var nativeSpace: Int?
            public var publicationSuspended: Bool
            public var visibleColumns: Int
            public var workArea: Box
            public var workspaces: [WorkspaceStatus]
        }

        public struct PanelStatus: Codable {
            public var open: Bool
            public var windowId: WindowId?
            public var width: Double
            public var reservedWidth: Double
            public var maximized: Bool
        }

        public struct DeliveryStatus: Codable {
            public enum Stage: String, Codable { case write, verify }
            public enum UnplacedReason: String, Codable {
                case appFrame = "app-frame"
                case writeFailure = "write-failure"
            }
            public struct Waiting: Codable {
                public var id: WindowId
                public var owner: String
                public var stage: Stage
            }
            public struct Unplaced: Codable {
                public var id: WindowId
                public var owner: String
                public var reason: UnplacedReason
                public var requested: Box?
                public var shown: Box?
            }
            public var settling: Bool
            public var outstanding: [Waiting]
            public var unplaced: [Unplaced]
            public var gaveUp: [WindowId]

            public init(
                settling: Bool,
                outstanding: [Waiting],
                unplaced: [Unplaced],
                gaveUp: [WindowId] = []
            ) {
                self.settling = settling
                self.outstanding = outstanding
                self.unplaced = unplaced
                self.gaveUp = gaveUp
            }

            public init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                settling = try container.decode(Bool.self, forKey: .settling)
                outstanding = try container.decode([Waiting].self, forKey: .outstanding)
                unplaced = try container.decode([Unplaced].self, forKey: .unplaced)
                gaveUp = try container.decodeIfPresent([WindowId].self, forKey: .gaveUp) ?? []
            }
        }

        public var executablePath: String
        public var accessibilityTrusted: Bool
        public var screenCaptureAuthorized: Bool
        public var space: Int?
        public var visibleColumns: Int
        public var innerGap: Double
        public var outerGap: Double
        public var animationDurationMs: Double
        public var overviewOpen: Bool
        public var focusedWindow: WindowId?
        public var overview: OverviewStatus?
        public var delivery: DeliveryStatus?
        public var panel: PanelStatus?
        public var configIssues: ConfigIssueReport?
        public var monitors: [MonitorStatus]
        public var permissions: Permissions?
        /// What is registered with the machine at this read.
        package var registrations: RegistrationCounts?

        public struct Permissions: Codable {
            public var brokerApp: String?
            public var accessibility: Bool
            public var screenRecording: Bool
            public var missing: [String]
        }
    }

    public func deliveryStatus() -> Status.DeliveryStatus {
        let unsettled = applier.unsettledWrites()
        let constraints = applier.acceptedConstraints()
        var outstanding: [Status.DeliveryStatus.Waiting] = []
        if !unsettled.queued.isEmpty || !unsettled.verifying.isEmpty {
            let ids = unsettled.queued.union(unsettled.verifying).sorted()
            outstanding.reserveCapacity(ids.count)
            for id in ids {
                outstanding.append(
                    Status.DeliveryStatus.Waiting(
                        id: id,
                        owner: catalog.records[id]?.ownerName ?? "",
                        stage: unsettled.queued.contains(id) ? .write : .verify
                    )
                )
            }
        }
        var unplaced: [Status.DeliveryStatus.Unplaced] = []
        for record in catalog.records.values {
            let id = record.windowID
            if record.tilingMode == .writeFailureFloating {
                unplaced.append(
                    Status.DeliveryStatus.Unplaced(
                        id: id, owner: record.ownerName, reason: .writeFailure
                    )
                )
            } else if let constraint = constraints[id] {
                unplaced.append(
                    Status.DeliveryStatus.Unplaced(
                        id: id,
                        owner: record.ownerName,
                        reason: .appFrame,
                        requested: constraint.target,
                        shown: constraint.shown
                    )
                )
            }
        }
        if unplaced.count > 1 {
            unplaced.sort { $0.id < $1.id }
        }
        return Status.DeliveryStatus(
            settling: slideInFlight || displayWork.values.contains { $0.pan.pending },
            outstanding: outstanding,
            unplaced: unplaced,
            gaveUp: gaveUpWrites.isEmpty ? [] : gaveUpWrites.sorted()
        )
    }

    private static let resolvedExecutablePath: String =
        Bundle.main.executableURL?.resolvingSymlinksInPath().path ?? CommandLine.arguments[0]

    private static let statusEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    public func statusJSON(configIssues: ConfigIssueReport? = nil) -> String {
        var monitors: [Status.MonitorStatus] = []
        monitors.reserveCapacity(store.monitors.count)
        for monitor in store.monitors {
            let active = store.activeWorkspaceIndex(for: monitor.id)
            let workspaces = store.workspaces(for: monitor.id).enumerated().map { index, workspace in
                let applications: [String]
                if workspace.state.columns.isEmpty && workspace.floating.isEmpty {
                    applications = []
                } else {
                    var appSet = Set<String>()
                    for column in workspace.state.columns {
                        for id in column {
                            if let owner = catalog.records[id]?.ownerName { appSet.insert(owner) }
                        }
                    }
                    for id in workspace.floating.keys {
                        if let owner = catalog.records[id]?.ownerName { appSet.insert(owner) }
                    }
                    applications = appSet.count <= 1 ? Array(appSet) : appSet.sorted()
                }
                return Status.WorkspaceStatus(
                    id: workspace.id,
                    active: index == active,
                    viewport: workspace.state.viewport,
                    columns: workspace.state.columns,
                    floating: workspace.floating.isEmpty ? [] : Array(workspace.floating.keys),
                    applications: applications,
                    focused: workspace.state.focused,
                    pinned: layoutPin(monitor: monitor.id, workspaceIndex: index)?.window,
                    grid: workspace.grid.isOn ? "on" : "off"
                )
            }
            monitors.append(
                Status.MonitorStatus(id: monitor.id, displayUUID: monitor.uuid,
                    nativeSpace: spaceOfDisplay[monitor.id], publicationSuspended: suspendedDisplays.contains(monitor.id),
                    visibleColumns: visibleColumns(on: monitor.id),
                    workArea: monitor.workArea, workspaces: workspaces)
            )
        }

        // Each screen-capture preflight is a privacy daemon round trip of about a
        // millisecond; the status used to make three per reply.
        let captureAuthorized = pictures.authorization()
        let accessibilityGranted = platform.accessibilityTrusted(prompt: false)
        let missingPermissions: [String]
        if captureAuthorized && accessibilityGranted {
            missingPermissions = []
        } else {
            missingPermissions = PermissionBroker.Permission.allCases
                .filter { permission in
                    permission == .screenRecording ? !captureAuthorized : !accessibilityGranted
                }
                .map { platform.permissionMissingLine(for: $0) }
        }
        let status = Status(
            executablePath: Self.resolvedExecutablePath,
            accessibilityTrusted: accessibilityGranted,
            screenCaptureAuthorized: captureAuthorized,
            space: activeSpaceID,
            visibleColumns: config.visibleColumns,
            innerGap: config.innerGap,
            outerGap: config.outerGap,
            animationDurationMs: config.animationDurationMs,
            overviewOpen: overlay?.isOpen ?? false,
            focusedWindow: focusedWindowID,
            overview: OverviewStatus(
                openMs: overviewStatusOpenMs(),
                reveal: overlay?.lastReveal,
                captures: pictures.status()
            ),
            delivery: deliveryStatus(),
            panel: region.regionStatus.map { region in
                Status.PanelStatus(
                    open: region.open,
                    windowId: region.selected,
                    width: region.width,
                    reservedWidth: region.reservedWidth,
                    maximized: region.maximized
                )
            },
            configIssues: configIssues,
            monitors: monitors,
            permissions: Status.Permissions(
                brokerApp: platform.permissionBrokerPath,
                accessibility: accessibilityGranted,
                screenRecording: captureAuthorized,
                missing: missingPermissions
            ),
            registrations: registrationCounts
        )

        guard let data = try? Self.statusEncoder.encode(status) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private func overviewStatusOpenMs() -> Double? {
        guard overlay?.isOpen == true, let opened = overlay?.openedAt else { return nil }
        return (clock() - opened) * 1000.0
    }
}

/// What `wm status` says about the overview: how long it has been open, how its last
/// reveal went, and how many frames each capture has delivered.
public struct OverviewStatus: Codable {
    public var openMs: Double?
    public var reveal: OverviewReveal?
    public var captures: [PictureStatus]
}

extension Engine: OverviewSource {
    package func activeWorkspace(on monitor: MonitorId) -> OverviewWorkspaceState? {
        store.activeWorkspace(for: monitor).map {
            OverviewWorkspaceState(id: $0.id, state: $0.state, floating: $0.floating)
        }
    }

    package func workspaceState(monitor: MonitorId, index: Int) -> WorkspaceState? {
        let workspaces = store.workspaces(for: monitor)
        return workspaces.indices.contains(index) ? workspaces[index].state : nil
    }

    package func isPinned(_ id: WindowId) -> Bool {
        pinnedPlacements[id] != nil
    }

    package func floatingDropContentBox(
        of id: WindowId, monitor: MonitorInfo, contentPoint: Point, contentWidth: Double
    ) -> Box? {
        catalog.records[id].map {
            floatingDropContentBox(for: $0, monitor: monitor, contentPoint: contentPoint, contentWidth: contentWidth)
        }
    }

    package var captureWanted: Set<WindowId> { wantedPictures }

    package var captureRefused: Set<WindowId> { refusedPictures }

    package func captureReady() -> Set<WindowId> {
        pictures.ready()
    }

    package func captureFresh() -> Set<WindowId> {
        pictures.fresh()
    }

    package func capture(of id: WindowId) -> (any OverviewCapture)? {
        pictures.picture(id)
    }

    package func switchToWorkspace(id: Int, monitorID: MonitorId?) {
        switchToWorkspace(target: .id(id), monitorID: monitorID)
    }

    package func switchInFlight(on monitor: MonitorId) -> Bool {
        !activeTransitions(kind: .cover, on: monitor).isEmpty
    }

    /// Whether the cover of the switch on `monitor` is on screen, as the provider says.
    package func coverPresented(on monitor: MonitorId) -> Bool {
        transitionExtension?.coverPresented(on: monitor) == true
    }
}

extension Engine: PictureArrivals {
    /// A result counts only for a window the kernel wants a picture of now: one that left the want
    /// asks the overview nothing and is kept nowhere.
    package func pictureArrived(_ id: WindowId) {
        guard wantedPictures.contains(id) else { return }
        refusedPictures.remove(id)
        askOverlay { $0.captureFrameArrived(id: id) }
    }

    package func pictureRefused(_ id: WindowId) {
        guard wantedPictures.contains(id) else { return }
        refusedPictures.insert(id)
        askOverlay { $0.captureImageRefused() }
    }
}

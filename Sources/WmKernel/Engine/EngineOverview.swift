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
            let geometry = layoutGeometry(workspace.state, monitor: monitor, area: area)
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
            var width = max(area.width, 1, geometry.contentWidth)
            if let pinned {
                floating.removeValue(forKey: pinned.pin.window)
                let pinnedBox = OverviewModel.contentBox(of: pinned.frame, in: area, viewport: workspace.state.viewport)
                boxes[pinned.pin.window] = pinnedBox
                if pinnedBox.x + pinnedBox.width > width { width = pinnedBox.x + pinnedBox.width }
                // Recompute tiled max if the pinned window previously defined the rightmost edge.
                width = contentWidth(tiled: boxes, floating: floating)
            } else if !floating.isEmpty {
                for box in floating.values {
                    let right = box.x + box.width
                    if right > width { width = right }
                }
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
                    contentWidth: width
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
            // The card may be panned: a drop on a page it does not show lands inside the area.
            let frame = floatLanding(
                Box(
                    x: area.x + content.x - workspace.state.viewport,
                    y: area.y + content.y,
                    width: content.width,
                    height: content.height
                ),
                of: workspace,
                on: monitor
            )
            workspace.floating[id] = frame
            record.tilingMode = Engine.floatingMode(for: record)
            let target = store.activeWorkspaceIndex(for: monitorID) == workspaceIndex
                ? frame : parkFrame(for: record, monitor: monitor)
            applyFrame(id, target, on: monitorID)
            settleOverviewSource(source, destination: (monitorID, workspaceIndex), landingLaidOut: nil)
            if focusedWindowID == id, store.activeWorkspaceIndex(for: monitorID) != workspaceIndex {
                focusWorkspaceAnchor(monitorID: monitorID, workspaceIndex: store.activeWorkspaceIndex(for: monitorID))
            }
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
        // The relayout may have pruned workspaces: the destination is found again by identity.
        let destinationIndex = store.index(ofWorkspace: workspace.id, for: monitorID) ?? workspaceIndex
        settleOverviewSource(source, destination: (monitorID, destinationIndex), landingLaidOut: monitorID)
        if store.activeWorkspaceIndex(for: monitorID) != destinationIndex {
            park(monitorID: monitorID, workspaceIndex: destinationIndex)
            // The keyboard stays with the shown workspace, as after a move that does not follow.
            if focusedWindowID == id {
                focusWorkspaceAnchor(monitorID: monitorID, workspaceIndex: store.activeWorkspaceIndex(for: monitorID))
            }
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
        let hasConstraints = !constraints.isEmpty
        for record in catalog.records.values {
            let id = record.windowID
            if record.tilingMode == .writeFailureFloating {
                unplaced.append(
                    Status.DeliveryStatus.Unplaced(
                        id: id, owner: record.ownerName, reason: .writeFailure
                    )
                )
            } else if hasConstraints, let constraint = constraints[id] {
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

    public func statusJSON(configIssues: ConfigIssueReport? = nil) -> String {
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
        let delivery = deliveryStatus()
        let openMs = overviewStatusOpenMs()
        let reveal = overlay?.lastReveal
        let captures = pictures.status()
        let panelStatus = region.regionStatus
        let brokerApp = platform.permissionBrokerPath
        let reg = registrationCounts

        // Direct pretty-printed, sorted-keys UTF-8 serializer matching Foundation's
        // JSONEncoder([.prettyPrinted, .sortedKeys]) byte-for-byte without intermediate structs.
        var cap = 8192
        var buf = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
        var len = 0
        defer { buf.deallocate() }

        @inline(__always) func ensure(_ extra: Int) {
            let needed = len + extra
            if needed <= cap { return }
            var newCap = cap * 2
            while newCap < needed { newCap *= 2 }
            let next = UnsafeMutablePointer<UInt8>.allocate(capacity: newCap)
            if len > 0 { memcpy(next, buf, len) }
            buf.deallocate()
            buf = next
            cap = newCap
        }
        @inline(__always) func put(_ byte: UInt8) {
            ensure(1)
            buf[len] = byte
            len += 1
        }
        @inline(__always) func putASCII(_ text: StaticString) {
            let n = text.utf8CodeUnitCount
            ensure(n)
            memcpy(buf.advanced(by: len), text.utf8Start, n)
            len += n
        }
        @inline(__always) func putIndent(_ depth: Int) {
            let n = depth * 2
            ensure(n)
            memset(buf.advanced(by: len), 0x20, n)
            len += n
        }
        @inline(__always) func putKey(_ key: StaticString, depth: Int, first: inout Bool) {
            let keyLen = key.utf8CodeUnitCount
            let indent = depth * 2
            let extra = (first ? 0 : 2) + indent + 1 + keyLen + 4
            ensure(extra)
            if !first {
                buf[len] = 0x2C // ','
                buf[len + 1] = 0x0A // '\n'
                len += 2
            }
            first = false
            if indent > 0 {
                memset(buf.advanced(by: len), 0x20, indent)
                len += indent
            }
            buf[len] = 0x22 // '"'
            len += 1
            memcpy(buf.advanced(by: len), key.utf8Start, keyLen)
            len += keyLen
            buf[len] = 0x22 // '"'
            buf[len + 1] = 0x20 // ' '
            buf[len + 2] = 0x3A // ':'
            buf[len + 3] = 0x20 // ' '
            len += 4
        }
        func putEscapedString(_ text: String) {
            var s = text
            let handled = s.withUTF8 { utf8 -> Bool in
                let count = utf8.count
                guard let base = utf8.baseAddress else {
                    ensure(2)
                    buf[len] = 0x22; buf[len + 1] = 0x22; len += 2
                    return true
                }
                var plain = true
                var i = 0
                while i < count {
                    let b = base[i]
                    if b == 0x22 || b == 0x5C || b == 0x2F || b < 0x20 {
                        plain = false
                        break
                    }
                    i += 1
                }
                if plain {
                    ensure(count + 2)
                    buf[len] = 0x22
                    if count > 0 { memcpy(buf.advanced(by: len + 1), base, count) }
                    buf[len + 1 + count] = 0x22
                    len += count + 2
                    return true
                }
                ensure(count + 2)
                buf[len] = 0x22; len += 1
                var j = 0
                while j < count {
                    let byte = base[j]
                    switch byte {
                    case 0x22: putASCII("\\\"")
                    case 0x5C: putASCII("\\\\")
                    case 0x08: putASCII("\\b")
                    case 0x0C: putASCII("\\f")
                    case 0x0A: putASCII("\\n")
                    case 0x0D: putASCII("\\r")
                    case 0x09: putASCII("\\t")
                    case 0x2F: putASCII("\\/")
                    case 0x00..<0x20:
                        let hex: StaticString = "0123456789abcdef"
                        putASCII("\\u00")
                        ensure(2)
                        buf[len] = hex.utf8Start[Int(byte >> 4)]
                        buf[len + 1] = hex.utf8Start[Int(byte & 0xF)]
                        len += 2
                    default:
                        put(byte)
                    }
                    j += 1
                }
                put(0x22)
                return true
            }
            _ = handled
        }
        @inline(__always) func putUInt(_ value: UInt64) {
            ensure(20)
            if value == 0 {
                buf[len] = 0x30
                len += 1
                return
            }
            let start = len
            var v = value
            while v > 0 {
                buf[len] = 0x30 &+ UInt8(v % 10)
                v /= 10
                len += 1
            }
            var lo = start
            var hi = len - 1
            while lo < hi {
                let t = buf[lo]
                buf[lo] = buf[hi]
                buf[hi] = t
                lo += 1
                hi -= 1
            }
        }
        @inline(__always) func putInt(_ value: Int) {
            if value < 0 {
                put(0x2D)
                putUInt(UInt64(bitPattern: Int64(value) == Int64.min ? Int64.min : -Int64(value)))
            } else {
                putUInt(UInt64(value))
            }
        }
        @inline(__always) func putDouble(_ value: Double) {
            guard value.isFinite else { put(0x30); return }
            if value == 0 { put(0x30); return }
            if value.rounded(.towardZero) == value && abs(value) < 9_007_199_254_740_992 {
                putInt(Int(value))
                return
            }
            var s = String(value)
            s.withUTF8 { utf8 in
                if let base = utf8.baseAddress, utf8.count > 0 {
                    ensure(utf8.count)
                    memcpy(buf.advanced(by: len), base, utf8.count)
                    len += utf8.count
                }
            }
        }
        @inline(__always) func putBool(_ value: Bool) {
            if value { putASCII("true") } else { putASCII("false") }
        }
        func putBox(_ box: Box, depth: Int) {
            putASCII("{\n")
            var f = true
            putKey("height", depth: depth + 1, first: &f); putDouble(box.height)
            putKey("width", depth: depth + 1, first: &f); putDouble(box.width)
            putKey("x", depth: depth + 1, first: &f); putDouble(box.x)
            putKey("y", depth: depth + 1, first: &f); putDouble(box.y)
            put(0x0A); putIndent(depth); put(0x7D)
        }
        func putStringArray(_ items: [String], depth: Int) {
            if items.isEmpty { putASCII("[\n\n"); putIndent(depth); put(0x5D); return }
            putASCII("[\n")
            for i in 0..<items.count {
                if i > 0 { putASCII(",\n") }
                putIndent(depth + 1); putEscapedString(items[i])
            }
            put(0x0A); putIndent(depth); put(0x5D)
        }
        func putWindowIdArray(_ items: [WindowId], depth: Int) {
            if items.isEmpty { putASCII("[\n\n"); putIndent(depth); put(0x5D); return }
            putASCII("[\n")
            for i in 0..<items.count {
                if i > 0 { putASCII(",\n") }
                putIndent(depth + 1); putUInt(items[i])
            }
            put(0x0A); putIndent(depth); put(0x5D)
        }

        // Top-level Status object (keys in exact alphabetical order)
        putASCII("{\n")
        var f0 = true
        putKey("accessibilityTrusted", depth: 1, first: &f0); putBool(accessibilityGranted)
        putKey("animationDurationMs", depth: 1, first: &f0); putDouble(config.animationDurationMs)
        if let issues = configIssues {
            putKey("configIssues", depth: 1, first: &f0)
            putASCII("{\n")
            var fi = true
            putKey("count", depth: 2, first: &fi); putInt(issues.count)
            putKey("lines", depth: 2, first: &fi); putStringArray(issues.lines, depth: 2)
            put(0x0A); putIndent(1); put(0x7D)
        }
        putKey("delivery", depth: 1, first: &f0)
        putASCII("{\n")
        var fd = true
        putKey("gaveUp", depth: 2, first: &fd); putWindowIdArray(delivery.gaveUp, depth: 2)
        putKey("outstanding", depth: 2, first: &fd)
        if delivery.outstanding.isEmpty {
            putASCII("[\n\n"); putIndent(2); put(0x5D)
        } else {
            putASCII("[\n")
            for i in 0..<delivery.outstanding.count {
                if i > 0 { putASCII(",\n") }
                let w = delivery.outstanding[i]
                putIndent(3); putASCII("{\n")
                var fw = true
                putKey("id", depth: 4, first: &fw); putUInt(w.id)
                putKey("owner", depth: 4, first: &fw); putEscapedString(w.owner)
                putKey("stage", depth: 4, first: &fw); putEscapedString(w.stage.rawValue)
                put(0x0A); putIndent(3); put(0x7D)
            }
            put(0x0A); putIndent(2); put(0x5D)
        }
        putKey("settling", depth: 2, first: &fd); putBool(delivery.settling)
        putKey("unplaced", depth: 2, first: &fd)
        if delivery.unplaced.isEmpty {
            putASCII("[\n\n"); putIndent(2); put(0x5D)
        } else {
            putASCII("[\n")
            for i in 0..<delivery.unplaced.count {
                if i > 0 { putASCII(",\n") }
                let u = delivery.unplaced[i]
                putIndent(3); putASCII("{\n")
                var fu = true
                putKey("id", depth: 4, first: &fu); putUInt(u.id)
                putKey("owner", depth: 4, first: &fu); putEscapedString(u.owner)
                putKey("reason", depth: 4, first: &fu); putEscapedString(u.reason.rawValue)
                if let req = u.requested {
                    putKey("requested", depth: 4, first: &fu); putBox(req, depth: 4)
                }
                if let shown = u.shown {
                    putKey("shown", depth: 4, first: &fu); putBox(shown, depth: 4)
                }
                put(0x0A); putIndent(3); put(0x7D)
            }
            put(0x0A); putIndent(2); put(0x5D)
        }
        put(0x0A); putIndent(1); put(0x7D)

        putKey("executablePath", depth: 1, first: &f0); putEscapedString(Self.resolvedExecutablePath)
        if let focused = focusedWindowID {
            putKey("focusedWindow", depth: 1, first: &f0); putUInt(focused)
        }
        putKey("innerGap", depth: 1, first: &f0); putDouble(config.innerGap)
        putKey("monitors", depth: 1, first: &f0)
        let storeMonitors = store.monitors
        if storeMonitors.isEmpty {
            putASCII("[\n\n"); putIndent(1); put(0x5D)
        } else {
            let hasPins = !pins.providers.isEmpty
            let hasSuspended = !suspendedDisplays.isEmpty
            var apps: [String] = []
            apps.reserveCapacity(8)
            putASCII("[\n")
            for mi in 0..<storeMonitors.count {
                if mi > 0 { putASCII(",\n") }
                let monitor = storeMonitors[mi]
                let active = store.activeWorkspaceIndex(for: monitor.id)
                let workspaces = store.workspaces(for: monitor.id)
                putIndent(2); putASCII("{\n")
                var fm = true
                if let uuid = monitor.uuid {
                    putKey("displayUUID", depth: 3, first: &fm); putEscapedString(uuid)
                }
                putKey("id", depth: 3, first: &fm); putUInt(UInt64(monitor.id))
                if let space = spaceOfDisplay[monitor.id] {
                    putKey("nativeSpace", depth: 3, first: &fm); putInt(space)
                }
                putKey("publicationSuspended", depth: 3, first: &fm)
                putBool(hasSuspended && suspendedDisplays.contains(monitor.id))
                putKey("visibleColumns", depth: 3, first: &fm); putInt(visibleColumns(on: monitor.id))
                putKey("workArea", depth: 3, first: &fm); putBox(monitor.workArea, depth: 3)
                putKey("workspaces", depth: 3, first: &fm)
                if workspaces.isEmpty {
                    putASCII("[\n\n"); putIndent(3); put(0x5D)
                } else {
                    putASCII("[\n")
                    for wi in 0..<workspaces.count {
                        if wi > 0 { putASCII(",\n") }
                        let workspace = workspaces[wi]
                        apps.removeAll(keepingCapacity: true)
                        for column in workspace.state.columns {
                            for id in column {
                                if let owner = catalog.records[id]?.ownerName, !apps.contains(owner) {
                                    apps.append(owner)
                                }
                            }
                        }
                        if !workspace.floating.isEmpty {
                            for id in workspace.floating.keys.sorted() {
                                if let owner = catalog.records[id]?.ownerName, !apps.contains(owner) {
                                    apps.append(owner)
                                }
                            }
                        }
                        if apps.count > 1 { apps.sort() }
                        putIndent(4); putASCII("{\n")
                        var fw = true
                        putKey("active", depth: 5, first: &fw); putBool(wi == active)
                        putKey("applications", depth: 5, first: &fw); putStringArray(apps, depth: 5)
                        putKey("columns", depth: 5, first: &fw)
                        let columns = workspace.state.columns
                        if columns.isEmpty {
                            putASCII("[\n\n"); putIndent(5); put(0x5D)
                        } else {
                            putASCII("[\n")
                            for ci in 0..<columns.count {
                                if ci > 0 { putASCII(",\n") }
                                putIndent(6); putWindowIdArray(columns[ci], depth: 6)
                            }
                            put(0x0A); putIndent(5); put(0x5D)
                        }
                        putKey("floating", depth: 5, first: &fw)
                        if workspace.floating.isEmpty {
                            putASCII("[\n\n"); putIndent(5); put(0x5D)
                        } else {
                            putASCII("[\n")
                            var fi = 0
                            for id in workspace.floating.keys.sorted() {
                                if fi > 0 { putASCII(",\n") }
                                putIndent(6); putUInt(id)
                                fi += 1
                            }
                            put(0x0A); putIndent(5); put(0x5D)
                        }
                        if let focused = workspace.state.focused {
                            putKey("focused", depth: 5, first: &fw); putUInt(focused)
                        }
                        putKey("grid", depth: 5, first: &fw)
                        putASCII(workspace.grid.isOn ? "\"on\"" : "\"off\"")
                        putKey("id", depth: 5, first: &fw); putInt(workspace.id)
                        if hasPins, let pinned = layoutPin(monitor: monitor.id, workspaceIndex: wi)?.window {
                            putKey("pinned", depth: 5, first: &fw); putUInt(pinned)
                        }
                        putKey("viewport", depth: 5, first: &fw); putDouble(workspace.state.viewport)
                        put(0x0A); putIndent(4); put(0x7D)
                    }
                    put(0x0A); putIndent(3); put(0x5D)
                }
                put(0x0A); putIndent(2); put(0x7D)
            }
            put(0x0A); putIndent(1); put(0x5D)
        }
        putKey("outerGap", depth: 1, first: &f0); putDouble(config.outerGap)
        putKey("overview", depth: 1, first: &f0)
        putASCII("{\n")
        var fo = true
        putKey("captures", depth: 2, first: &fo)
        if captures.isEmpty {
            putASCII("[\n\n"); putIndent(2); put(0x5D)
        } else {
            putASCII("[\n")
            for ci in 0..<captures.count {
                if ci > 0 { putASCII(",\n") }
                let c = captures[ci]
                putIndent(3); putASCII("{\n")
                var fc = true
                if let firstMs = c.firstFrameMs {
                    putKey("firstFrameMs", depth: 4, first: &fc); putDouble(firstMs)
                }
                putKey("frames", depth: 4, first: &fc); putInt(c.frames)
                putKey("id", depth: 4, first: &fc); putUInt(c.id)
                put(0x0A); putIndent(3); put(0x7D)
            }
            put(0x0A); putIndent(2); put(0x5D)
        }
        if let openMs {
            putKey("openMs", depth: 2, first: &fo); putDouble(openMs)
        }
        if let reveal {
            putKey("reveal", depth: 2, first: &fo)
            putASCII("{\n")
            var fr = true
            putKey("activeReady", depth: 3, first: &fr); putInt(reveal.activeReady)
            putKey("activeTotal", depth: 3, first: &fr); putInt(reveal.activeTotal)
            putKey("afterMs", depth: 3, first: &fr); putDouble(reveal.afterMs)
            putKey("monitor", depth: 3, first: &fr); putUInt(UInt64(reveal.monitor))
            putKey("ready", depth: 3, first: &fr); putInt(reveal.ready)
            putKey("timedOut", depth: 3, first: &fr); putBool(reveal.timedOut)
            putKey("wanted", depth: 3, first: &fr); putInt(reveal.wanted)
            put(0x0A); putIndent(2); put(0x7D)
        }
        put(0x0A); putIndent(1); put(0x7D)
        putKey("overviewOpen", depth: 1, first: &f0); putBool(overlay?.isOpen ?? false)
        if let panel = panelStatus {
            putKey("panel", depth: 1, first: &f0)
            putASCII("{\n")
            var fp = true
            putKey("maximized", depth: 2, first: &fp); putBool(panel.maximized)
            putKey("open", depth: 2, first: &fp); putBool(panel.open)
            putKey("reservedWidth", depth: 2, first: &fp); putDouble(panel.reservedWidth)
            putKey("width", depth: 2, first: &fp); putDouble(panel.width)
            if let windowId = panel.selected {
                putKey("windowId", depth: 2, first: &fp); putUInt(windowId)
            }
            put(0x0A); putIndent(1); put(0x7D)
        }
        putKey("permissions", depth: 1, first: &f0)
        putASCII("{\n")
        var fp = true
        putKey("accessibility", depth: 2, first: &fp); putBool(accessibilityGranted)
        if let brokerApp {
            putKey("brokerApp", depth: 2, first: &fp); putEscapedString(brokerApp)
        }
        putKey("missing", depth: 2, first: &fp); putStringArray(missingPermissions, depth: 2)
        putKey("screenRecording", depth: 2, first: &fp); putBool(captureAuthorized)
        put(0x0A); putIndent(1); put(0x7D)
        putKey("registrations", depth: 1, first: &f0)
        putASCII("{\n")
        var fr = true
        putKey("observers", depth: 2, first: &fr); putInt(reg.observers)
        putKey("streams", depth: 2, first: &fr); putInt(reg.streams)
        put(0x0A); putIndent(1); put(0x7D)
        putKey("screenCaptureAuthorized", depth: 1, first: &f0); putBool(captureAuthorized)
        if let space = activeSpaceID {
            putKey("space", depth: 1, first: &f0); putInt(space)
        }
        putKey("visibleColumns", depth: 1, first: &f0); putInt(config.visibleColumns)
        putASCII("\n}")
        return String(decoding: UnsafeBufferPointer(start: buf, count: len), as: UTF8.self)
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

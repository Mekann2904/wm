import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

public struct NewWindowDraft {
    public let windowID: WindowId
    public let pid: pid_t
    public let element: AXUIElement
    public let appElement: AXUIElement
    public let ownerName: String
    public let title: String?
    public let classification: WindowClass
    public let frame: Box
}

public final class WindowCatalog {
    public private(set) var records: [WindowId: WindowRecord] = [:]
    private let ownPID = getpid()

    public var floatingWindowIDs: Set<WindowId> = []

    private let windowList: (Set<WindowId>) -> [AXKernel.CGWindowSnapshot]?

    public init(windowList: @escaping (Set<WindowId>) -> [AXKernel.CGWindowSnapshot]? = { _ in
        AXKernel.windowList()
    }) {
        self.windowList = windowList
    }

    var readScan: ((Set<WindowId>, Set<WindowId>) -> Scan)?
    private(set) var windowServerIDs: Set<WindowId>?
    private(set) var recycledIDs: Set<WindowId> = []
    private(set) var lastScanFailed = false

    public static let scanQueue = DispatchQueue(
        label: "mac-overflow-overview.catalog-scan", qos: .utility
    )

    public struct Scan {
        let knownAtScanStart: Set<WindowId>
        let seen: Set<WindowId>
        let frameUpdates: [WindowId: Box]
        let discovered: [WindowRecord]
        let observedAt: CFAbsoluteTime
        let offScreen: Set<WindowId>
        var listed: Set<WindowId>? = []
        var ownerPIDs: [WindowId: pid_t] = [:]
    }

    public func refresh() {
        scanGeneration &+= 1
        apply(
            performScan(
                knownAtScanStart: Set(records.keys),
                floatingWindowIDs: floatingWindowIDs,
                frameSnapshot: records.mapValues(\.frame)
            )
        )
    }

    public func refreshAsync(completion: @escaping (Bool) -> Void) {
        scanGeneration &+= 1
        let generation = scanGeneration
        let knownAtScanStart = Set(records.keys)
        let floatingWindows = floatingWindowIDs
        let frameSnapshot = records.mapValues(\.frame)
        Trace.log("catalog scan")
        WindowCatalog.scanQueue.async { [weak self] in
            guard let self else { return }
            let scan = self.performScan(
                knownAtScanStart: knownAtScanStart,
                floatingWindowIDs: floatingWindows,
                frameSnapshot: frameSnapshot
            )
            DispatchQueue.main.async {
                let applied = generation == self.scanGeneration
                if applied { self.apply(scan) }
                completion(applied)
            }
        }
    }

    private var scanGeneration = 0

    static func layoutSurfaceIntake(
        _ snapshots: [AXKernel.CGWindowSnapshot],
        ownPID: pid_t
    ) -> (
        byPID: [pid_t: [AXKernel.CGWindowSnapshot]],
        layers: [WindowId: Int],
        offScreen: Set<WindowId>,
        ownerPIDs: [WindowId: pid_t]
    ) {
        var byPID: [pid_t: [AXKernel.CGWindowSnapshot]] = [:]
        var layers: [WindowId: Int] = [:]
        var offScreen: Set<WindowId> = []
        var ownerPIDs: [WindowId: pid_t] = [:]
        for snapshot in snapshots {
            layers[snapshot.id] = snapshot.layer
            ownerPIDs[snapshot.id] = snapshot.pid
            if !snapshot.onScreen {
                offScreen.insert(snapshot.id)
            }
            guard snapshot.layer == 0,
                snapshot.pid != ownPID,
                snapshot.pid > 0
            else { continue }
            byPID[snapshot.pid, default: []].append(snapshot)
        }
        return (byPID, layers, offScreen, ownerPIDs)
    }

    static func knownFrameUpdates(
        _ entries: [AXKernel.CGWindowSnapshot],
        known: Set<WindowId>,
        frameSnapshot: [WindowId: Box]
    ) -> (updates: [WindowId: Box], seen: Set<WindowId>) {
        var updates: [WindowId: Box] = [:]
        var seen: Set<WindowId> = []
        for entry in entries where known.contains(entry.id) {
            if let frame = entry.bounds, frame != frameSnapshot[entry.id] {
                updates[entry.id] = frame
            }
            seen.insert(entry.id)
        }
        return (updates, seen)
    }

    private func performScan(
        knownAtScanStart: Set<WindowId>,
        floatingWindowIDs: Set<WindowId>,
        frameSnapshot: [WindowId: Box]
    ) -> Scan {
        if let readScan { return readScan(knownAtScanStart, floatingWindowIDs) }
        let observedAt = CFAbsoluteTimeGetCurrent()
        var seen: Set<WindowId> = []
        var frameUpdates: [WindowId: Box] = [:]
        var discovered: [WindowRecord] = []
        var offScreen: Set<WindowId> = []
        var listedWindowIDs = Set<WindowId>()
        var listedOwnerPIDs: [WindowId: pid_t] = [:]
        var pidCount = 0
        var frameReadCount = 0

        guard let list = windowList(knownAtScanStart) else {
            return Scan(
                knownAtScanStart: knownAtScanStart,
                seen: seen,
                frameUpdates: frameUpdates,
                discovered: discovered,
                observedAt: observedAt,
                offScreen: offScreen,
                listed: nil
            )
        }

        var byPID: [pid_t: [AXKernel.CGWindowSnapshot]] = [:]
        var layers: [WindowId: Int] = [:]
        let intake = WindowCatalog.layoutSurfaceIntake(list, ownPID: ownPID)
        byPID = intake.byPID
        layers = intake.layers
        offScreen.formUnion(intake.offScreen)
        listedOwnerPIDs = intake.ownerPIDs

        for (pid, entries) in byPID {
            if WindowCatalog.isUnmanagedProcess(pid: pid) { continue }
            pidCount += 1
            listedWindowIDs.formUnion(entries.map(\.id))
            let appElement = AXUIElementCreateApplication(pid)
            AXKernel.applyMessagingTimeout(appElement)
            var windowsRef: CFTypeRef?
            let axWindows: [AXUIElement]
            if AXUIElementCopyAttributeValue(
                appElement,
                kAXWindowsAttribute as CFString,
                &windowsRef
            ) == .success, let windowsRef {
                axWindows = windowsRef as? [AXUIElement] ?? []
            } else {
                axWindows = []
            }

            let boundsFallback: [WindowId: Box] = {
                var result: [WindowId: Box] = [:]
                for entry in entries {
                    if let bounds = entry.bounds {
                        result[entry.id] = bounds
                    }
                }
                return result
            }()

            let known = WindowCatalog.knownFrameUpdates(
                entries, known: knownAtScanStart, frameSnapshot: frameSnapshot
            )
            frameUpdates.merge(known.updates) { _, new in new }
            seen.formUnion(known.seen)

            for element in axWindows {
                guard let id = AXKernel.windowIDIfWindow(element) else { continue }
                if knownAtScanStart.contains(id) {
                    if seen.contains(id) { continue }
                    frameReadCount += 1
                    if let frame = AXKernel.frame(of: element), frame != frameSnapshot[id] {
                        frameUpdates[id] = frame
                    }
                    seen.insert(id)
                    continue
                }
                let subrole = AXKernel.stringValue(element, kAXSubroleAttribute as String) ?? ""
                var classification = Self.classify(
                    subrole: subrole,
                    layer: layers[id] ?? 0,
                    bounds: boundsFallback[id],
                    element: element
                )
                if classification == .tiled, floatingWindowIDs.contains(id) {
                    classification = .floatingTracked
                }

                guard classification != .unmanaged else { continue }
                let owner = entries.first?.ownerName
                    ?? AXKernel.stringValue(appElement, kAXTitleAttribute as String)
                    ?? "pid \(pid)"
                let title = AXKernel.stringValue(element, kAXTitleAttribute as String) ?? ""
                let frame: Box
                if let bounds = boundsFallback[id] {
                    frame = bounds
                } else {
                    frameReadCount += 1
                    frame = AXKernel.frame(of: element) ?? Box()
                }
                AXKernel.applyMessagingTimeout(element)
                let record = WindowRecord(
                    windowID: id,
                    pid: pid,
                    element: element,
                    appElement: appElement,
                    ownerName: owner,
                    title: title,
                    classification: classification,
                    frame: frame,
                    isNativeFullscreen: AXKernel.boolValue(element, kAXFullScreenAttribute as String) == true
                )
                discovered.append(record)
                seen.insert(id)
            }

            let listed = Set(entries.map(\.id))
            for id in WindowCatalog.scanRescuedIds(
                listed: listed,
                seen: seen,
                known: knownAtScanStart
            ) {
                seen.insert(id)
                if let bounds = boundsFallback[id] {
                    frameUpdates[id] = frameUpdates[id] ?? bounds
                }
            }
        }

        let walkEnd = CFAbsoluteTimeGetCurrent()
        Trace.log(
            "scan walk apps=\(pidCount) discovered=\(discovered.count)"
                + " axframes=\(frameReadCount) total=\(Trace.ms(observedAt, walkEnd))"
        )
        return Scan(
            knownAtScanStart: knownAtScanStart,
            seen: seen,
            frameUpdates: frameUpdates,
            discovered: discovered,
            observedAt: observedAt,
            offScreen: offScreen,
            listed: listedWindowIDs,
            ownerPIDs: listedOwnerPIDs
        )
    }

    private(set) var lastScanReportedChange = true

    private func apply(_ scan: Scan) {
        windowServerIDs = scan.listed.map { $0.union(scan.seen) }
        lastScanFailed = scan.listed == nil
        recycledIDs = []
        if scan.listed != nil {
            for (id, listedOwner) in scan.ownerPIDs where scan.knownAtScanStart.contains(id) {
                guard listedOwner > 0, let record = records[id], record.pid > 0,
                    listedOwner != record.pid,
                    record.createdAt < scan.observedAt
                else { continue }
                recycledIDs.insert(id)
            }
        }
        var restoredAny = false
        var minimizedAny = false
        for record in scan.discovered where records[record.windowID] == nil {
            records[record.windowID] = record
        }
        for (id, frame) in scan.frameUpdates {
            guard let record = records[id], scan.observedAt >= record.frameObservedAt else { continue }
            record.frame = frame
            record.frameObservedAt = scan.observedAt
        }
        for id in scan.seen {
            catalogicallyKnown.insert(id)
        }
        for id in scan.seen where !scan.offScreen.contains(id) {
            guard let record = records[id], record.presumedMinimized else { continue }
            record.presumedMinimized = false
            restoredAny = true
            Trace.log("window restored id=\(id) owner=\(record.ownerName)")
        }
        for id in scan.offScreen {
            guard let record = records[id], !record.presumedMinimized else { continue }
            record.presumedMinimized = true
            minimizedAny = true
            Trace.log("window minimized id=\(id) owner=\(record.ownerName)")
        }
        let missing = scan.knownAtScanStart.subtracting(scan.seen)
        lastScanReportedChange = !scan.frameUpdates.isEmpty
            || !scan.discovered.isEmpty
            || restoredAny || minimizedAny
            || !recycledIDs.isEmpty
            || (scan.listed != nil && !missing.isEmpty && !SessionSight.blind)
        if scan.listed != nil, !missing.isEmpty, !SessionSight.blind {
            for id in missing where catalogicallyKnown.contains(id) {
                records[id] = nil
                catalogicallyKnown.remove(id)
            }
        }
    }

    private var catalogicallyKnown: Set<WindowId> = Set()

    static func scanRescuedIds(
        listed: Set<WindowId>,
        seen: Set<WindowId>,
        known: Set<WindowId>
    ) -> Set<WindowId> {
        listed.intersection(known).subtracting(seen)
    }

    public func register(_ record: WindowRecord) {
        guard records[record.windowID] == nil else { return }
        records[record.windowID] = record
        catalogicallyKnown.insert(record.windowID)
    }

    public func forget(_ id: WindowId) {
        records[id] = nil
        catalogicallyKnown.remove(id)
    }

    func isRecycled(_ id: WindowId) -> Bool {
        recycledIDs.contains(id)
    }

    static func fastPathTiled(subrole: String, layer: Int) -> Bool {
        subrole == kAXStandardWindowSubrole && isLayoutSurface(layer: layer)
    }

    static func isLayoutSurface(layer: Int) -> Bool {
        layer == 0
    }

    static func creationReadiness(subrole: String, frame: Box?) -> Bool {
        guard !subrole.isEmpty else { return false }
        guard let frame, frame.width > 0, frame.height > 0 else { return false }
        return true
    }

    enum CreatedWindowOutcome {
        case draft(NewWindowDraft)
        case unmanaged
        case warmup
    }

    static func isWineExecutableName(_ basename: String) -> Bool {
        basename.lowercased().hasPrefix("wine")
    }

    static func isUnmanagedProcess(pid: pid_t) -> Bool {
        guard let executable = NSRunningApplication(processIdentifier: pid)?.executableURL
        else { return false }
        return isWineExecutableName(executable.lastPathComponent)
    }

    static func isNonWindowRole(_ role: String) -> Bool {
        !role.isEmpty && role != kAXWindowRole as String
    }

    static func classifyCreated(_ element: AXUIElement) -> CreatedWindowOutcome {
        let role = AXKernel.stringValue(element, kAXRoleAttribute as String) ?? ""
        if isNonWindowRole(role) { return .unmanaged }
        guard let id = AXKernel.windowIDIfWindow(role: role, element) else { return .warmup }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0, pid != getpid() else {
            return .warmup
        }
        if WindowCatalog.isUnmanagedProcess(pid: pid) {
            return .unmanaged
        }
        let appElement = AXUIElementCreateApplication(pid)
        AXKernel.applyMessagingTimeout(appElement)
        AXKernel.applyMessagingTimeout(element)
        let subrole = AXKernel.stringValue(element, kAXSubroleAttribute as String) ?? ""
        guard let info = AXKernel.windowServerInfo(id),
            WindowCatalog.creationReadiness(subrole: subrole, frame: info.bounds)
        else { return .warmup }
        let ownerName = info.ownerName.isEmpty ? "pid \(pid)" : info.ownerName
        if WindowCatalog.fastPathTiled(subrole: subrole, layer: info.layer) {
            return .draft(
                NewWindowDraft(
                    windowID: id,
                    pid: pid,
                    element: element,
                    appElement: appElement,
                    ownerName: ownerName,
                    title: nil,
                    classification: .tiled,
                    frame: info.bounds
                )
            )
        }
        let classification = WindowCatalog.classify(
            subrole: subrole,
            layer: info.layer,
            bounds: info.bounds,
            element: element
        )
        guard classification != .unmanaged else { return .unmanaged }
        let title = AXKernel.stringValue(element, kAXTitleAttribute as String)
        return .draft(
            NewWindowDraft(
                windowID: id,
                pid: pid,
                element: element,
                appElement: appElement,
                ownerName: ownerName,
                title: title,
                classification: classification,
                frame: info.bounds
            )
        )
    }

    private static let themeWidgetControlServiceBundleID =
        "com.apple.appkit.xpc.ThemeWidgetControlViewService"

    static func isThemeWidgetControlMirror(
        subrole: String,
        bounds: Box?,
        childBundleIdentifiers: [String]
    ) -> Bool {
        guard subrole == kAXDialogSubrole, let bounds else { return false }
        let creationGeometry = abs(bounds.width - 66) <= 2
            && abs(bounds.height - 20) <= 2
        let settledServiceChild = bounds.width > 0 && bounds.width <= 100
            && bounds.height > 0 && bounds.height <= 50
            && childBundleIdentifiers.contains(themeWidgetControlServiceBundleID)
        return creationGeometry || settledServiceChild
    }

    private static func childBundleIdentifiers(of element: AXUIElement) -> [String] {
        AXKernel.elementArrayValue(element, kAXChildrenAttribute as String).compactMap { child in
            var childPID: pid_t = 0
            guard AXUIElementGetPid(child, &childPID) == .success, childPID > 0 else {
                return nil
            }
            return NSRunningApplication(processIdentifier: childPID)?.bundleIdentifier
        }
    }

    static func classify(subrole: String, layer: Int, bounds: Box?, element: AXUIElement) -> WindowClass {
        guard isLayoutSurface(layer: layer) else { return .unmanaged }
        guard let bounds, bounds.width > 0, bounds.height > 0 else {
            return .unmanaged
        }
        switch subrole {
        case kAXStandardWindowSubrole:
            return .tiled
        case kAXDialogSubrole, kAXSystemDialogSubrole, kAXFloatingWindowSubrole, "AXUtilityWindow":
            if isThemeWidgetControlMirror(
                subrole: subrole,
                bounds: bounds,
                childBundleIdentifiers: []
            ) {
                return .unmanaged
            }
            if subrole == kAXDialogSubrole, bounds.width <= 100, bounds.height <= 50,
                isThemeWidgetControlMirror(
                    subrole: subrole,
                    bounds: bounds,
                    childBundleIdentifiers: childBundleIdentifiers(of: element)
                )
            {
                return .unmanaged
            }
            return AXKernel.hasMainWindowControls(element) ? .tiled : .floatingTracked
        case kAXSheetRole:
            return .floatingTracked
        default:
            return .unmanaged
        }
    }
}

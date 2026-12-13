import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import WmCore

package struct RememberedSurface {
    package init(pid: pid_t, cause: Cause, since: CFAbsoluteTime) {
        self.pid = pid
        self.cause = cause
        self.since = since
    }
    package enum Cause: Equatable {
        case awaitingAX
        case unmanagedProcess
        case nonWindowRole(String)
        case unclassifiableSubrole(String)
    }

    let pid: pid_t
    package let cause: Cause
    package let since: CFAbsoluteTime

    package static let giveUpAfter: CFTimeInterval = 5

    package func isBlocked(at now: CFAbsoluteTime) -> Bool {
        cause != .awaitingAX || now - since >= Self.giveUpAfter
    }

    package func renewed(at now: CFAbsoluteTime, for cause: Cause) -> RememberedSurface {
        guard self.cause == .awaitingAX else {
            return RememberedSurface(pid: pid, cause: cause, since: now)
        }
        if cause != .awaitingAX {
            return RememberedSurface(pid: pid, cause: cause, since: since)
        }
        return self
    }
}

package struct SurfaceDelta {
    package var added: [pid_t: [CGWindowSnapshot]] = [:]
    package var evicted: [WindowId] = []
}

public final class WindowCatalog {
    public private(set) var records: [WindowId: WindowRecord] = [:]
    private let ownPID = getpid()

    package private(set) var floatingOwners: [WindowId: Set<String>] = [:]

    private let windowList: (Set<WindowId>) -> [CGWindowSnapshot]?

    public init(windowList: @escaping (Set<WindowId>) -> [CGWindowSnapshot]? = { _ in
        AXKernel.windowList()
    }) {
        self.windowList = windowList
    }

    public var floatingWindowIDs: Set<WindowId> {
        Set(floatingOwners.keys)
    }

    package func claimFloating(_ id: WindowId, owner: String) {
        floatingOwners[id, default: []].insert(owner)
    }

    func releaseFloating(_ id: WindowId, owner: String) {
        floatingOwners[id]?.remove(owner)
        if floatingOwners[id]?.isEmpty == true {
            floatingOwners[id] = nil
        }
    }

    func releaseFloating(owner: String) {
        for id in floatingOwners.filter({ $0.value.contains(owner) }).keys {
            releaseFloating(id, owner: owner)
        }
    }

    package var readScan: ((Set<WindowId>, Set<WindowId>) -> Scan)?
    private(set) var windowServerIDs: Set<WindowId>?
    private(set) var recycledIDs: Set<WindowId> = []
    private(set) var lastScanFailed = false
    private(set) var verdictStreak = 0
    private(set) var lastScanVerdict = PresencePolicy.Verdict(allowsRemoval: true, streak: 0)
    private var lastScanObservedAt: CFAbsoluteTime?
    var livenessProbe: (WindowId) -> CGWindowSnapshot? = { id in
        guard let info = AXKernel.windowServerInfo(id) else { return nil }
        return CGWindowSnapshot(
            id: id, pid: info.ownerPID, layer: info.layer, ownerName: info.ownerName,
            bounds: info.bounds, onScreen: true)
    }

    public static let scanQueue = DispatchQueue(
        label: "wm.catalog-scan", qos: .utility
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

        package init(
            knownAtScanStart: Set<WindowId>,
            seen: Set<WindowId>,
            frameUpdates: [WindowId: Box],
            discovered: [WindowRecord],
            observedAt: CFAbsoluteTime,
            offScreen: Set<WindowId>,
            listed: Set<WindowId>? = [],
            ownerPIDs: [WindowId: pid_t] = [:]
        ) {
            self.knownAtScanStart = knownAtScanStart
            self.seen = seen
            self.frameUpdates = frameUpdates
            self.discovered = discovered
            self.observedAt = observedAt
            self.offScreen = offScreen
            self.listed = listed
            self.ownerPIDs = ownerPIDs
        }

    }

    public func refresh() {
        scanGeneration &+= 1
        let knownAtScanStart = Set(records.keys)
        let floatingWindows = floatingWindowIDs
        let frameSnapshot = records.mapValues(\.frame)
        let scan = WindowCatalog.scanQueue.sync {
            performScan(
                knownAtScanStart: knownAtScanStart,
                floatingWindowIDs: floatingWindows,
                frameSnapshot: frameSnapshot
            )
        }
        apply(scan)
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

    package static func surfaceDelta(
        byPID: [pid_t: [CGWindowSnapshot]],
        listed: Set<WindowId>,
        known: Set<WindowId>,
        remembered: [WindowId: RememberedSurface],
        now: CFAbsoluteTime
    ) -> SurfaceDelta {
        var delta = SurfaceDelta()
        for id in remembered.keys where !listed.contains(id) {
            delta.evicted.append(id)
        }
        for (pid, entries) in byPID {
            for entry in entries {
                let blocked = remembered[entry.id].map { $0.pid == pid && $0.isBlocked(at: now) } ?? false
                if known.contains(entry.id) || blocked { continue }
                delta.added[pid, default: []].append(entry)
            }
        }
        return delta
    }

    package static func layoutSurfaceIntake(
        _ snapshots: [CGWindowSnapshot],
        ownPID: pid_t
    ) -> (
        byPID: [pid_t: [CGWindowSnapshot]],
        layers: [WindowId: Int],
        offScreen: Set<WindowId>,
        ownerPIDs: [WindowId: pid_t]
    ) {
        var byPID: [pid_t: [CGWindowSnapshot]] = [:]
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

    private var surfaces: [WindowId: RememberedSurface] = [:]

    private func remember(
        _ id: WindowId, pid: pid_t, now: CFAbsoluteTime, cause: RememberedSurface.Cause
    ) {
        guard let existing = surfaces[id], existing.pid == pid else {
            surfaces[id] = RememberedSurface(pid: pid, cause: cause, since: now)
            return
        }
        surfaces[id] = existing.renewed(at: now, for: cause)
    }

    package static func knownFrameUpdates(
        _ entries: [CGWindowSnapshot],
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

        let intake = WindowCatalog.layoutSurfaceIntake(list, ownPID: ownPID)
        offScreen = intake.offScreen
        let listed = Set(intake.ownerPIDs.keys)
        for (_, entries) in intake.byPID {
            let known = WindowCatalog.knownFrameUpdates(
                entries, known: knownAtScanStart, frameSnapshot: frameSnapshot
            )
            frameUpdates.merge(known.updates) { _, new in new }
            seen.formUnion(known.seen)
        }

        let delta = WindowCatalog.surfaceDelta(
            byPID: intake.byPID,
            listed: listed,
            known: knownAtScanStart,
            remembered: surfaces,
            now: observedAt
        )
        for id in delta.evicted { surfaces[id] = nil }
        var addedCount = 0
        var walked = 0
        for (pid, entries) in delta.added.sorted(by: { $0.key < $1.key }) {
            let ids = Set(entries.map(\.id))
            addedCount += ids.count
            if WindowCatalog.isUnmanagedProcess(pid: pid) {
                for id in ids {
                    remember(id, pid: pid, now: observedAt, cause: .unmanagedProcess)
                }
                continue
            }
            walked += 1
            var boundsFallback: [WindowId: Box] = [:]
            for entry in entries {
                if let bounds = entry.bounds { boundsFallback[entry.id] = bounds }
            }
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
            let owner = entries.first?.ownerName
                ?? AXKernel.stringValue(appElement, kAXTitleAttribute as String)
                ?? "pid \(pid)"
            var resolved = Set<WindowId>()
            for element in axWindows {
                guard let id = AXKernel.windowID(element), ids.contains(id) else { continue }
                resolved.insert(id)
                let role = AXKernel.stringValue(element, kAXRoleAttribute as String) ?? ""
                let subrole = AXKernel.stringValue(element, kAXSubroleAttribute as String) ?? ""
                let bounds = boundsFallback[id]
                guard !WindowCatalog.isNonWindowRole(role) else {
                    remember(id, pid: pid, now: observedAt, cause: .nonWindowRole(role))
                    continue
                }
                guard WindowCatalog.creationReadiness(subrole: subrole, frame: bounds) else {
                    remember(id, pid: pid, now: observedAt, cause: .awaitingAX)
                    continue
                }
                var classification = WindowCatalog.classify(
                    subrole: subrole,
                    layer: intake.layers[id] ?? 0,
                    bounds: bounds,
                    element: element
                )
                Trace.log(
                    "scan classify id=\(id) pid=\(pid) owner=\(owner) subrole=\(subrole) layer=\(intake.layers[id] ?? 0) -> \(classification)"
                )
                guard classification != .unmanaged else {
                    remember(id, pid: pid, now: observedAt, cause: .unclassifiableSubrole(subrole))
                    continue
                }
                if classification == .tiled, floatingWindowIDs.contains(id) {
                    classification = .floatingTracked
                }
                AXKernel.applyMessagingTimeout(element)
                let record = WindowRecord(
                    windowID: id,
                    pid: pid,
                    element: element,
                    appElement: appElement,
                    ownerName: owner,
                    title: AXKernel.stringValue(element, kAXTitleAttribute as String) ?? "",
                    classification: classification,
                    frame: bounds ?? Box(),
                    isNativeFullscreen: AXKernel.boolValue(element, kAXFullScreenAttribute as String) == true
                )
                discovered.append(record)
                seen.insert(id)
                surfaces[id] = nil
            }
            for id in ids.subtracting(resolved) {
                remember(id, pid: pid, now: observedAt, cause: .awaitingAX)
            }
        }

        Trace.log(
            "scan diff listed=\(listed.count) added=\(addedCount) walked=\(walked)"
                + " discovered=\(discovered.count) total=\(Trace.ms(observedAt, CFAbsoluteTimeGetCurrent()))"
        )
        return Scan(
            knownAtScanStart: knownAtScanStart,
            seen: seen,
            frameUpdates: frameUpdates,
            discovered: discovered,
            observedAt: observedAt,
            offScreen: offScreen,
            listed: listed,
            ownerPIDs: intake.ownerPIDs
        )
    }

    package private(set) var lastScanReportedChange = true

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
        // A record this scan discovered is stored before the scan's findings are applied, so
        // that a window the listing reports off-screen (minimized, or on a Space that is not
        // shown) is stored off-screen and is left for the Space that shows it to adopt.
        if scan.listed != nil {
            for record in scan.discovered
            where scan.seen.contains(record.windowID) && records[record.windowID] == nil {
                records[record.windowID] = record
            }
        }
        var restoredAny = false
        var minimizedAny = false
        for (id, frame) in scan.frameUpdates {
            guard let record = records[id], scan.observedAt >= record.frameObservedAt else { continue }
            record.frame = frame
            record.frameObservedAt = scan.observedAt
        }
        for id in scan.seen where !scan.offScreen.contains(id) {
            guard let record = records[id], record.offScreen else { continue }
            record.offScreen = false
            restoredAny = true
            Trace.log("window restored id=\(id) owner=\(record.ownerName)")
        }
        for id in scan.offScreen {
            guard let record = records[id], !record.offScreen else { continue }
            record.offScreen = true
            minimizedAny = true
            Trace.log("window minimized id=\(id) owner=\(record.ownerName)")
        }
        let missing = scan.knownAtScanStart.subtracting(scan.seen)
        lastScanReportedChange = !scan.frameUpdates.isEmpty
            || !scan.discovered.isEmpty
            || restoredAny || minimizedAny
            || !recycledIDs.isEmpty
            || (scan.listed != nil && !missing.isEmpty && !SessionSight.blind)
        guard scan.listed != nil else {
            lastScanVerdict = PresencePolicy.Verdict(
                allowsRemoval: false, streak: verdictStreak)
            return
        }
        guard lastScanObservedAt != scan.observedAt else { return }
        lastScanObservedAt = scan.observedAt
        let verdict = PresencePolicy.verdict(
            missing: missing.count,
            total: scan.knownAtScanStart.count,
            sessionUnavailable: SessionSight.blind,
            streak: verdictStreak
        )
        verdictStreak = verdict.streak
        lastScanVerdict = verdict
        guard verdict.allowsRemoval else { return }
        for id in missing {
            guard livenessProbe(id) == nil else { continue }
            records[id] = nil
        }
    }

    public func register(_ record: WindowRecord) {
        guard records[record.windowID] == nil else { return }
        records[record.windowID] = record
    }

    public func forget(_ id: WindowId) {
        records[id] = nil
    }

    func isRecycled(_ id: WindowId) -> Bool {
        recycledIDs.contains(id)
    }

    package static func fastPathTiled(subrole: String, layer: Int) -> Bool {
        subrole == kAXStandardWindowSubrole && isLayoutSurface(layer: layer)
    }

    package static func isLayoutSurface(layer: Int) -> Bool {
        layer == 0
    }

    package static func creationReadiness(subrole: String, frame: Box?) -> Bool {
        guard !subrole.isEmpty else { return false }
        guard let frame, frame.width > 0, frame.height > 0 else { return false }
        return true
    }

    enum CreatedWindowOutcome {
        case draft(NewWindowDraft)
        case unmanaged
        case warmup
    }

    package static func isWineExecutableName(_ basename: String) -> Bool {
        basename.lowercased().hasPrefix("wine")
    }

    package static let systemPromptBundleIdentifiers: Set<String> = [
        "com.apple.accessibility.universalAccessAuthWarn",
        "com.apple.UserNotificationCenter",
        "com.apple.coreservices.uiagent",
    ]

    package static func isUnmanagedProcess(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return isSystemPrompt(app) || isWineExecutableName(app.executableURL?.lastPathComponent ?? "")
    }

    static func isSystemPrompt(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        return isSystemPrompt(app)
    }

    private static func isSystemPrompt(_ app: NSRunningApplication) -> Bool {
        systemPromptBundleIdentifiers.contains(app.bundleIdentifier ?? "")
    }

    package static func isNonWindowRole(_ role: String) -> Bool {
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
        Trace.log(
            "classify id=\(id) pid=\(pid) owner=\(ownerName) subrole=\(subrole) layer=\(info.layer) -> \(classification)"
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

    package static func isThemeWidgetControlMirror(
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

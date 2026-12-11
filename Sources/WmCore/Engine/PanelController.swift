import AppKit
import Foundation

enum PanelLoss: Equatable {
    case expected
    case expectedSeenAlive
}

/// The kernel's own side panel until the Panel plugin takes the region's claim: the slot
/// policy, adoption, launch, recovery, the dock's frames and the strip's data, behind the
/// `RegionOwner` port. It holds the panel's state; the engine holds none.
final class PanelController {
    unowned let engine: Engine

    typealias PanelState = Engine.PanelState
    typealias PanelCloseStreak = Engine.PanelCloseStreak
    typealias PanelAction = Engine.PanelAction

    // The panel's state; the engine keeps none of it.
    var panel: PanelState?
    var panelMonitorID: MonitorId?
    var panelLaunchPending: Bool = false
    var panelContentSince: CFAbsoluteTime?
    var pendingPanelDecision: Set<WindowId> = []
    var panelDecisionDeadlines: [WindowId: AnyObject] = [:]
    var panelLastLaunchAt: [Int: CFAbsoluteTime] = [:]
    var panelLaunch: (String, [String]) throws -> Void = PanelController.openPanelProcess
    var panelAppIsRunning: (String) -> Bool
    var panelCloseStreak: [Int: PanelCloseStreak] = [:]
    var panelLoss: [WindowId: PanelLoss] = [:]
    var panelRefillDelayOverride: CFTimeInterval?
    var panelRefillDeadline: AnyObject?
    var panelDestroyGraces: [WindowId: AnyObject] = [:]
    var panelLaunchAttempts: Int = 0
    var panelWidthsByDisplay: [DisplayIdentity: Double] = [:]
    var panelMaximized: Bool = false

    init(engine: Engine, appIsRunning: @escaping (String) -> Bool) {
        self.engine = engine
        panelAppIsRunning = appIsRunning
    }

    var panelEnabled: Bool {
        !engine.config.panel.apps.isEmpty
    }

    func panelMonitor() -> MonitorInfo? {
        if let panelMonitorID, let monitor = engine.store.monitor(with: panelMonitorID) {
            return monitor
        }
        return engine.store.monitors.first
    }

    func panelDisplay(for record: WindowRecord) -> MonitorInfo? {
        let center = Point(
            x: record.frame.x + record.frame.width / 2,
            y: record.frame.y + record.frame.height / 2
        )
        if let monitor = engine.store.monitor(at: Point(x: record.frame.x + 1, y: record.frame.y + 1))
            ?? engine.store.monitor(at: center) {
            return monitor
        }
        if let space = record.spaceID {
            return engine.store.monitors.first { engine.spaceOfDisplay[$0.id] == space }
        }
        return nil
    }

    func openPanelDisplay() -> MonitorInfo? {
        if let focusedWindowID = engine.focusedWindowID, let record = engine.catalog.records[focusedWindowID],
            let monitor = panelDisplay(for: record) {
            return monitor
        }
        if let point = engine.pointerLocation(), let monitor = engine.store.monitor(at: point) {
            return monitor
        }
        return panelMonitor()
    }

    func panelReservedWidth(for monitor: MonitorInfo) -> Double {
        panelWidth(for: monitor) + max(engine.config.innerGap, 0)
    }

    func panelReservesWidth(on monitor: MonitorInfo) -> Bool {
        guard let panel, panel.open else { return false }
        if panel.windows[panel.selected] == nil {
            guard panelLaunchPending || panelContentSince != nil else { return false }
        }
        if panelMaximized { return false }
        return monitor.id == panelMonitor()?.id
    }

    func panelShownFrame(for monitor: MonitorInfo) -> Box {
        if panelMaximized {
            return monitor.workArea.insetBy(max(engine.config.outerGap, 0))
        }
        return panelFrame(for: monitor)
    }

    static func panelEffectiveWidth(
        workAreaWidth: Double,
        fraction: Double,
        absolute: Double
    ) -> Double {
        guard fraction > 0 else {
            return clampedPanelWidth(absolute, workAreaWidth: workAreaWidth)
        }
        return min(max((workAreaWidth * fraction).rounded(), 160), 4096)
    }

    func panelWidth(for monitor: MonitorInfo) -> Double {
        if let saved = panelWidthsByDisplay[monitor.display] {
            return Engine.clampedPanelWidth(saved, workAreaWidth: monitor.workArea.width)
        }
        return Engine.panelEffectiveWidth(
            workAreaWidth: monitor.workArea.width,
            fraction: engine.config.panel.widthFraction,
            absolute: engine.config.panel.width
        )
    }

    static func panelFrame(workArea: Box, outerGap: Double, width: Double) -> Box {
        let gap = max(outerGap, 0)
        return Box(
            x: workArea.x + workArea.width - gap - width,
            y: workArea.y + gap,
            width: width,
            height: max(workArea.height - gap * 2, 1)
        )
    }

    func panelFrame(for monitor: MonitorInfo) -> Box {
        Engine.panelFrame(
            workArea: monitor.workArea,
            outerGap: engine.config.outerGap,
            width: panelWidth(for: monitor)
        )
    }

    static func slideCoverRegion(workArea: Box, dockLeftEdge: Double?) -> Box {
        var cover = workArea
        guard let dockLeftEdge, dockLeftEdge - workArea.x > 100 else { return cover }
        cover.width = dockLeftEdge - workArea.x
        return cover
    }

    func slideCoverRegion(for monitor: MonitorInfo) -> Box? {
        guard let reservation = regionReservation, reservation.reserves,
              reservation.monitor == monitor.id else { return nil }
        return Engine.slideCoverRegion(
            workArea: monitor.workArea,
            dockLeftEdge: Engine.panelFrame(
                workArea: monitor.workArea, outerGap: engine.config.outerGap, width: reservation.width
            ).x
        )
    }

    static func panelRecordMatches(
        record: WindowRecord,
        bundleIdentifier: String,
        ownerName: String
    ) -> Bool {
        if !bundleIdentifier.isEmpty,
            record.resolvedBundleIdentifier() == bundleIdentifier
        {
            return true
        }
        if !ownerName.isEmpty, record.ownerName == ownerName {
            return true
        }
        return false
    }

    static func panelTitleMatches(title: String, titleContains: String) -> Bool {
        titleContains.isEmpty || title.localizedCaseInsensitiveContains(titleContains)
    }

    static func panelAppMatches(record: WindowRecord, title: String, app: Config.PanelAppConfig) -> Bool {
        guard panelRecordMatches(
            record: record,
            bundleIdentifier: app.bundleIdentifier,
            ownerName: app.ownerName
        ) else { return false }
        return panelTitleMatches(title: title, titleContains: app.titleContains)
    }

    func isPanelWindow(_ id: WindowId) -> Bool {
        panel?.windows.values.contains(id) ?? false
    }

    /// The side panel's dock is the build's reserved region: the monitor that
    /// shows it when it is the one asked for.
    func reservedRegionMonitor(on monitor: MonitorId) -> MonitorId? {
        panelMonitor()?.id == monitor ? monitor : nil
    }

    func regionMonitor(window: WindowId?, at point: Point?) -> MonitorId? {
        guard let monitor = regionReservation?.monitor else { return nil }
        if let window, regionWindow(window) { return monitor }
        if let point, regionContains(point) { return monitor }
        return nil
    }

    func panelSelectedWindow() -> WindowId? {
        guard let state = panel else { return nil }
        return state.windows[state.selected]
    }

    static let panelTitleGraceSeconds: Double = 0.4

    static func panelSlot(
        record: WindowRecord,
        title: String,
        apps: [Config.PanelAppConfig],
        occupied: Set<Int>
    ) -> Int? {
        for (index, app) in apps.enumerated() where !occupied.contains(index) {
            if panelAppMatches(record: record, title: title, app: app) {
                return index
            }
        }
        return nil
    }

    func panelSlot(for record: WindowRecord) -> Int? {
        let occupied = panel.map { Set($0.windows.keys) } ?? Set<Int>()
        return Engine.panelSlot(
            record: record,
            title: record.title,
            apps: engine.config.panel.apps,
            occupied: occupied
        )
    }

    func matchesPanelApp(_ record: WindowRecord) -> Bool {
        engine.config.panel.apps.contains {
            Engine.panelRecordMatches(
                record: record,
                bundleIdentifier: $0.bundleIdentifier,
                ownerName: $0.ownerName
            )
        }
    }

    func canAdoptPanel(_ record: WindowRecord, locations: WindowLocations? = nil) -> Bool {
        panelEnabled && record.isTiled
            && !engine.isOwned(record.windowID)
            && engine.assignment(of: record.windowID, in: locations) == nil
            && panelSlot(for: record) != nil
            && engine.admissionTarget(
                for: record,
                to: panelDisplay(for: record) ?? panelMonitor(),
                locations: locations
            ) != nil
    }

    static func frameSitsAtDock(frame: Box, dock: Box) -> Bool {
        abs(frame.x + frame.width - (dock.x + dock.width)) <= 4
            && frame.y >= dock.y - 4
            && frame.y + frame.height <= dock.y + dock.height + 4
            && frame.height >= dock.height * 0.5
    }

    static func panelBackgroundClaim(
        parked: Bool,
        atDock: Bool,
        titleMarked: Bool,
        launchPending: Bool
    ) -> Bool {
        launchPending || titleMarked || parked || atDock
    }

    func panelClaimEligible(_ record: WindowRecord) -> Bool {
        guard let monitor = panelDisplay(for: record) ?? panelMonitor() else { return false }
        let titleMarked = panelSlot(for: record)
            .map { !engine.config.panel.apps[$0].titleContains.isEmpty } ?? false
        return Engine.panelBackgroundClaim(
            parked: engine.parker.isParked(record.frame, monitors: engine.store.monitors),
            atDock: Engine.frameSitsAtDock(frame: record.frame, dock: panelFrame(for: monitor)),
            titleMarked: titleMarked,
            launchPending: panelLaunchPending
        )
    }

    func canBackgroundAdoptPanel(_ record: WindowRecord, locations: WindowLocations? = nil) -> Bool {
        canAdoptPanel(record, locations: locations) && panelClaimEligible(record)
    }

    @discardableResult
    func adoptPanelWindowsIfVacant(explicit: Bool = false, locations provided: WindowLocations? = nil) -> Bool {
        guard panelEnabled else { return false }
        let locations = provided ?? engine.placementSnapshot()
        let candidates = engine.catalog.records.values
            .filter { explicit ? canAdoptPanel($0, locations: locations) : canBackgroundAdoptPanel($0, locations: locations) }
            .sorted { left, right in
                let leftParked = engine.parker.isParked(left.frame, monitors: engine.store.monitors)
                let rightParked = engine.parker.isParked(right.frame, monitors: engine.store.monitors)
                if leftParked != rightParked { return leftParked }
                return left.windowID < right.windowID
            }
        var adopted = false
        for record in candidates {
            if adoptPanel(record) { adopted = true }
        }
        return adopted
    }

    @discardableResult
    func adoptPanel(_ record: WindowRecord) -> Bool {
        guard canAdoptPanel(record),
            let monitor = panelDisplay(for: record) ?? panelMonitor(),
            let target = engine.admissionTarget(for: record, to: monitor), let slot = panelSlot(for: record)
        else { return false }
        if panel == nil { panel = Engine.PanelState() }
        panelMonitorID = monitor.id
        engine.stampAdmission(record, target: target)
        panel?.windows[slot] = record.windowID
        panelLoss[record.windowID] = nil
        let dockedAt = engine.clock()
        var streak = panelCloseStreak[slot] ?? Engine.PanelCloseStreak(closes: 0, dockedAt: dockedAt)
        streak.dockedAt = dockedAt
        panelCloseStreak[slot] = streak
        panelLaunchPending = false
        panelContentSince = nil
        let atDock = Engine.frameSitsAtDock(frame: record.frame, dock: panelFrame(for: monitor))
        panelLog("dock slot=\(slot) id=\(record.windowID) owner=\(record.ownerName) atDock=\(atDock)")
        if slot == panel?.selected, panel?.open == true {
            engine.applyFrame(record.windowID, panelFrame(for: monitor))
            engine.relayoutAll(animated: false)
        } else if panel?.open != true, atDock {
            panel?.selected = slot
            panel?.open = true
            resetPanelCloseBudget()
            engine.applyFrame(record.windowID, panelFrame(for: monitor))
            engine.relayoutAll(animated: false)
        } else {
            engine.applyFrame(record.windowID, engine.parkFrame(for: record, monitor: monitor, corner: .bottomRight))
        }
        engine.regionChanged.send()
        engine.persistState()
        return true
    }

    func disposition(of record: WindowRecord, titleKnown: Bool) -> RegionDisposition {
        if matchesPanelApp(record) {
            let slotText = panelSlot(for: record).map(String.init) ?? "nil"
            let monitorText = panelMonitor().map { String($0.id) } ?? "nil"
            let admitText = engine.admissionTarget(for: record, to: panelMonitor()) != nil
            Trace.log(
                "panel created id=\(record.windowID) title=\"\(record.title)\" known=\(titleKnown)"
                    + " slot=\(slotText) launch=\(panelLaunchPending) open=\(panel?.open == true)"
                    + " canAdopt=\(canAdoptPanel(record)) claim=\(panelClaimEligible(record))"
                    + " admit=\(admitText) monitor=\(monitorText)"
            )
        }
        if canBackgroundAdoptPanel(record), let monitor = panelDisplay(for: record) ?? panelMonitor() {
            return .claim(monitor.id)
        }
        if panelWantsTitleDecision(record, titleKnown: titleKnown) {
            pendingPanelDecision.insert(record.windowID)
            schedulePanelDecisionDeadline(record)
            return .pending
        }
        return .unowned
    }

    func claim(_ record: WindowRecord) -> Bool {
        adoptPanel(record)
    }

    func panelWantsTitleDecision(_ record: WindowRecord, titleKnown: Bool) -> Bool {
        guard !titleKnown || record.title.isEmpty else { return false }
        guard panelEnabled, record.isTiled,
            engine.tiledAssignment(of: record.windowID) == nil,
            !isPanelWindow(record.windowID),
            engine.admissionTarget(for: record, to: panelDisplay(for: record) ?? panelMonitor()) != nil
        else { return false }
        let occupied = panel.map { Set($0.windows.keys) } ?? Set<Int>()
        return engine.config.panel.apps.enumerated().contains { index, app in
            !occupied.contains(index)
                && !app.titleContains.isEmpty
                && Engine.panelRecordMatches(
                    record: record,
                    bundleIdentifier: app.bundleIdentifier,
                    ownerName: app.ownerName
                )
        }
    }

    /// The owner waits one grace period for the window's title; the wait ends with the period,
    /// with the title, or with the window, whichever comes first.
    func schedulePanelDecisionDeadline(_ record: WindowRecord) {
        let id = record.windowID
        endPanelDecisionDeadline(id)
        panelDecisionDeadlines[id] = engine.deadlines.schedule(Engine.panelTitleGraceSeconds) { [weak self] in
            guard let self else { return }
            self.panelDecisionDeadlines[id] = nil
            // The id may name another window by now: the wait belongs to the record that began it.
            guard self.engine.catalog.records[id] === record, self.pendingPanelDecision.contains(id) else { return }
            defer { self.engine.commit(at: .event) }
            self.engine.regionTitleRead(id)
        }
    }

    func endPanelDecisionDeadline(_ id: WindowId) {
        if let deadline = panelDecisionDeadlines.removeValue(forKey: id) {
            engine.deadlines.cancel(deadline)
        }
    }

    func claimVacant(explicit: Bool, locations: WindowLocations?) -> Bool {
        adoptPanelWindowsIfVacant(explicit: explicit, locations: locations)
    }

    func settle(now: CFAbsoluteTime, changed: Bool, locations: WindowLocations?) {
        guard changed else {
            panelRecoverySweep(now: now)
            return
        }
        sweepDeadPanelWindows()
        adoptPanelWindowsIfVacant(locations: locations)
        panelRecoverySweep(now: now)
    }

    func layoutPublished(on monitor: MonitorInfo) {
        showPanelFrames(on: monitor)
    }

    func settingsChanged() {
        if !panelEnabled {
            if panel != nil { clearPanel() }
            panelLaunchPending = false
        } else if panel != nil {
            reconcilePanelSlots()
        }
    }

    func resizeBegan(_ id: WindowId) -> (() -> Void)? {
        guard let monitor = panelMonitor() else { return nil }
        let width = panelWidthsByDisplay[monitor.display]
        return { [weak self] in self?.panelWidthsByDisplay[monitor.display] = width }
    }

    func resizePreviewed(_ id: WindowId) {
        guard !panelMaximized else { return }
        previewPanelUserResize(id)
    }

    func resizeEnded(_ id: WindowId) {
        if panelMaximized {
            togglePanelMaximize()
            return
        }
        applyPanelUserResize(id)
    }

    func gestureCancelled(_ id: WindowId) {
        snapPanelBackToDock()
    }

    func boundaryResized(on monitor: MonitorInfo, delta: Double, live: Bool) {
        if live {
            previewPanelBoundaryResize(delta: delta, monitor: monitor)
        } else {
            applyPanelBoundaryResize(delta: delta, monitor: monitor)
        }
    }

    private struct Context: Codable {
        var panel: Engine.PanelState?
        var width: Double?
        var maximized: Bool
    }

    /// The owner's state for a context, encoded. The tests build one to install.
    static func contextState(panel: Engine.PanelState?, width: Double?, maximized: Bool) -> RegionContextState? {
        let context = Context(panel: panel, width: width, maximized: maximized)
        guard let encoded = try? JSONEncoder().encode(context) else { return nil }
        return RegionContextState(encoded: encoded)
    }

    private func decode(_ state: RegionContextState?) -> Context? {
        state.flatMap { try? JSONDecoder().decode(Context.self, from: $0.encoded) }
    }

    func contextWillArchive(on monitor: MonitorId) -> RegionContextState? {
        let docked = monitor == panelMonitor()?.id
        return Self.contextState(
            panel: docked ? panel : nil,
            width: engine.store.monitor(with: monitor).flatMap { panelWidthsByDisplay[$0.display] },
            maximized: docked && panelMaximized
        )
    }

    func contextWithoutWindows(on display: DisplayIdentity?) -> RegionContextState? {
        Self.contextState(panel: nil, width: display.flatMap { panelWidthsByDisplay[$0] }, maximized: false)
    }

    func archivedWidth(in state: RegionContextState?) -> Double? {
        decode(state)?.width
    }

    func archivedWindows(in state: RegionContextState?) -> [WindowId] {
        decode(state)?.panel.map { Array($0.windows.values) } ?? []
    }

    var widthsByDisplay: [DisplayIdentity: Double] {
        panelWidthsByDisplay
    }

    func restoreWidths(_ widths: [DisplayIdentity: Double]) {
        for (display, width) in widths {
            panelWidthsByDisplay[display] = width
        }
    }

    func restoreWidth(_ width: Double, for display: DisplayIdentity) {
        panelWidthsByDisplay[display] = width
    }

    func shutdownRestore(on monitor: MonitorInfo) -> (frame: Box, windows: [WindowId])? {
        guard panelMonitorID == monitor.id else { return nil }
        return (panelShownFrame(for: monitor), panel.map { Array($0.windows.values) } ?? [])
    }

    func contextInstalled(_ state: RegionContextState?, on monitor: MonitorId, surviving: (WindowId) -> Bool) {
        let context = decode(state)
        if let display = engine.store.monitor(with: monitor)?.display {
            panelWidthsByDisplay[display] = context?.width
        }
        guard monitor == panelMonitor()?.id else { return }
        let wasOpen = panel?.open == true
        panel = context?.panel
        for id in panel.map({ Array($0.windows.values) }) ?? [] {
            panelLoss[id] = nil
        }
        resetPanelCloseBudgetOnRestore(wasOpen: wasOpen)
        panelMaximized = context?.maximized ?? false
        for (slot, id) in panel?.windows ?? [:] where !surviving(id) {
            panel?.windows[slot] = nil
        }
    }

    func displaysWillChange(from old: [MonitorInfo], to new: [MonitorInfo], affected: inout Set<MonitorId>, retired: inout Set<MonitorId>) {
        for id in panel.map({ Array($0.windows.values) }) ?? [] {
            panelLoss[id] = .expected
        }
        guard panel != nil, old.first?.displayIdentity != new.first?.displayIdentity else { return }
        let oldByIdentity = Dictionary(uniqueKeysWithValues: old.map { ($0.displayIdentity, $0) })
        let newByIdentity = Dictionary(uniqueKeysWithValues: new.map { ($0.displayIdentity, $0) })
        if let primary = old.first {
            retired.insert(primary.id)
            if let next = newByIdentity[primary.displayIdentity] { affected.insert(next.id) }
        }
        if let primary = new.first {
            affected.insert(primary.id)
            if let previous = oldByIdentity[primary.displayIdentity] { retired.insert(previous.id) }
        }
    }

    func setOpen(_ open: RegionOpen) {
        switch open {
        case .on: setPanel(.on)
        case .off: setPanel(.off)
        case .toggle: setPanel(.toggle)
        }
    }

    func cycle(_ delta: Int) {
        cyclePanel(delta)
    }

    func windowForgotten(_ id: WindowId) {
        pendingPanelDecision.remove(id)
        endPanelDecisionDeadline(id)
        endPanelDestroyGrace(id)
    }

    func windowDestroyed(_ id: WindowId) {
        panelWindowDied(id)
    }

    func cover(of workArea: Box, on monitor: MonitorInfo) -> Box? {
        slideCoverRegion(for: monitor)
    }

    func titleReadCompleted(_ id: WindowId) -> Bool {
        guard pendingPanelDecision.contains(id) else { return false }
        pendingPanelDecision.remove(id)
        endPanelDecisionDeadline(id)
        guard let record = engine.catalog.records[id] else { return false }
        return canBackgroundAdoptPanel(record)
    }

    @discardableResult
    func ensurePanelWindow(explicit: Bool = true) -> Bool {
        if adoptPanelWindowsIfVacant(explicit: explicit), panelSelectedWindow() != nil {
            return true
        }
        return launchPanelApp(slot: panel?.selected ?? 0)
    }

    @discardableResult
    func launchPanelApp(slot: Int) -> Bool {
        guard panelEnabled, engine.config.panel.apps.indices.contains(slot) else { return false }
        panelLaunchAttempts += 1
        panelLaunchPending = true
        notePanelContentRecovery(slot: slot)
        if let last = panelLastLaunchAt[slot],
            engine.clock() - last < 3.0
        {
            return true
        }
        let app = engine.config.panel.apps[slot]
        guard !app.bundleIdentifier.isEmpty else {
            panelLog("slot \(slot) has no window and no launchable bundle id")
            giveUpPanelContentRecovery()
            return false
        }
        let message = "launching slot=\(slot) \(app.bundleIdentifier) \(app.launchArgument)"
        let extra = app.launchArgument.split(separator: " ").map(String.init)
        let arguments = ["-n", "-b", app.bundleIdentifier] + (extra.isEmpty ? [] : ["--args"] + extra)
        do {
            try panelLaunch(message, arguments)
        } catch {
            panelLog("launch failed: \(error.localizedDescription)")
            giveUpPanelContentRecovery()
            return false
        }
        panelLastLaunchAt[slot] = engine.clock()
        return true
    }

    static func openPanelProcess(_ message: String, _ arguments: [String]) throws {
        FileHandle.standardError.write(
            Data("[wm] panel: \(message)\n".utf8)
        )
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = arguments
        try process.run()
    }

    static func panelAppRunning(_ bundleIdentifier: String) -> Bool {
        return NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleIdentifier }
    }

    @discardableResult
    func setPanel(_ action: Engine.PanelAction) -> Bool {
        defer { engine.commit(at: .command) }
        guard panelEnabled else { return false }
        panelLog("action=\(action) windows=\(panel?.windows.count ?? 0)")
        switch action {
        case .on:
            setPanelOpen(true)
        case .off:
            panelLaunchPending = false
            setPanelOpen(false)
        case .toggle:
            let opening = !(panel?.open ?? false)
            if !opening { panelLaunchPending = false }
            setPanelOpen(opening)
        }
        return true
    }

    func cyclePanel(_ delta: Int) {
        defer { engine.commit(at: .command) }
        guard panelEnabled, engine.config.panel.apps.count > 1 else { return }
        let count = engine.config.panel.apps.count
        let current = panel?.selected ?? 0
        let next = ((current + delta) % count + count) % count
        guard next != current else { return }
        if panel == nil { panel = Engine.PanelState() }
        let wasMaximized = panelMaximized
        resetPanelCloseBudget()
        selectPanelSlot(next)
        panelLog("select slot=\(next)")
        showPanelFrames()
        if wasMaximized {
            engine.relayoutAll(animated: engine.transitionsAnimate)
        }
        if panel?.open == true, panel?.windows[next] == nil {
            notePanelContentRecovery(slot: next)
            _ = ensurePanelWindow(explicit: false)
        }
        engine.regionChanged.send()
        engine.persistState()
    }

    private func selectPanelSlot(_ slot: Int) {
        panel?.selected = slot
        panelMaximized = false
    }

    private func setPanelOpen(_ open: Bool) {
        if panel == nil { panel = Engine.PanelState() }
        if open { resetPanelCloseBudget() }
        guard let state = panel, state.open != open else { return }
        panel?.open = open
        panelMaximized = false
        panelLog("open=\(open) slot=\(state.selected) window=\(String(describing: state.windows[state.selected] ?? nil))")
        if open {
            if state.windows[state.selected] == nil {
                panelMonitorID = openPanelDisplay()?.id
                _ = ensurePanelWindow()
            } else {
                engine.relayoutAll(animated: engine.transitionsAnimate)
            }
            engine.raiseReservedRegionAboveSolitaryPin()
        } else {
            endPanelRefill()
            panelContentSince = nil
            engine.relayoutAll(animated: engine.transitionsAnimate)
        }
        engine.regionChanged.send()
        engine.persistState()
    }

    func showPanelFrames(on monitor: MonitorInfo? = nil) {
        guard let state = panel, let dock = panelMonitor(),
            monitor == nil || monitor?.id == dock.id
        else { return }
        for (slot, id) in state.windows {
            let target: Box?
            if slot == state.selected, state.open {
                target = panelShownFrame(for: dock)
            } else if let record = engine.catalog.records[id] {
                target = engine.parkFrame(for: record, monitor: dock, corner: .bottomRight)
            } else {
                target = nil
            }
            guard let target, engine.lastApplied[id] != target else { continue }
            engine.applyFrame(id, target)
        }
    }

    func setPanelMaximize(on: Bool) {
        defer { engine.commit(at: .command) }
        guard panelEnabled, let state = panel, state.open,
            state.windows[state.selected] != nil,
            panelMaximized != on
        else { return }
        togglePanelMaximize()
    }

    func togglePanelMaximize() {
        defer { engine.commit(at: .command) }
        guard panelEnabled, let state = panel, state.open,
            state.windows[state.selected] != nil
        else { return }
        panelMaximized.toggle()
        panelLog("maximize=\(panelMaximized) slot=\(state.selected)")
        if panelMaximized {
            engine.noteDecoration(.hide)
        }
        engine.relayoutAll(animated: engine.transitionsAnimate)
        engine.regionChanged.send()
        engine.persistState()
    }

    static func clampedPanelWidth(_ width: Double, workAreaWidth: Double) -> Double {
        min(max(width, 160), min(workAreaWidth * 0.6, 4096))
    }

    static func panelWidthFromBoundaryDelta(
        _ delta: Double,
        currentWidth: Double,
        workAreaWidth: Double
    ) -> Double {
        clampedPanelWidth(currentWidth - delta, workAreaWidth: workAreaWidth)
    }

    func previewPanelBoundaryResize(delta: Double, monitor: MonitorInfo) {
        guard panelReservesWidth(on: monitor), panelMonitor()?.id == monitor.id,
            let record = panelSelectedWindow().flatMap({ engine.catalog.records[$0] })
        else { return }
        let width = Engine.panelWidthFromBoundaryDelta(
            delta,
            currentWidth: panelWidth(for: monitor),
            workAreaWidth: monitor.workArea.width
        )
        guard abs(width - panelWidth(for: monitor)) > 0.5 else { return }
        panelWidthsByDisplay[monitor.display] = width
        engine.relayoutAll(animated: false)
        engine.applyFrame(record.windowID, panelFrame(for: monitor))
    }

    func applyPanelBoundaryResize(delta: Double, monitor: MonitorInfo) {
        guard panelReservesWidth(on: monitor), panelMonitor()?.id == monitor.id else { return }
        let width = Engine.panelWidthFromBoundaryDelta(
            delta,
            currentWidth: panelWidth(for: monitor),
            workAreaWidth: monitor.workArea.width
        )
        guard abs(width - panelWidth(for: monitor)) > 0.5 else {
            snapPanelBackToDock()
            engine.relayout(monitor: monitor, animated: false)
            return
        }
        panelLog("boundary resize delta=\(delta) width=\(width)")
        panelWidthsByDisplay[monitor.display] = width
        if let id = panelSelectedWindow() {
            engine.applyFrame(id, panelFrame(for: monitor))
        }
        engine.relayoutAll(animated: false)
        engine.regionChanged.send()
        engine.persistState()
    }

    func previewPanelUserResize(_ id: WindowId) {
        guard let state = panel, panelSelectedWindow() == id, state.open,
            let monitor = panelMonitor(), let record = engine.catalog.records[id]
        else { return }
        let width = Engine.clampedPanelWidth(
            record.frame.width,
            workAreaWidth: monitor.workArea.width
        )
        guard abs(width - panelWidth(for: monitor)) > 0.5 else { return }
        panelWidthsByDisplay[monitor.display] = width
        engine.relayoutAll(animated: false)
    }

    func applyPanelUserResize(_ id: WindowId) {
        guard let state = panel, panelSelectedWindow() == id, state.open,
            let monitor = panelMonitor(), let record = engine.catalog.records[id]
        else {
            snapPanelBackToDock()
            return
        }
        let width = Engine.clampedPanelWidth(
            record.frame.width,
            workAreaWidth: monitor.workArea.width
        )
        guard abs(width - panelWidth(for: monitor)) > 0.5 else {
            snapPanelBackToDock()
            return
        }
        panelLog("resize id=\(id) width=\(width)")
        panelWidthsByDisplay[monitor.display] = width
        engine.applyFrame(id, panelFrame(for: monitor))
        engine.relayoutAll(animated: false)
        engine.regionChanged.send()
        engine.persistState()
    }

    func snapPanelBackToDock() {
        guard let state = panel, let monitor = panelMonitor(),
            let id = state.windows[state.selected]
        else { return }
        if state.open {
            engine.applyFrame(id, panelShownFrame(for: monitor))
        } else if let record = engine.catalog.records[id] {
            engine.applyFrame(id, engine.parkFrame(for: record, monitor: monitor, corner: .bottomRight))
        }
    }

    func sweepDeadPanelWindows(alive: [WindowId: Box]? = nil) {
        guard let state = panel, !state.windows.isEmpty else { return }
        let ids = Set(state.windows.values)
        let living = alive ?? engine.readWindowServerFrames(ids)
        for id in ids {
            switch (living[id], panelLoss[id]) {
            case (nil, _):
                panelWindowDestroyed(id)
            case (_?, .expected):
                panelLoss[id] = .expectedSeenAlive
            case (_?, .expectedSeenAlive):
                panelLoss[id] = nil
            case (_?, nil):
                break
            }
        }
    }

    func panelWindowDestroyed(_ id: WindowId) {
        let expectedLoss = panelLoss.removeValue(forKey: id) != nil
        guard let state = panel,
            let slot = state.windows.first(where: { $0.value == id })?.key
        else { return }
        panelLog("window destroyed slot=\(slot) id=\(id) open=\(state.open) expected=\(expectedLoss)")
        engine.forgetWindowRecord(id)
        engine.applier.forget(window: id)
        engine.changes.windowRemoved(id)
        panel?.windows[slot] = nil
        panelLaunchPending = false
        panelLastLaunchAt[slot] = nil
        if slot == state.selected {
            panelMaximized = false
            if state.open {
                notePanelContentRecovery(slot: slot)
                if !expectedLoss, panelCloseBudgetSpent(slot: slot, at: engine.clock()) {
                    panelLog("close budget spent slot=\(slot)")
                    giveUpPanelContentRecovery()
                } else {
                    if panelMonitor() != nil {
                        schedulePanelRefill(slot: slot)
                    }
                    engine.relayoutAll(animated: false)
                }
            }
        }
        engine.regionChanged.send()
    }

    func schedulePanelRefill(slot: Int) {
        guard engine.config.panel.apps.indices.contains(slot) else { return }
        guard let monitor = panelMonitor() else { return }
        let appRunning = panelAppIsRunning(engine.config.panel.apps[slot].bundleIdentifier)
        let dockDisplay = monitor.display
        let delay = panelRefillDelayOverride ?? Engine.panelRefillDelay(appRunning: appRunning)
        endPanelRefill()
        panelRefillDeadline = engine.deadlines.schedule(delay) { [weak self] in
            guard let self else { return }
            self.panelRefillDeadline = nil
            guard self.panelContentSince != nil,
                self.engine.panelMonitor()?.display == dockDisplay
            else { return }
            guard self.panel != nil else {
                self.rearmPanelRefillWhileAway(slot: slot)
                return
            }
            self.engine.panelRefillDueNow(slot: slot)
        }
    }

    func endPanelRefill() {
        if let deadline = panelRefillDeadline {
            engine.deadlines.cancel(deadline)
        }
        panelRefillDeadline = nil
    }

    private func rearmPanelRefillWhileAway(slot: Int) {
        guard let since = panelContentSince,
            engine.clock() - since < Engine.panelRecoveryTimeout
        else { return }
        schedulePanelRefill(slot: slot)
    }

    /// Refills the slot whose window was lost, whichever slot is selected now.
    func panelRefillDueNow(slot: Int) {
        guard let state = panel else { return }
        guard state.open, state.windows[slot] == nil else {
            panelContentSince = nil
            return
        }
        resetPanelCloseBudgetIfAppGone(slot: slot)
        _ = launchPanelApp(slot: slot)
    }

    func panelRecoverySweep(now: CFTimeInterval) {
        guard let since = panelContentSince,
            now - since >= Engine.panelRecoveryTimeout
        else { return }
        if let state = panel, state.open, state.windows[state.selected] == nil {
            resetPanelCloseBudgetIfAppGone(slot: state.selected)
        }
        giveUpPanelContentRecovery()
    }

    private func giveUpPanelContentRecovery() {
        guard let state = panel, state.open,
            state.windows[state.selected] == nil,
            let since = panelContentSince
        else { return }
        panelLog("recovery gave up slot=\(state.selected) since=\(since)")
        panelContentSince = nil
        panelLaunchPending = false
        panelLoss.removeAll()
        setPanelOpen(false)
    }

    private func panelCloseBudgetSpent(slot: Int, at now: CFAbsoluteTime) -> Bool {
        guard engine.config.panel.apps.indices.contains(slot) else { return false }
        if !panelAppIsRunning(engine.config.panel.apps[slot].bundleIdentifier) {
            panelCloseStreak[slot] = nil
            return false
        }
        var streak = panelCloseStreak[slot] ?? Engine.PanelCloseStreak(closes: 0, dockedAt: now)
        if now - streak.dockedAt >= Engine.panelCloseSettle {
            streak.closes = 0
        }
        streak.closes += 1
        panelCloseStreak[slot] = streak
        return streak.closes >= Engine.panelCloseBudget
    }

    private func resetPanelCloseBudgetIfAppGone(slot: Int) {
        guard engine.config.panel.apps.indices.contains(slot) else { return }
        if !panelAppIsRunning(engine.config.panel.apps[slot].bundleIdentifier) {
            panelCloseStreak[slot] = nil
        }
    }

    private func resetPanelCloseBudget() {
        panelCloseStreak.removeAll()
    }

    func resetPanelCloseBudgetOnRestore(wasOpen: Bool) {
        if panel?.open == true, !wasOpen {
            resetPanelCloseBudget()
        }
    }

    func clearPanel() {
        guard let state = panel else { return }
        panel = nil
        panelLaunchPending = false
        endPanelRefill()
        panelContentSince = nil
        panelMaximized = false
        panelCloseStreak.removeAll()
        panelLoss.removeAll()
        if state.open, state.windows[state.selected] != nil {
            engine.relayoutAll(animated: false)
        }
        engine.regionChanged.send()
    }

    func reconcilePanelSlots() {
        guard let state = panel, panelEnabled else { return }
        let selected = min(state.selected, engine.config.panel.apps.count - 1)
        if selected != state.selected {
            selectPanelSlot(selected)
        }
        for (slot, id) in state.windows where !engine.config.panel.apps.indices.contains(slot) {
            panel?.windows[slot] = nil
            engine.forgetWindow(id)
        }
        if panel?.open == true, panel?.windows[selected] == nil {
            notePanelContentRecovery(slot: selected)
            _ = ensurePanelWindow(explicit: false)
        }
    }

    static let panelDestroyGrace: CFTimeInterval = 0.25

    static func panelRefillDelay(appRunning: Bool) -> CFTimeInterval {
        appRunning ? 1.5 : 5.0
    }

    static let panelRecoveryTimeout: CFTimeInterval = 15

    static let panelCloseBudget = 3

    static let panelCloseSettle: CFTimeInterval = 30

    private func notePanelContentRecovery(slot: Int) {
        guard panel?.open == true, slot == panel?.selected,
            panel?.windows[slot] == nil, panelContentSince == nil
        else { return }
        panelContentSince = engine.clock()
    }

    func panelWindowDied(_ id: WindowId) {
        guard isPanelWindow(id) else { return }
        if engine.readWindowServerFrames([id])[id] != nil {
            panelLog("destroy spurious id=\(id) (full list alive; window stays managed)")
            return
        }
        panelLog("destroy grace id=\(id)")
        guard panelDestroyGraces[id] == nil, let monitor = panelMonitor(),
              let record = engine.catalog.records[id] else { return }
        let epoch = engine.contextEpoch(on: monitor.id)
        panelDestroyGraces[id] = engine.deadlines.schedule(Engine.panelDestroyGrace) { [weak self] in
            guard let self else { return }
            self.panelDestroyGraces[id] = nil
            // The id may name another window by now: the grace belongs to the record it was armed for.
            guard self.engine.isCurrent(epoch), self.engine.catalog.records[id] === record else { return }
            if self.engine.readWindowServerFrames([id])[id] != nil {
                self.engine.panelLog("destroy grace overruled id=\(id) (alive; window stays managed)")
                return
            }
            self.engine.panelWindowDestroyed(id)
        }
    }

    func endPanelDestroyGrace(_ id: WindowId) {
        if let grace = panelDestroyGraces.removeValue(forKey: id) {
            engine.deadlines.cancel(grace)
        }
    }

    func panelLog(_ message: String) {
        FileHandle.standardError.write(
            Data("[wm] panel: \(message)\n".utf8)
        )
    }
}

extension PanelController: RegionOwner {
    var regionMonitor: MonitorId? { regionReservation?.monitor }

    var regionReservation: RegionReservation? {
        guard let panel, let monitor = panelMonitor() else { return nil }
        return RegionReservation(
            monitor: monitor.id,
            width: panelWidth(for: monitor),
            open: panel.open,
            reserves: panelReservesWidth(on: monitor),
            maximized: panelMaximized,
            selected: panel.windows[panel.selected]
        )
    }

    var regionStatus: RegionStatus? {
        guard panelEnabled, let monitor = panelMonitor() else { return nil }
        return RegionStatus(
            open: panel?.open ?? false,
            selected: panelSelectedWindow(),
            width: panelWidth(for: monitor),
            reservedWidth: panelReservedWidth(for: monitor),
            maximized: panelMaximized
        )
    }

    var regionFocusKey: AnyHashable {
        PanelFocusKey(
            open: panel?.open ?? false,
            selected: panelSelectedWindow(),
            maximized: panelMaximized,
            launchPending: panelLaunchPending,
            recoveryInFlight: panelContentSince != nil
        )
    }

    private struct PanelFocusKey: Hashable {
        var open: Bool
        var selected: WindowId?
        var maximized: Bool
        var launchPending: Bool
        var recoveryInFlight: Bool
    }

    var regionWindows: Set<WindowId> { Set(panel?.windows.values ?? [:].values) }

    var regionHeldWindows: Set<WindowId> { pendingPanelDecision }

    func regionWindow(_ id: WindowId) -> Bool {
        isPanelWindow(id)
    }

    func regionHolds(_ id: WindowId) -> Bool {
        pendingPanelDecision.contains(id)
    }

    func regionContains(_ point: Point) -> Bool {
        guard let state = panel, state.open,
            let id = state.windows[state.selected],
            let record = engine.catalog.records[id],
            let monitor = panelMonitor()
        else { return false }
        return panelShownFrame(for: monitor).contains(point)
            || record.frame.contains(point)
    }

    func regionHoverTarget(at point: Point) -> WindowId? {
        engine.panelContains(point) ? panelSelectedWindow() : nil
    }

    func setRegionFill(_ fill: RegionFill, on monitor: MonitorId) {
        guard reservedRegionMonitor(on: monitor) != nil else { return }
        switch fill {
        case .on: setPanelMaximize(on: true)
        case .off: setPanelMaximize(on: false)
        case .toggle: togglePanelMaximize()
        }
    }

    func dismissRegion(on monitor: MonitorId) {
        guard reservedRegionMonitor(on: monitor) != nil else { return }
        _ = setPanel(.off)
    }
}

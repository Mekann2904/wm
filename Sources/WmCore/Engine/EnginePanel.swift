import AppKit
import Foundation

enum PanelLoss: Equatable {
    case expected
    case expectedSeenAlive
}

extension Engine {
    var panelEnabled: Bool {
        !config.panel.apps.isEmpty
    }

    func panelMonitor() -> MonitorInfo? {
        if let panelMonitorID, let monitor = store.monitor(with: panelMonitorID) {
            return monitor
        }
        return store.monitors.first
    }

    func panelDisplay(for record: WindowRecord) -> MonitorInfo? {
        let center = Point(
            x: record.frame.x + record.frame.width / 2,
            y: record.frame.y + record.frame.height / 2
        )
        if let monitor = store.monitor(at: Point(x: record.frame.x + 1, y: record.frame.y + 1))
            ?? store.monitor(at: center) {
            return monitor
        }
        if let space = record.spaceID {
            return store.monitors.first { spaceOfDisplay[$0.id] == space }
        }
        return nil
    }

    func openPanelDisplay() -> MonitorInfo? {
        if let focusedWindowID, let record = catalog.records[focusedWindowID],
            let monitor = panelDisplay(for: record) {
            return monitor
        }
        if let point = pointerLocation(), let monitor = store.monitor(at: point) {
            return monitor
        }
        return panelMonitor()
    }

    func panelReservedWidth(for monitor: MonitorInfo) -> Double {
        panelWidth(for: monitor) + max(config.innerGap, 0)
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
            return monitor.workArea.insetBy(max(config.outerGap, 0))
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
            fraction: config.panel.widthFraction,
            absolute: config.panel.width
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
            outerGap: config.outerGap,
            width: panelWidth(for: monitor)
        )
    }

    static func slideCoverRegion(workArea: Box, dockLeftEdge: Double?) -> Box {
        var cover = workArea
        guard let dockLeftEdge, dockLeftEdge - workArea.x > 100 else { return cover }
        cover.width = dockLeftEdge - workArea.x
        return cover
    }

    func slideCoverRegion(for monitor: MonitorInfo) -> Box {
        let dockLeftEdge: Double? = region.regionReservation.flatMap { reservation in
            guard reservation.reserves, reservation.monitor == monitor.id else { return nil }
            return Engine.panelFrame(
                workArea: monitor.workArea, outerGap: config.outerGap, width: reservation.width
            ).x
        }
        return Engine.slideCoverRegion(workArea: monitor.workArea, dockLeftEdge: dockLeftEdge)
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

    public func isPanelWindow(_ id: WindowId) -> Bool {
        panel?.windows.values.contains(id) ?? false
    }

    /// A window an owner holds out of the kernel's placement: the panel's, or one a plugin
    /// claimed. Adoption, anchoring, recovery and a user's placement take a window nobody holds.
    func isOwned(_ id: WindowId) -> Bool {
        region.regionOwned(id)
    }

    /// The side panel's dock is the build's reserved region: the monitor that
    /// shows it when it is the one asked for.
    func reservedRegionMonitor(on monitor: MonitorId) -> MonitorId? {
        panelMonitor()?.id == monitor ? monitor : nil
    }

    func reservedRegionMonitor(window: WindowId?, at point: Point?) -> MonitorId? {
        guard let monitor = region.regionReservation?.monitor else { return nil }
        if let window, region.regionWindow(window) { return monitor }
        if let point, region.regionContains(point) { return monitor }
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
            apps: config.panel.apps,
            occupied: occupied
        )
    }

    func matchesPanelApp(_ record: WindowRecord) -> Bool {
        config.panel.apps.contains {
            Engine.panelRecordMatches(
                record: record,
                bundleIdentifier: $0.bundleIdentifier,
                ownerName: $0.ownerName
            )
        }
    }

    func canAdoptPanel(_ record: WindowRecord, locations: WindowLocations? = nil) -> Bool {
        panelEnabled && record.isTiled
            && !isOwned(record.windowID)
            && assignment(of: record.windowID, in: locations) == nil
            && panelSlot(for: record) != nil
            && admissionTarget(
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
            .map { !config.panel.apps[$0].titleContains.isEmpty } ?? false
        return Engine.panelBackgroundClaim(
            parked: parker.isParked(record.frame, monitors: store.monitors),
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
        let locations = provided ?? placementSnapshot()
        let candidates = catalog.records.values
            .filter { explicit ? canAdoptPanel($0, locations: locations) : canBackgroundAdoptPanel($0, locations: locations) }
            .sorted { left, right in
                let leftParked = parker.isParked(left.frame, monitors: store.monitors)
                let rightParked = parker.isParked(right.frame, monitors: store.monitors)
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
            let target = admissionTarget(for: record, to: monitor), let slot = panelSlot(for: record)
        else { return false }
        if panel == nil { panel = PanelState() }
        panelMonitorID = monitor.id
        stampAdmission(record, target: target)
        panel?.windows[slot] = record.windowID
        panelLoss[record.windowID] = nil
        let dockedAt = clock()
        var streak = panelCloseStreak[slot] ?? PanelCloseStreak(closes: 0, dockedAt: dockedAt)
        streak.dockedAt = dockedAt
        panelCloseStreak[slot] = streak
        panelLaunchPending = false
        panelContentSince = nil
        let atDock = Engine.frameSitsAtDock(frame: record.frame, dock: panelFrame(for: monitor))
        panelLog("dock slot=\(slot) id=\(record.windowID) owner=\(record.ownerName) atDock=\(atDock)")
        if slot == panel?.selected, panel?.open == true {
            applyFrame(record.windowID, panelFrame(for: monitor))
            relayoutAll(animated: false)
        } else if panel?.open != true, atDock {
            panel?.selected = slot
            panel?.open = true
            resetPanelCloseBudget()
            applyFrame(record.windowID, panelFrame(for: monitor))
            relayoutAll(animated: false)
        } else {
            applyFrame(record.windowID, parkFrame(for: record, monitor: monitor, corner: .bottomRight))
        }
        panelChanged.send()
        persistState()
        return true
    }

    func panelWantsTitleDecision(_ record: WindowRecord, titleKnown: Bool) -> Bool {
        guard !titleKnown || record.title.isEmpty else { return false }
        guard panelEnabled, record.isTiled,
            tiledAssignment(of: record.windowID) == nil,
            !isPanelWindow(record.windowID),
            admissionTarget(for: record, to: panelDisplay(for: record) ?? panelMonitor()) != nil
        else { return false }
        let occupied = panel.map { Set($0.windows.keys) } ?? Set<Int>()
        return config.panel.apps.enumerated().contains { index, app in
            !occupied.contains(index)
                && !app.titleContains.isEmpty
                && Engine.panelRecordMatches(
                    record: record,
                    bundleIdentifier: app.bundleIdentifier,
                    ownerName: app.ownerName
                )
        }
    }

    func schedulePanelDecisionDeadline(_ id: WindowId) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Engine.panelTitleGraceSeconds) { [weak self] in
            guard let self, self.pendingPanelDecision.contains(id) else { return }
            defer { self.commit(at: .event) }
            self.panelTitleCompleted(id)
        }
    }

    func panelTitleCompleted(_ id: WindowId) {
        guard pendingPanelDecision.contains(id) else { return }
        pendingPanelDecision.remove(id)
        guard let record = catalog.records[id], record.isTiled,
            tiledAssignment(of: id) == nil
        else { return }
        let dock = canBackgroundAdoptPanel(record)
        let monitor = dock ? panelMonitor()?.id : createdPlacementTarget(for: record)?.monitor.id
        if let monitor, hasActiveTransition(on: monitor) {
            if dock {
                pendingPanelAdoption = id
            } else {
                if !deferred.adoptions.contains(id) { deferred.adoptions.append(id) }
            }
            return
        }
        if dock {
            adoptPanel(record)
        } else if let target = createdPlacementTarget(for: record) {
            _ = adoptCreatedPlacement(record, target: target)
            refreshCaptureWanted()
        }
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
        guard panelEnabled, config.panel.apps.indices.contains(slot) else { return false }
        panelLaunchAttempts += 1
        panelLaunchPending = true
        notePanelContentRecovery(slot: slot)
        if let last = panelLastLaunchAt[slot],
            clock() - last < 3.0
        {
            return true
        }
        let app = config.panel.apps[slot]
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
        panelLastLaunchAt[slot] = clock()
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

    public static func panelAppRunning(_ bundleIdentifier: String) -> Bool {
        return NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == bundleIdentifier }
    }

    @discardableResult
    public func setPanel(_ action: PanelAction) -> Bool {
        defer { commit(at: .command) }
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

    public func cyclePanel(_ delta: Int) {
        defer { commit(at: .command) }
        guard panelEnabled, config.panel.apps.count > 1 else { return }
        let count = config.panel.apps.count
        let current = panel?.selected ?? 0
        let next = ((current + delta) % count + count) % count
        guard next != current else { return }
        if panel == nil { panel = PanelState() }
        let wasMaximized = panelMaximized
        resetPanelCloseBudget()
        selectPanelSlot(next)
        panelLog("select slot=\(next)")
        showPanelFrames()
        if wasMaximized {
            relayoutAll(animated: transitionsAnimate)
        }
        if panel?.open == true, panel?.windows[next] == nil {
            notePanelContentRecovery(slot: next)
            _ = ensurePanelWindow(explicit: false)
        }
        panelChanged.send()
        persistState()
    }

    private func selectPanelSlot(_ slot: Int) {
        panel?.selected = slot
        panelMaximized = false
    }

    private func setPanelOpen(_ open: Bool) {
        if panel == nil { panel = PanelState() }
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
                relayoutAll(animated: transitionsAnimate)
            }
            raiseReservedRegionAboveSolitaryPin()
        } else {
            panelContentSince = nil
            relayoutAll(animated: transitionsAnimate)
        }
        panelChanged.send()
        persistState()
    }

    func showPanelFrames(on monitor: MonitorInfo? = nil) {
        guard let state = panel, let dock = panelMonitor(),
            monitor == nil || monitor?.id == dock.id
        else { return }
        for (slot, id) in state.windows {
            let target: Box?
            if slot == state.selected, state.open {
                target = panelShownFrame(for: dock)
            } else if let record = catalog.records[id] {
                target = parkFrame(for: record, monitor: dock, corner: .bottomRight)
            } else {
                target = nil
            }
            guard let target, lastApplied[id] != target else { continue }
            applyFrame(id, target)
        }
    }

    public func setPanelMaximize(on: Bool) {
        defer { commit(at: .command) }
        guard panelEnabled, let state = panel, state.open,
            state.windows[state.selected] != nil,
            panelMaximized != on
        else { return }
        togglePanelMaximize()
    }

    public func togglePanelMaximize() {
        defer { commit(at: .command) }
        guard panelEnabled, let state = panel, state.open,
            state.windows[state.selected] != nil
        else { return }
        panelMaximized.toggle()
        panelLog("maximize=\(panelMaximized) slot=\(state.selected)")
        if panelMaximized {
            noteDecoration(.hide)
        }
        relayoutAll(animated: transitionsAnimate)
        panelChanged.send()
        persistState()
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
            let record = panelSelectedWindow().flatMap({ catalog.records[$0] })
        else { return }
        let width = Engine.panelWidthFromBoundaryDelta(
            delta,
            currentWidth: panelWidth(for: monitor),
            workAreaWidth: monitor.workArea.width
        )
        guard abs(width - panelWidth(for: monitor)) > 0.5 else { return }
        panelWidthsByDisplay[monitor.display] = width
        relayoutAll(animated: false)
        applyFrame(record.windowID, panelFrame(for: monitor))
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
            relayout(monitor: monitor, animated: false)
            return
        }
        panelLog("boundary resize delta=\(delta) width=\(width)")
        panelWidthsByDisplay[monitor.display] = width
        if let id = panelSelectedWindow() {
            applyFrame(id, panelFrame(for: monitor))
        }
        relayoutAll(animated: false)
        panelChanged.send()
        persistState()
    }

    func previewPanelUserResize(_ id: WindowId) {
        guard let state = panel, panelSelectedWindow() == id, state.open,
            let monitor = panelMonitor(), let record = catalog.records[id]
        else { return }
        let width = Engine.clampedPanelWidth(
            record.frame.width,
            workAreaWidth: monitor.workArea.width
        )
        guard abs(width - panelWidth(for: monitor)) > 0.5 else { return }
        panelWidthsByDisplay[monitor.display] = width
        relayoutAll(animated: false)
    }

    func applyPanelUserResize(_ id: WindowId) {
        guard let state = panel, panelSelectedWindow() == id, state.open,
            let monitor = panelMonitor(), let record = catalog.records[id]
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
        applyFrame(id, panelFrame(for: monitor))
        relayoutAll(animated: false)
        panelChanged.send()
        persistState()
    }

    func snapPanelBackToDock() {
        guard let state = panel, let monitor = panelMonitor(),
            let id = state.windows[state.selected]
        else { return }
        if state.open {
            applyFrame(id, panelShownFrame(for: monitor))
        } else if let record = catalog.records[id] {
            applyFrame(id, parkFrame(for: record, monitor: monitor, corner: .bottomRight))
        }
    }

    func sweepDeadPanelWindows(alive: [WindowId: Box]? = nil) {
        guard let state = panel, !state.windows.isEmpty else { return }
        let ids = Set(state.windows.values)
        let living = alive ?? readWindowServerFrames(ids)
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
        forgetWindowRecord(id)
        applier.forget(window: id)
        changes.windowRemoved(id)
        panel?.windows[slot] = nil
        panelLaunchPending = false
        panelLastLaunchAt[slot] = nil
        if slot == state.selected {
            panelMaximized = false
            if state.open {
                notePanelContentRecovery(slot: slot)
                if !expectedLoss, panelCloseBudgetSpent(slot: slot, at: clock()) {
                    panelLog("close budget spent slot=\(slot)")
                    giveUpPanelContentRecovery()
                } else {
                    if panelMonitor() != nil {
                        schedulePanelRefill(slot: slot)
                    }
                    relayoutAll(animated: false)
                }
            }
        }
        panelChanged.send()
    }

    func schedulePanelRefill(slot: Int) {
        guard config.panel.apps.indices.contains(slot) else { return }
        guard let monitor = panelMonitor() else { return }
        let appRunning = panelAppIsRunning(config.panel.apps[slot].bundleIdentifier)
        let dockDisplay = monitor.display
        let delay = panelRefillDelayOverride ?? Engine.panelRefillDelay(appRunning: appRunning)
        panelRefillWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.panelRefillWork = nil
            guard self.panelContentSince != nil,
                self.panelMonitor()?.display == dockDisplay
            else { return }
            guard self.panel != nil else {
                self.rearmPanelRefillWhileAway(slot: slot)
                return
            }
            self.panelRefillDueNow()
        }
        panelRefillWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func rearmPanelRefillWhileAway(slot: Int) {
        guard let since = panelContentSince,
            CFAbsoluteTimeGetCurrent() - since < Engine.panelRecoveryTimeout
        else { return }
        schedulePanelRefill(slot: slot)
    }

    func panelRefillDueNow() {
        guard let state = panel else { return }
        guard state.open, state.windows[state.selected] == nil else {
            panelContentSince = nil
            return
        }
        resetPanelCloseBudgetIfAppGone(slot: state.selected)
        _ = launchPanelApp(slot: state.selected)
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
        guard config.panel.apps.indices.contains(slot) else { return false }
        if !panelAppIsRunning(config.panel.apps[slot].bundleIdentifier) {
            panelCloseStreak[slot] = nil
            return false
        }
        var streak = panelCloseStreak[slot] ?? PanelCloseStreak(closes: 0, dockedAt: now)
        if now - streak.dockedAt >= Engine.panelCloseSettle {
            streak.closes = 0
        }
        streak.closes += 1
        panelCloseStreak[slot] = streak
        return streak.closes >= Engine.panelCloseBudget
    }

    private func resetPanelCloseBudgetIfAppGone(slot: Int) {
        guard config.panel.apps.indices.contains(slot) else { return }
        if !panelAppIsRunning(config.panel.apps[slot].bundleIdentifier) {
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
        panelContentSince = nil
        panelMaximized = false
        panelCloseStreak.removeAll()
        panelLoss.removeAll()
        if state.open, state.windows[state.selected] != nil {
            relayoutAll(animated: false)
        }
        panelChanged.send()
    }

    func reconcilePanelSlots() {
        guard let state = panel, panelEnabled else { return }
        let selected = min(state.selected, config.panel.apps.count - 1)
        if selected != state.selected {
            selectPanelSlot(selected)
        }
        for (slot, id) in state.windows where !config.panel.apps.indices.contains(slot) {
            panel?.windows[slot] = nil
            forgetWindow(id)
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
        panelContentSince = clock()
    }

    func panelWindowDied(_ id: WindowId) {
        guard isPanelWindow(id) else { return }
        if readWindowServerFrames([id])[id] != nil {
            panelLog("destroy spurious id=\(id) (full list alive; window stays managed)")
            return
        }
        panelLog("destroy grace id=\(id)")
        guard let monitor = panelMonitor() else { return }
        let epoch = contextEpoch(on: monitor.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + Engine.panelDestroyGrace) { [weak self] in
            guard let self, self.isCurrent(epoch), self.isPanelWindow(id) else { return }
            if self.readWindowServerFrames([id])[id] != nil {
                self.panelLog("destroy grace overruled id=\(id) (alive; window stays managed)")
                return
            }
            self.panelWindowDestroyed(id)
        }
    }

    func panelLog(_ message: String) {
        FileHandle.standardError.write(
            Data("[wm] panel: \(message)\n".utf8)
        )
    }
}

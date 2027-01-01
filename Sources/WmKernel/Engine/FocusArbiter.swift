import Foundation
import WmCore

package final class FocusArbiter {
    static let intentWindow: Double = 3.0

    private struct Intent {
        var id: WindowId
        let issuedAt: CFAbsoluteTime
        var deadline: CFAbsoluteTime { issuedAt + FocusArbiter.intentWindow }
        var retries: Int
        let monitor: MonitorId?
    }

    private unowned let engine: Engine
    private var intent: Intent?

    var pendingFocusIntent: WindowId? { intent?.id }
    var remainingFocusRetries: Int? { intent?.retries }
    /// The window whose close began and has not been cancelled or finished.
    package var closingWindow: WindowId? { closeContext?.windowID }
    private struct CloseContext {
        let epoch: Engine.ContextEpoch
        let workspaceID: Int
        let windowID: WindowId
        let deadline: CFAbsoluteTime
        var retries = 2
    }
    private var closeContext: CloseContext?

    /// The close context while it may still act. Past its deadline it is dropped, so a focus
    /// report a minute after the close is the user's own and is taken.
    private func liveCloseContext() -> CloseContext? {
        guard let context = closeContext else { return nil }
        guard engine.clock() <= context.deadline else {
            closeContext = nil
            return nil
        }
        return context
    }

    package func beginClose(_ id: WindowId) {
        guard let location = engine.assignment(of: id),
            let workspace = engine.store.activeWorkspace(for: location.monitor)
        else { return }
        // A pinned float is assigned to no workspace and is shown with every one: its close is
        // guarded as a close in the shown workspace is.
        let active = engine.store.activeWorkspaceIndex(for: location.monitor)
        guard (location.index == -1 ? active : location.index) == active else { return }
        closeContext = CloseContext(
            epoch: engine.contextEpoch(on: location.monitor), workspaceID: workspace.id, windowID: id,
            deadline: engine.clock() + FocusArbiter.intentWindow)
        intent = nil
        selection = nil
        engine.focusController.cancelPendingFocus()
    }

    func cancelClose(_ id: WindowId? = nil) {
        if id == nil || closeContext?.windowID == id { closeContext = nil }
    }

    func absorbCloseFallout(_ id: WindowId) -> Bool {
        guard var context = liveCloseContext() else { return false }
        let monitor = context.epoch.monitor
        guard engine.isCurrent(context.epoch),
            engine.store.activeWorkspace(for: monitor)?.id == context.workspaceID else {
            closeContext = nil
            return false
        }
        guard id != engine.focusedWindowID, let location = engine.assignment(of: id) else { return false }
        if location.monitor == monitor, location.index == engine.store.activeWorkspaceIndex(for: monitor),
            engine.closeSuccessors(on: monitor, excluding: context.windowID).contains(id) { return false }
        if context.retries > 0 {
            context.retries -= 1
            closeContext = context
            restoreCloseFocus()
        }
        return true
    }

    func restoreCloseFocus() {
        guard let context = liveCloseContext(), engine.isCurrent(context.epoch),
            engine.store.activeWorkspace(for: context.epoch.monitor)?.id == context.workspaceID else { return }
        if let next = engine.closeSuccessors(on: context.epoch.monitor, excluding: context.windowID).first {
            _ = engine.requestFocus(next)
        } else if engine.catalog.records[context.windowID] == nil {
            engine.focusedWindowID = nil
        }
    }
    package enum Selection {
        case window(WindowId)
        case application(pid_t)
        case systemPicker
    }
    private var selection: (target: Selection, at: CFAbsoluteTime)?
    private var repairAttempts = 0

    package func cancelSelection() { selection = nil }

    package func consumeSelection(for id: WindowId) -> Bool {
        guard let pending = selection else { return false }
        guard FocusArbiter.recentInteraction(last: pending.at, now: engine.clock()) else {
            selection = nil
            return false
        }
        let matches: Bool
        switch pending.target {
        case .window(let target): matches = target == id
        case .application(let pid): matches = engine.catalog.records[id]?.pid == pid
        case .systemPicker: matches = true
        }
        guard matches else { return false }
        selection = nil
        return true
    }

    func restoreVisibleFocus() {
        guard repairAttempts < 2, let id = engine.focusedWindowID,
            engine.focusReportIsVisible(id), let record = engine.catalog.records[id],
            engine.canPublish(record) else { return }
        repairAttempts += 1
        engine.focusController.focusAsync(record, raise: raiseEligible(id))
    }

    init(engine: Engine) {
        self.engine = engine
    }

    func focus(
        _ record: WindowRecord,
        location: (monitor: MonitorId, index: Int)? = nil,
        monitorID: MonitorId? = nil,
        previousFocused: WindowId? = nil
    ) {
        let id = record.windowID
        selection = nil
        repairAttempts = 0
        let resolvedLocation = location ?? engine.assignment(of: id)
        intent = Intent(
            id: id,
            issuedAt: engine.clock(),
            retries: 2,
            monitor: monitorID ?? resolvedLocation?.monitor ?? engine.spaceMonitor(for: record)?.id
        )
        let eligible = raiseEligible(location: resolvedLocation)
        let sameActive = isSameActiveAppFocus(record: record, previousFocused: previousFocused)
        let shouldRaise = Self.needsRaiseForFocus(
            raiseEligible: eligible,
            sameActiveApp: sameActive,
            targetIsTiled: record.isTiled,
            previousIsTiled: previousFocused.flatMap { engine.catalog.fastRecords[$0]?.isTiled } ?? false,
            gridOn: resolvedLocation.flatMap {
                engine.workspaceContext(monitorID: $0.monitor, index: $0.index)?.workspace.grid.isOn
            } ?? false,
            overlapsSiblingOfSameApp: overlapsActiveWorkspaceWindow(
                record: record, location: resolvedLocation, sameAppOnly: sameActive
            ),
            hasUnownedSystemPrompt: engine.mayHaveUnownedSystemPrompt
        )
        engine.focusController.focusAsync(record, raise: shouldRaise)
    }

    private func isSameActiveAppFocus(record: WindowRecord, previousFocused: WindowId?) -> Bool {
        guard let previousFocused,
            previousFocused != record.windowID,
            let previousRecord = engine.catalog.fastRecords[previousFocused],
            previousRecord.pid == record.pid,
            engine.platform.frontmostPID == record.pid
        else { return false }
        return true
    }

    private func overlapsActiveWorkspaceWindow(
        record: WindowRecord, location: (monitor: MonitorId, index: Int)?, sameAppOnly: Bool
    ) -> Bool {
        guard let location,
            let context = engine.workspaceContext(monitorID: location.monitor, index: location.index)
        else { return true }
        let layoutBoxes = engine.layoutBoxes
        let fastRecords = engine.catalog.fastRecords
        let targetBox = layoutBoxes[record.windowID] ?? record.frame
        let insetTarget = Box(
            x: targetBox.x + 1,
            y: targetBox.y + 1,
            width: max(0, targetBox.width - 2),
            height: max(0, targetBox.height - 2)
        )
        guard insetTarget.width > 0, insetTarget.height > 0 else { return true }
        for column in context.workspace.state.columns {
            for otherID in column where otherID != record.windowID {
                guard let other = fastRecords[otherID] else { continue }
                if sameAppOnly && other.pid != record.pid { continue }
                let otherBox = layoutBoxes[otherID] ?? other.frame
                if insetTarget.overlaps(otherBox) { return true }
            }
        }
        for otherID in context.workspace.floating.keys where otherID != record.windowID {
            guard let other = fastRecords[otherID] else { continue }
            if sameAppOnly && other.pid != record.pid { continue }
            let otherBox = layoutBoxes[otherID] ?? other.frame
            if insetTarget.overlaps(otherBox) { return true }
        }
        return false
    }

    /// Tiled-to-tiled transitions between non-overlapping windows on a grid-on workspace do not
    /// need an extra `AXRaise` round trip: for same-app switches the app is already frontmost,
    /// and for cross-app switches `NSRunningApplication.activate` brings the app forward while
    /// `AXFocusedWindow`/`AXMain` keys the target window without contending with `AXRaise`.
    /// Whenever any window overlaps the target, grid is off, the target is floating, or an
    /// unowned system prompt may sit above tiles, `AXRaise` is kept.
    package static func needsRaiseForFocus(
        raiseEligible: Bool,
        sameActiveApp: Bool,
        targetIsTiled: Bool,
        previousIsTiled: Bool,
        gridOn: Bool,
        overlapsSiblingOfSameApp: @autoclosure () -> Bool,
        hasUnownedSystemPrompt: Bool = false
    ) -> Bool {
        guard raiseEligible else { return false }
        guard targetIsTiled && previousIsTiled && gridOn else { return true }
        if !sameActiveApp && hasUnownedSystemPrompt { return true }
        return overlapsSiblingOfSameApp()
    }

    private func raiseEligible(_ id: WindowId) -> Bool {
        raiseEligible(location: engine.assignment(of: id))
    }

    private func raiseEligible(location: (monitor: MonitorId, index: Int)?) -> Bool {
        let active = location.map { engine.store.activeWorkspaceIndex(for: $0.monitor) }
        // A pinned float is assigned to no workspace and is shown with every one: it raises as a
        // window of the shown workspace does.
        let assigned = location.flatMap { $0.index == -1 ? active : $0.index }
        return FocusArbiter.raiseEligible(assignedIndex: assigned, activeIndex: active)
    }

    package static func raiseEligible(assignedIndex: Int?, activeIndex: Int?) -> Bool {
        guard let assignedIndex, let activeIndex else { return true }
        return assignedIndex == activeIndex
    }

    func absorbActivationEcho(_ id: WindowId) -> Bool {
        if engine.region.regionWindow(id) {
            intent = nil
            return false
        }
        guard let current = intent else { return false }
        let expired = engine.clock() > current.deadline
        if expired {
            intent = nil
            return false
        }
        let reported = engine.catalog.records[id]
        if id != current.id, let reported, reported.createdAt > current.issuedAt {
            intent = nil
            return false
        }
        let sameApp = reported?.pid == engine.catalog.records[current.id]?.pid
        let isEcho = FocusArbiter.isEchoReport(
            reported: id,
            intentID: current.id,
            sameApp: sameApp,
            expired: expired
        )
        if isEcho, FocusArbiter.mayReassertFocus(retries: current.retries),
            let record = engine.catalog.records[current.id],
            engine.canPublish(record), engine.focusReportIsVisible(current.id)
        {
            intent?.retries -= 1
            engine.focusController.focusAsync(record, raise: raiseEligible(current.id))
        }
        return isEcho
    }

    func forgetWindow(_ id: WindowId) {
        if intent?.id == id { intent = nil }
        if case .window(id)? = selection?.target { selection = nil }
        engine.focusController.cancelPendingFocus(windowIDs: [id])
    }

    func discardIntent(on monitor: MonitorId? = nil) {
        selection = nil
        if monitor == nil || closeContext?.epoch.monitor == monitor { closeContext = nil }
        if let monitor, intent?.monitor != monitor { return }
        let ids = monitor == nil ? nil : intent.map { Set([$0.id]) }
        intent = nil
        engine.focusController.cancelPendingFocus(windowIDs: ids)
    }

    func settleOrClear(reported id: WindowId, pid: pid_t?) {
        guard let current = intent else { return }
        let expired = engine.clock() > current.deadline
        let intendedPID = engine.catalog.records[current.id]?.pid
        let sameApp = pid.flatMap { reportedPID in intendedPID.map { reportedPID == $0 } }
        if Self.shouldClearIntentAfterReport(
            reported: id,
            intentID: current.id,
            sameApp: sameApp,
            expired: expired
        ) {
            intent = nil
        }
    }

    package func shouldSuppressPointerTracking() -> Bool {
        guard let current = intent else { return false }
        let expired = engine.clock() > current.deadline
        if expired { intent = nil }
        return Self.shouldSuppressPointerTracking(hasIntent: true, expired: expired)
    }

    package static func shouldClearIntentAfterReport(
        reported: WindowId,
        intentID: WindowId,
        sameApp: Bool?,
        expired: Bool
    ) -> Bool {
        if expired { return true }
        guard reported != intentID, let sameApp else { return false }
        return !sameApp
    }

    package static func shouldSuppressPointerTracking(hasIntent: Bool, expired: Bool) -> Bool {
        hasIntent && !expired
    }

    package func noteUserInteraction(selection target: Selection? = nil, on display: MonitorId? = nil) {
        closeContext = nil
        intent = nil
        repairAttempts = 0
        engine.noteFocusInput(on: display ?? engine.focusRequestDisplay())
        engine.focusController.cancelPendingFocus()
        selection = target.map { ($0, engine.clock()) }
    }

    package static func recentInteraction(last: CFAbsoluteTime?, now: CFAbsoluteTime, window: Double = 1.5) -> Bool {
        guard let last else { return false }
        return now >= last && now - last <= window
    }

    package static func isEchoReport(
        reported: WindowId,
        intentID: WindowId,
        sameApp: Bool,
        expired: Bool
    ) -> Bool {
        !expired && reported != intentID && sameApp
    }

    package static func mayReassertFocus(retries: Int) -> Bool {
        retries > 0
    }
}

import Foundation
import WmCore

package enum TitleRead: Equatable {
    case reading
    case readingWithQueuedChange
}

extension Engine: KernelInbox {
    package func attachObservation() {
        guard !observationAttached else { return }
        observationAttached = true
        ports.watch.start()
    }

    package func stopObservation() {
        guard observationAttached else { return }
        observationAttached = false
        ports.watch.stop()
    }

    package func isWriteEcho(_ id: WindowId) -> Bool {
        applier.consumeEcho(id)
    }

    /// Whether an event says the world under the model moved: windows and applications, not
    /// lifecycle or session transitions. Listed whole so no new case falls into a default.
    private static func notesActivity(_ event: PlatformEvent) -> Bool {
        switch event {
        case .applicationLaunched, .applicationTerminated, .willSleep, .didWake,
            .screensDidSleep, .screensDidWake, .willPowerOff,
            .sessionDidBecomeActive, .sessionDidResignActive,
            .activeSpaceDidChange, .screensDidChange:
            return false
        case .created, .windowGone, .focused, .moved, .resized, .minimized, .deminiaturized,
            .titleChanged, .mainChanged, .focusedAppChanged, .appActivated, .appDeactivated,
            .appHidden, .appShown:
            return true
        }
    }

    private func beginLaunchProbes(pid: pid_t) {
        let probe = LaunchProbe(generation: nextLaunchProbeGeneration, attempt: 0)
        nextLaunchProbeGeneration &+= 1
        launchProbes[pid] = probe
        scheduleLaunchProbe(pid: pid, probe: probe)
    }

    private func scheduleLaunchProbe(pid: pid_t, probe: LaunchProbe) {
        guard let delay = InteractionLatencyPolicy.launchProbeDelay(afterAttempt: probe.attempt) else {
            if launchProbes[pid] == probe { launchProbes[pid] = nil }
            return
        }
        _ = deadlines.schedule(delay) { [weak self] in
            guard let self, self.launchProbes[pid] == probe else { return }
            self.platform.launchedWindows(ofApplication: pid) { [weak self] result in
                guard let self, self.launchProbes[pid] == probe else { return }
                for draft in result.drafts where self.catalog.records[draft.windowID] == nil {
                    self.windowCreated(draft.windowID, draft: draft)
                }
                guard result.needsAnotherProbe else {
                    self.launchProbes[pid] = nil
                    return
                }
                if InteractionLatencyPolicy.shouldRearmLaunchObserver(
                    attempt: probe.attempt
                ) {
                    self.ports.watch.rearmApp(pid: pid)
                }
                var next = probe
                next.attempt += 1
                self.launchProbes[pid] = next
                self.scheduleLaunchProbe(pid: pid, probe: next)
            }
        }
    }

    package func tell(_ event: PlatformEvent) {
        defer { commit(at: .event) }
        if Engine.notesActivity(event) {
            lastExternalActivityAt = clock()
        }
        switch event {
        case .created(let id, let draft):
            windowCreated(id, draft: draft)
        case .windowGone(let id):
            windowDestroyedNow(id)
        case .focused(let id, let pid), .mainChanged(let id, let pid):
            guard catalog.records[id] != nil else {
                adoptMissedWindow(id, of: pid)
                break
            }
            acknowledgeFocusReport(
                id,
                acknowledgeWorkspace: !hasActiveTransition(forWindow: id),
                reveal: false
            )
        case .moved(let id):
            frameEvidenceVersion &+= 1
            noteDecoration(.externalFrameChange(id))
            changes.interpret(id: id, resized: false)
        case .resized(let id):
            frameEvidenceVersion &+= 1
            noteDecoration(.externalFrameChange(id))
            changes.interpret(id: id, resized: true)
        case .focusedAppChanged(let pid), .appActivated(let pid):
            focusedAppChanged(pid)
        case .minimized(let id):
            minimizedNotices[id, default: 0] &+= 1
            minimizedConfirmed.insert(id)
            fullReconcileAsync()
        case .deminiaturized(let id):
            minimizedConfirmed.remove(id)
            minimizedNotices[id, default: 0] &+= 1
            fullReconcileAsync()
        case .appHidden, .appShown:
            fullReconcileAsync()
        case .appDeactivated:
            break
        case .titleChanged(let id):
            refreshTitle(id)
        case .applicationLaunched(let pid):
            beginLaunchProbes(pid: pid)
        case .applicationTerminated(let pid):
            launchProbes[pid] = nil
            focusController.forget(pid: pid)
            applier.forget(pid: pid)
            let terminated = catalog.records.values.filter { $0.pid == pid }.map(\.windowID)
            for id in terminated {
                let wasHibernated = hibernatedWindowIDs.contains(id)
                if wasHibernated {
                    forgetWindow(id)
                    if focusedWindowID == id { focusedWindowID = nil }
                }
            }
        case .willSleep, .willPowerOff:
            persistState()
        case .didWake, .screensDidWake, .sessionDidBecomeActive:
            sessionSuspended = false
            fullReconcileAsync(topologyFresh: true)
        case .screensDidSleep, .sessionDidResignActive:
            sessionSuspended = true
        case .activeSpaceDidChange:
            sessionSpaceDidChange()
        case .screensDidChange:
            screensChanged()
        }
    }

    private func refreshTitle(_ id: WindowId) {
        guard let record = catalog.records[id] else {
            titleReads[id] = nil
            return
        }
        switch titleReads[id] {
        case .reading:
            titleReads[id] = .readingWithQueuedChange
            return
        case .readingWithQueuedChange:
            return
        case nil:
            titleReads[id] = .reading
        }
        platform.title(of: record) { [weak self] title in
            guard let self, self.catalog.records[id] === record else { return }
            let queued = self.titleReads[id] == .readingWithQueuedChange
            self.titleReads[id] = nil
            self.applyTitle(title, to: id)
            guard queued else { return }
            self.refreshTitle(id)
        }
    }

    private func applyTitle(_ title: String?, to id: WindowId) {
        guard let title, let live = catalog.records[id], live.title != title else { return }
        live.title = title
        Trace.log("title changed id=\(id) owner=\(live.ownerName)")
    }

    package func windowCreated(_ id: WindowId, draft: NewWindowDraft?) {
        defer { commit(at: .event) }
        if let draft {
            if catalog.records[id] == nil {
                catalog.register(
                    WindowRecord(
                        windowID: id,
                        pid: draft.pid,
                        ownerName: draft.ownerName,
                        title: draft.title ?? "",
                        classification: draft.classification,
                        frame: draft.frame,
                        isFixedSize: draft.isFixedSize
                    )
                )
            }
            guard let record = catalog.records[id] else { return }
            if Engine.fullscreenShaped(draft.frame, monitors: store.monitors) {
                probeNativeFullscreen(id: id)
            }
            let titleKnown = draft.title.map { !$0.isEmpty } ?? false
            adoptCreatedWindow(record, titleKnown: titleKnown)
            if !titleKnown {
                platform.title(of: record) { [weak self] title in
                    // The id may name another window by now: the title belongs to the record read.
                    guard let self, self.catalog.records[id] === record else { return }
                    record.title = title ?? ""
                    self.regionTitleKnown(id)
                }
            }
            return
        }
        catalog.refreshAsync { [weak self] applied in
            guard applied, let self else { return }
            if let record = self.catalog.records[id] {
                self.adoptCreatedWindow(record, titleKnown: true)
            } else {
                self.observeKnownApps()
            }
        }
    }

    package func adoptCreatedWindow(_ record: WindowRecord, titleKnown: Bool = true) {
        validateTopologyBeforeMutation()
        guard let observed = admissionTarget(for: record) else {
            spaceLog("foreign or unseen created id=\(record.windowID) owner=\(record.ownerName)")
            observeApp(of: record)
            return
        }
        stampAdmission(record, target: observed)
        let target = assignment(of: record.windowID) == nil
            ? (createdPlacementTarget(for: record) ?? observed) : observed
        let epoch = target.epoch
        switch region.disposition(of: record, titleKnown: titleKnown) {
        case .unowned:
            break
        case .pending(let grace):
            holdForRegion(record, grace: grace)
            observeApp(of: record)
            refreshCaptureWanted()
            return
        case .claim(let monitor):
            claimForRegion(record, on: monitor)
            observeApp(of: record)
            refreshCaptureWanted()
            return
        }
        if hasActiveTransition(on: target.monitor.id) {
            if !deferred.adoptions.contains(record.windowID) {
                deferred.adoptions.append(record.windowID)
            }
            observeApp(of: record)
            refreshCaptureWanted()
            return
        }
        _ = adoptCreatedPlacement(record, target: target)
        let appIsFrontmost = platform.frontmostPID == record.pid
        let adoptedWindowID = record.windowID
        let focusRequest = issueFocusRequest()
        if appIsFrontmost {
            platform.focusedWindow(of: record) { [weak self] focused in
                guard focused == adoptedWindowID else { return }
                guard let self, self.isCurrent(epoch),
                    let live = self.catalog.records[adoptedWindowID],
                    self.belongsToActiveSpace(live),
                    !self.hasActiveTransition(on: epoch.monitor)
                else { return }
                self.acceptFocusObservation(adoptedWindowID, request: focusRequest, reveal: true)
            }
        }
        observeApp(of: record)
        refreshCaptureWanted()

        let adoptedID = record.windowID
        _ = deadlines.schedule(0.6) { [weak self] in
            guard let self, self.isCurrent(epoch) else { return }
            guard !self.hasActiveTransition(on: epoch.monitor),
                let location = self.tiledAssignment(of: adoptedID), location.monitor == epoch.monitor,
                location.index == self.store.activeWorkspaceIndex(for: location.monitor),
                let context = self.workspaceContext(monitorID: location.monitor, index: location.index),
                context.workspace.id == target.workspace.id,
                let record = self.catalog.records[adoptedID],
                clock() - record.createdAt < 2.0,
                !self.changes.isDragging(adoptedID)
            else { return }
            guard let box = self.singleWindowTarget(
                adoptedID,
                monitor: context.monitor,
                workspaceIndex: location.index
            ),
                let pending = self.applier.adoptionReassertTarget(adoptedID, target: box)
            else { return }
            self.applier.invalidate(adoptedID)
            self.applyFrame(adoptedID, pending)
        }
    }

    package static func mismatchRewriteForcesSize(target: Box, observed: Box) -> Bool {
        abs(target.width - observed.width) > 1 || abs(target.height - observed.height) > 1
    }

    package func handleFrameMismatch(_ id: WindowId, target: Box, observed: Box) {
        defer { commit(at: .event) }
        repairAttentionRequired = true
        guard lastApplied[id] == target else { return }
        guard let record = catalog.records[id] else {
            applier.accept(id, infeasible: target, shown: observed)
            return
        }
        if changes.isDragging(id) || changes.isResizing(id) {
            applier.deferVerification(id)
            return
        }
        if frameWriteSuppressed(record), !parker.isParked(record.frame, monitors: store.monitors) {
            // Minimized, on a hidden Space, in its own full screen or held back from publication,
            // the window shows no frame of its own: the target is neither confirmed nor
            // refused. A deferred probe would repeat the mismatch every 50 ms for as long as it
            // stays hidden, so the verification ends unjudged instead. A parked window did take
            // its write (the platform may have clamped it), so its frame is still judged.
            applier.cancelVerification(id)
            return
        }
        let forceSize = Engine.mismatchRewriteForcesSize(target: target, observed: observed)
        guard applier.verificationExhausted(id) else {
            let young = clock() - record.createdAt < Engine.DragGate.minimumAge * 2
            Trace.log("verify \(young ? "young " : "")rewrite id=\(id) owner=\(record.ownerName)")
            applier.invalidate(id)
            applyFrame(id, target, forceSize: forceSize)
            return
        }
        applier.accept(id, infeasible: target, shown: observed)
    }

    func reassertExternalDrift(_ id: WindowId) {
        guard !changes.isDragging(id),
            let location = tiledAssignment(of: id), !hasActiveTransition(on: location.monitor),
            let context = workspaceContext(monitorID: location.monitor, index: location.index),
            let record = catalog.records[id],
            record.isTiled,
            clock() - record.createdAt >= Engine.DragGate.minimumAge,
            let box = singleWindowTarget(id, monitor: context.monitor, workspaceIndex: location.index),
            !applier.isConstrained(id, frame: box)
        else { return }
        Trace.log("external reassert id=\(id) owner=\(record.ownerName) target=(\(box.x),\(box.y))")
        applier.invalidate(id)
        applyFrame(id, box)
    }

    /// The owner waits for the window's title at most `grace` seconds: the kernel keeps the
    /// window out of its layout until the title lands or the wait ends, then asks the owner again.
    func holdForRegion(_ record: WindowRecord, grace: CFTimeInterval) {
        let id = record.windowID
        endRegionHold(id)
        deferred.regionHolds.insert(id)
        deferred.regionHoldDeadlines[id] = deadlines.schedule(grace) { [weak self] in
            guard let self, self.deferred.regionHolds.contains(id),
                  self.catalog.records[id] === record else { return }
            self.regionTitleKnown(id)
        }
    }

    /// Ends the kernel's hold of `id`; the record may be gone already.
    func endRegionHold(_ id: WindowId) {
        deferred.regionHolds.remove(id)
        if let deadline = deferred.regionHoldDeadlines.removeValue(forKey: id) {
            deadlines.cancel(deadline)
        }
    }

    /// A window the region's owner takes: now, or once no transition runs on the window's
    /// display or the region's.
    func claimForRegion(_ record: WindowRecord, on monitor: MonitorId) {
        let displays = Set([monitor, spaceMonitor(for: record)?.id].compactMap { $0 })
        if displays.contains(where: hasActiveTransition(on:)) {
            if !deferred.regionClaims.contains(record.windowID) {
                deferred.regionClaims.append(record.windowID)
            }
        } else {
            region.claim(record)
        }
    }

    /// The title of a window the region's owner waited for is known, or the wait ended: the
    /// owner is asked again and takes the window, or the kernel places it like a window it just
    /// saw. A second wait is not honoured.
    package func regionTitleKnown(_ id: WindowId) {
        guard deferred.regionHolds.contains(id) else { return }
        endRegionHold(id)
        guard let record = catalog.records[id] else { return }
        switch region.disposition(of: record, titleKnown: true) {
        case .claim(let monitor):
            claimForRegion(record, on: monitor)
            return
        case .unowned, .pending:
            break
        }
        guard record.isTiled, tiledAssignment(of: id) == nil,
              let target = createdPlacementTarget(for: record) else { return }
        if hasActiveTransition(on: target.monitor.id) {
            if !deferred.adoptions.contains(id) { deferred.adoptions.append(id) }
            return
        }
        _ = adoptCreatedPlacement(record, target: target)
        refreshCaptureWanted()
    }

    package func windowDestroyedNow(_ id: WindowId) {
        defer { commit(at: .event) }
        if let info = platform.windowServerInfo(id, caller: #function),
           catalog.records[id].map({ $0.pid == info.pid }) ?? true {
            return
        }
        lastExternalActivityAt = clock()
        if region.regionWindow(id) {
            region.windowDestroyed(id)
            return
        }
        let heldFocus = focusedWindowID == id
        if heldFocus { focusArbiter.beginClose(id) }
        let location = tiledAssignment(of: id) ?? floatingAssignment(of: id)
        forgetWindow(id)
        if focusedWindowID == id {
            focusedWindowID = nil
        }
        if let monitorID = location?.monitor, let monitor = store.monitor(with: monitorID) {
            pruneEmptyInactiveWorkspaces(on: monitorID)
            relayout(monitor: monitor, animated: false)
        }
        if heldFocus { focusArbiter.restoreCloseFocus() }
        refreshCaptureWanted()
    }

    /// A window the kernel holds no record of is asked of its application at once, on the
    /// application's own queue, and adopted as a creation when the application names it. The
    /// report that led there is not held: the creation's own focus read takes the focus when
    /// the application is frontmost.
    private func adoptMissedWindow(_ id: WindowId, of pid: pid_t) {
        guard pid != getpid() else { return }
        platform.launchedWindows(ofApplication: pid) { [weak self] result in
            guard let self, self.catalog.records[id] == nil,
                let draft = result.drafts.first(where: { $0.windowID == id })
            else { return }
            self.windowCreated(id, draft: draft)
        }
    }

    private func focusedAppChanged(_ pid: pid_t) {
        guard let record = catalog.records.values.first(where: { $0.pid == pid }) else {
            if pid != getpid(), launchProbes[pid] == nil { beginLaunchProbes(pid: pid) }
            return
        }
        let request = issueFocusRequest()
        platform.focusedWindow(of: record) { [weak self] id in
            guard let self, self.platform.frontmostPID == pid, let id else { return }
            self.acceptFocusObservation(id, request: request, reveal: false)
        }
    }

}

import AppKit
import Foundation
import WmCore

package enum TitleRead: Equatable {
    case reading
    case readingWithQueuedChange
}

extension Engine {
    func wireObserver() {
        observer.addHandler { [weak self] event in
            self?.handle(event)
        }
        observer.addSessionHandler { [weak self] event in
            self?.handle(event)
        }
        observer.echoCheck = { [weak self] id in
            self?.applier.consumeEcho(id) ?? false
        }
        observer.destroyCheck = { [weak self] id in
            self?.windowDestroyed(id)
        }
        observer.onAppLaunched = { [weak self] pid in
            self?.beginLaunchProbes(pid: pid)
        }
        observer.onAppTerminated = { [weak self] pid in
            self?.launchProbes[pid] = nil
            FocusController.forget(pid: pid)
            self?.applier.forget(pid: pid)
        }
        observer.start()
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
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.launchProbes[pid] == probe else { return }
            self.adoptWindowsOfLaunchedApp(pid: pid) { [weak self] result in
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
                    self.observer.rearmApp(pid: pid)
                }
                var next = probe
                next.attempt += 1
                self.launchProbes[pid] = next
                self.scheduleLaunchProbe(pid: pid, probe: next)
            }
        }
    }

    package func handle(_ event: WindowEvent) {
        defer { commit(at: .event) }
        lastExternalActivityAt = CFAbsoluteTimeGetCurrent()
        switch event {
        case .created(let id, let draft):
            windowCreated(id, draft: draft)
        case .focused(let id), .mainChanged(let id):
            guard catalog.records[id] != nil else { break }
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
        case .minimized, .deminiaturized, .appHidden, .appShown:
            fullReconcileAsync()
        case .appDeactivated:
            break
        case .titleChanged(let id):
            refreshTitle(id)
        case .destroyed:
            break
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
        let element = record.element
        let read = readTitle
        AXKernel.lane(for: record.pid).async { [weak self] in
            let title = read(element, kAXTitleAttribute as String)
            DispatchQueue.main.async {
                guard let self, self.catalog.records[id] === record else { return }
                let queued = self.titleReads[id] == .readingWithQueuedChange
                self.titleReads[id] = nil
                self.applyTitle(title, to: id)
                guard queued else { return }
                self.refreshTitle(id)
            }
        }
    }

    private func applyTitle(_ title: String?, to id: WindowId) {
        guard let title, let live = catalog.records[id], live.title != title else { return }
        live.title = title
        Trace.log("title changed id=\(id) owner=\(live.ownerName)")
    }

    private func adoptWindowsOfLaunchedApp(
        pid: pid_t,
        completion: @escaping (LaunchScanResult) -> Void
    ) {
        let appElement = AXUIElementCreateApplication(pid)
        AXKernel.applyMessagingTimeout(appElement)
        WindowCatalog.scanQueue.async {
            var windowsRef: CFTypeRef?
            let copied = AXUIElementCopyAttributeValue(
                appElement,
                kAXWindowsAttribute as CFString,
                &windowsRef
            ) == .success
            let elements = copied ? (windowsRef as? [AXUIElement] ?? []) : []
            var drafts: [NewWindowDraft] = []
            var hasWarmup = !copied || elements.isEmpty
            for element in elements {
                switch WindowCatalog.classifyCreated(element) {
                case .draft(let draft): drafts.append(draft)
                case .warmup: hasWarmup = true
                case .unmanaged: break
                }
            }
            let result = LaunchScanResult(
                drafts: drafts,
                needsAnotherProbe: hasWarmup
            )
            DispatchQueue.main.async { completion(result) }
        }
    }

    package func windowCreated(_ id: WindowId, draft: NewWindowDraft?) {
        defer { commit(at: .event) }
        if let draft {
            if catalog.records[id] == nil {
                catalog.register(
                    WindowRecord(
                        windowID: id,
                        pid: draft.pid,
                        element: draft.element,
                        appElement: draft.appElement,
                        ownerName: draft.ownerName,
                        title: draft.title ?? "",
                        classification: draft.classification,
                        frame: draft.frame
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
                let element = draft.element
                AXKernel.lane(for: draft.pid).async { [weak self] in
                    let title = AXKernel.stringValue(element, kAXTitleAttribute as String) ?? ""
                    DispatchQueue.main.async {
                        // The id may name another window by now: the title belongs to the record read.
                        guard let self, self.catalog.records[id] === record else { return }
                        record.title = title
                        self.regionTitleKnown(id)
                    }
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
            observeKnownApps()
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
            observeKnownApps()
            refreshCaptureWanted()
            return
        case .claim(let monitor):
            claimForRegion(record, on: monitor)
            observeKnownApps()
            refreshCaptureWanted()
            return
        }
        if hasActiveTransition(on: target.monitor.id) {
            if !deferred.adoptions.contains(record.windowID) {
                deferred.adoptions.append(record.windowID)
            }
            observeKnownApps()
            refreshCaptureWanted()
            return
        }
        _ = adoptCreatedPlacement(record, target: target)
        let appIsFrontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == record.pid
        let adoptedWindowID = record.windowID
        let appElement = record.appElement
        let focusRequest = issueFocusRequest()
        if appIsFrontmost {
            AXKernel.lane(for: record.pid).async { [weak self] in
                let focused = AXKernel.focusedWindow(of: appElement)
                guard focused == adoptedWindowID else { return }
                DispatchQueue.main.async {
                    guard let self, self.isCurrent(epoch),
                        self.focusedWindowID == nil || self.focusedWindowID == adoptedWindowID,
                        let live = self.catalog.records[adoptedWindowID],
                        self.belongsToActiveSpace(live),
                        !self.hasActiveTransition(on: epoch.monitor)
                    else { return }
                    self.acceptFocusObservation(adoptedWindowID, request: focusRequest, reveal: true)
                }
            }
        }
        observeKnownApps()
        refreshCaptureWanted()

        let adoptedID = record.windowID
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.isCurrent(epoch) else { return }
            guard !self.hasActiveTransition(on: epoch.monitor),
                let location = self.tiledAssignment(of: adoptedID), location.monitor == epoch.monitor,
                location.index == self.store.activeWorkspaceIndex(for: location.monitor),
                let context = self.workspaceContext(monitorID: location.monitor, index: location.index),
                context.workspace.id == target.workspace.id,
                let record = self.catalog.records[adoptedID],
                CFAbsoluteTimeGetCurrent() - record.createdAt < 2.0,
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

    func windowDestroyed(_ id: WindowId) {
        windowDestroyedNow(id)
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
        if record.isNativeFullscreen {
            applier.deferVerification(id)
            return
        }
        let forceSize = Engine.mismatchRewriteForcesSize(target: target, observed: observed)
        if CFAbsoluteTimeGetCurrent() - record.createdAt < Engine.DragGate.minimumAge * 2 {
            Trace.log("verify young rewrite id=\(id) owner=\(record.ownerName)")
            applier.invalidate(id)
            applier.deferVerification(id)
            applyFrame(id, target, forceSize: forceSize)
            return
        }
        if changes.isDragging(id) {
            applier.deferVerification(id)
            return
        }
        guard applier.verificationExhausted(id) else {
            Trace.log("verify rewrite id=\(id) owner=\(record.ownerName)")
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
            CFAbsoluteTimeGetCurrent() - record.createdAt >= Engine.DragGate.minimumAge,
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
        if livenessProbe(id) != nil {
            return
        }
        lastExternalActivityAt = CFAbsoluteTimeGetCurrent()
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

    private func focusedAppChanged(_ pid: pid_t) {
        guard let record = catalog.records.values.first(where: { $0.pid == pid }) else { return }
        let appElement = record.appElement
        let request = issueFocusRequest()
        AXKernel.lane(for: pid).async { [weak self] in
            guard let id = AXKernel.focusedWindow(of: appElement) else { return }
            DispatchQueue.main.async {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                self?.acceptFocusObservation(id, request: request, reveal: false)
            }
        }
    }

}

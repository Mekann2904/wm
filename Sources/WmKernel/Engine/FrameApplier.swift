import Foundation
import WmCore

package final class FrameApplier {
    struct ApplyOutcome {
        let applied: Bool
        let sizeWritten: Bool
    }

    package enum FailurePolicy {
        package static let consecutiveFailureLimit = 3
    }

    /// The messaging timeout a window's calls take when no batch of writes sets its own.
    private static let defaultCallTimeout = Double(InteractionLatencyPolicy.axMessagingTimeoutSeconds)

    package typealias ApplyFrame = (WindowRecord, Box, Box?, Bool, Bool) -> Bool

    private final class WriteTicket {
        private let lock: UnfairLock
        fileprivate var valid = true
        init(lock: UnfairLock) { self.lock = lock }
        var isValid: Bool { lock.lock(); defer { lock.unlock() }; return valid }
        func cancel() { lock.lock(); valid = false; lock.unlock() }
    }

    private static let emptyFlags = DispatchWorkItemFlags()

    package struct AcceptedConstraint {
        let target: Box
        let shown: Box?
    }

    private final class WindowCacheEntry {
        let id: WindowId
        var pid: pid_t
        // Protected by FrameApplier.cacheLock
        var pending: Bool = false
        var streamed: Bool = false
        var ticket: Item?
        var lifetime: WriteTicket?
        var lastWritten: Box?
        var lastWrittenAt: CFAbsoluteTime?
        var constraint: AcceptedConstraint?
        var echoDeadline: CFAbsoluteTime = 0
        // Protected by owning ApplicationWriter.stateLock
        var desiredItem: Item?
        var latestItem: Item?
        var verifyDeadline: TimeInterval = .nan
        var inVerifyList: Bool = false

        init(id: WindowId, pid: pid_t = 0) {
            self.id = id
            self.pid = pid
        }
    }

    private final class Item {
        private let ticketLock: UnfairLock
        fileprivate var valid = true
        let lifetime: WriteTicket
        let entry: WindowCacheEntry
        let record: WindowRecord
        let frame: Box
        /// The record's frame when the write was queued, read on the queuing thread. Scans move
        /// the record's frame on the main thread while a lane writes, so the lane never reads it.
        let observed: Box
        let verifiable: Bool
        let anchoredRight: Bool
        var forceSize: Bool
        /// AppKit fits a window to whichever display holds most of it, the one
        /// it still lies on included, so a size written after a move follows
        /// the position.
        var positionFirst: Bool
        /// Already parked and staying parked (e.g. an off-screen horizontal-scroll column or
        /// an inactive workspace pre-resize): drains after foreground writes on the same lane
        /// so invisible resizes never delay visible windows.
        var background: Bool
        var sizeWritten: Bool
        /// The transition the frame belongs to, when a provider asked for it during one.
        let operation: (any TransitionOperation)?
        /// Monotonic enqueue time for queue-dwell instrumentation.
        var enqueuedAt: CFAbsoluteTime

        init(
            ticketLock: UnfairLock,
            lifetime: WriteTicket,
            entry: WindowCacheEntry,
            record: WindowRecord,
            frame: Box,
            observed: Box,
            verifiable: Bool,
            anchoredRight: Bool,
            forceSize: Bool,
            positionFirst: Bool,
            background: Bool,
            sizeWritten: Bool,
            operation: (any TransitionOperation)? = nil,
            enqueuedAt: CFAbsoluteTime
        ) {
            self.ticketLock = ticketLock
            self.lifetime = lifetime
            self.entry = entry
            self.record = record
            self.frame = frame
            self.observed = observed
            self.verifiable = verifiable
            self.anchoredRight = anchoredRight
            self.forceSize = forceSize
            self.positionFirst = positionFirst
            self.background = background
            self.sizeWritten = sizeWritten
            self.operation = operation
            self.enqueuedAt = enqueuedAt
        }

        var isValid: Bool {
            ticketLock.lock()
            let ok = valid && lifetime.valid
            ticketLock.unlock()
            return ok
        }

        func cancel() {
            ticketLock.lock()
            valid = false
            ticketLock.unlock()
        }

        /// Whether the write may still run: the ticket was not cancelled and the
        /// transition the frame belongs to, if any, is still live.
        var isLive: Bool { isValid && operation?.isLive != false }

        /// Single-lock liveness check returning `(lifetimeValid, isLive)` so `drain()`
        /// does not acquire `ticketLock` twice per window.
        @inline(__always)
        func checkLiveness() -> (lifetimeValid: Bool, isLive: Bool) {
            ticketLock.lock()
            let life = lifetime.valid
            let itemValid = valid
            ticketLock.unlock()
            guard life else { return (false, false) }
            return (true, itemValid && operation?.isLive != false)
        }

        /// Strengthens `self` in-place with `other`: a forced size or a position-first order
        /// lasts until a write of the frame has happened, whichever write asked for it.
        func strengthen(by other: Item) {
            forceSize = forceSize || other.forceSize
            positionFirst = positionFirst || other.positionFirst
            background = background && other.background
            if other.enqueuedAt < enqueuedAt { enqueuedAt = other.enqueuedAt }
        }
    }

    private final class ApplicationWriter {
        private weak var owner: FrameApplier?
        private let lane: ApplicationLane
        private let windowWriter: any WindowWriter
        private let stateLock = UnfairLock()
        private var desiredEntries: [WindowCacheEntry] = []
        private struct PendingRetry {
            let item: Item
            let deadline: TimeInterval
        }
        private var retryCounts: [WindowId: Int] = [:]
        private var pendingRetries: [WindowId: PendingRetry] = [:]
        private var retryWake: AnyObject?
        private var verifyEntries: [WindowCacheEntry] = []
        private var verifyAttempts: [WindowId: Int] = [:]
        private var settling: [WindowId: (frame: Box, since: TimeInterval)] = [:]
        private var verifyWake: AnyObject?
        private var verifyWakeDeadline: TimeInterval?
        private var drainScheduled = false
        private var streaming: [WindowId: Item] = [:]
        private var streamScheduled = false
        private var stopped = false
        private let clock: LaneClock

        // Reusable scratch buffers accessed serially on `lane` during `drain()`.
        private var drainItemsScratch: [Item] = []
        private var drainPrevBoxesScratch: [Box?] = []
        private var fgKeysScratch: [OrderKey] = []
        private var bgKeysScratch: [OrderKey] = []
        private var appliedWritesScratch: [(item: Item, verifyDeadline: TimeInterval)] = []
        private var writtenBatchScratch: [(item: Item, clearPending: Bool)] = []
        private lazy var drainWork: () -> Void = { [weak self] in self?.drain() }

        init(owner: FrameApplier, lane: ApplicationLane, writer: any WindowWriter, clock: LaneClock) {
            self.owner = owner
            self.lane = lane
            self.windowWriter = writer
            self.clock = clock
        }

        @inline(__always)
        private func setVerifyDeadlineLocked(_ entry: WindowCacheEntry, _ deadline: TimeInterval) {
            entry.verifyDeadline = deadline
            if !entry.inVerifyList {
                entry.inVerifyList = true
                verifyEntries.append(entry)
            }
        }

        @inline(__always)
        private func queueLandingLocked(_ item: Item) -> PendingRetry? {
            let entry = item.entry
            if let waiting = entry.desiredItem {
                if waiting.frame == item.frame {
                    item.strengthen(by: waiting)
                }
            } else {
                desiredEntries.append(entry)
            }
            entry.desiredItem = item
            let id = entry.id
            // A queued glide must not overwrite a later landing when the two drains run out of order.
            if !streaming.isEmpty { streaming[id] = nil }
            let prevLatest = entry.latestItem
            entry.latestItem = item
            if prevLatest?.frame != item.frame {
                if !retryCounts.isEmpty { retryCounts[id] = nil }
                if !verifyAttempts.isEmpty { verifyAttempts[id] = nil }
                if !entry.verifyDeadline.isNaN {
                    entry.verifyDeadline = .nan
                }
            }
            return pendingRetries.isEmpty ? nil : pendingRetries.removeValue(forKey: id)
        }

        func enqueue(_ item: Item, isFresh: Bool = false) {
            stateLock.lock()
            guard !stopped, isFresh ? item.operation?.isLive != false : item.isLive else {
                stateLock.unlock()
                owner?.clearPending(item.entry, ticket: item)
                return
            }
            if queueLandingLocked(item) != nil {
                scheduleRetryWakeLocked()
            }
            let shouldSchedule = !drainScheduled
            drainScheduled = true
            stateLock.unlock()

            if shouldSchedule {
                lane.async(drainWork)
            }
        }

        func enqueueBatch(_ items: [Item], superseded: inout [Item]) {
            superseded.removeAll(keepingCapacity: true)
            if superseded.capacity < items.count {
                superseded.reserveCapacity(items.count)
            }
            stateLock.lock()
            guard !stopped else {
                stateLock.unlock()
                return
            }
            var enqueuedAny = false
            var removedRetry = false
            var entries: [WindowCacheEntry] = []
            swap(&entries, &desiredEntries)
            let hasStreaming = !streaming.isEmpty
            let hasRetries = !retryCounts.isEmpty
            let hasVerifyAttempts = !verifyAttempts.isEmpty
            let hasPendingRetries = !pendingRetries.isEmpty
            for item in items where item.operation?.isLive != false {
                let entry = item.entry
                if let waiting = entry.desiredItem {
                    if waiting.frame == item.frame {
                        item.strengthen(by: waiting)
                    }
                    superseded.append(waiting)
                } else {
                    entries.append(entry)
                }
                entry.desiredItem = item
                let id = entry.id
                if hasStreaming { streaming[id] = nil }
                let prevLatest = entry.latestItem
                if let prevLatest {
                    superseded.append(prevLatest)
                }
                entry.latestItem = item
                if prevLatest?.frame != item.frame {
                    if hasRetries { retryCounts[id] = nil }
                    if hasVerifyAttempts { verifyAttempts[id] = nil }
                    if !entry.verifyDeadline.isNaN {
                        entry.verifyDeadline = .nan
                    }
                }
                if hasPendingRetries, pendingRetries.removeValue(forKey: id) != nil {
                    removedRetry = true
                }
                enqueuedAny = true
            }
            swap(&entries, &desiredEntries)
            if removedRetry {
                scheduleRetryWakeLocked()
            }
            let shouldSchedule = enqueuedAny && !drainScheduled
            if shouldSchedule { drainScheduled = true }
            stateLock.unlock()

            if shouldSchedule {
                lane.async(drainWork)
            }
            superseded.removeAll(keepingCapacity: true)
        }

        /// One frame of a glide: the newest frame of the window replaces the one
        /// waiting, and nothing is read back. The landing goes through `enqueue`,
        /// and a glide frame queued before it is dropped after it.
        func stream(_ item: Item) {
            let id = item.record.windowID
            stateLock.lock()
            guard !stopped, item.lifetime.isValid else {
                stateLock.unlock()
                return
            }
            if let waiting = streaming[id], waiting.forceSize, !item.forceSize {
                // The frame that was to write the size again is superseded
                // before the lane wrote it; the newest frame carries it.
                item.forceSize = true
            }
            streaming[id] = item
            let shouldSchedule = !streamScheduled
            if shouldSchedule { streamScheduled = true }
            stateLock.unlock()
            if shouldSchedule {
                lane.async { [weak self] in self?.drainStream() }
            }
        }

        private func drainStream() {
            stateLock.lock()
            let isStopped = stopped
            streamScheduled = false
            guard !isStopped, !streaming.isEmpty else {
                streaming.removeAll(keepingCapacity: true)
                stateLock.unlock()
                return
            }
            let candidates = Array(streaming)
            streaming.removeAll(keepingCapacity: true)
            stateLock.unlock()
            var work: [(key: WindowId, item: Item)] = []
            work.reserveCapacity(candidates.count)
            var refused = 0
            for (id, item) in candidates where item.lifetime.isValid {
                if item.isLive {
                    work.append((id, item))
                } else {
                    refused += 1
                }
            }
            if refused > 0 { Trace.log("transition refused motion frames=\(refused): not live") }
            guard !work.isEmpty else { return }
            let drainStartedAt = CFAbsoluteTimeGetCurrent()
            let oldestEnqueuedAt = work.reduce(drainStartedAt) { min($0, $1.item.enqueuedAt) }
            defer {
                if CFAbsoluteTimeGetCurrent() - drainStartedAt > 0.03 {
                    Trace.log("stream drain slow windows=\(work.count) wait=\(Trace.ms(oldestEnqueuedAt, drainStartedAt)) \(Trace.ms(drainStartedAt))")
                }
            }
            if work.count > 1 {
                work.sort { $0.item.frame.x < $1.item.frame.x }
            }
            let callTimeout = InteractionLatencyPolicy.frameCallTimeout(callCount: work.count)
            for (id, item) in work {
                guard let owner else { continue }
                let previous = owner.lastWrittenBox(id)
                windowWriter.setCallTimeout(item.record, seconds: Double(callTimeout))
                let outcome = owner.applyFrame(
                    item.record,
                    item.frame,
                    previous ?? item.observed,
                    item.forceSize
                        || (item.anchoredRight && FrameApplier.anchoredRightMovesFirst(reference: previous ?? item.observed, target: item.frame)),
                    item.forceSize,
                    false
                )
                windowWriter.setCallTimeout(item.record, seconds: FrameApplier.defaultCallTimeout)
                owner.recordStreamResult(item, applied: outcome.applied)
            }
        }

        func forget(window entry: WindowCacheEntry) {
            forget(entries: [entry])
        }

        /// A glide takes the window over: a write still queued or awaiting its
        /// verification is dropped, since it would read a glide frame back, call
        /// it a mismatch and rewrite the old frame under the glide.
        func glide(entry: WindowCacheEntry) {
            let id = entry.id
            stateLock.lock()
            guard entry.desiredItem != nil || entry.latestItem != nil
                || (!pendingRetries.isEmpty && pendingRetries[id] != nil)
                || !entry.verifyDeadline.isNaN
                || (!verifyAttempts.isEmpty && verifyAttempts[id] != nil)
                || (!settling.isEmpty && settling[id] != nil)
            else {
                stateLock.unlock()
                return
            }
            entry.desiredItem = nil
            entry.latestItem = nil
            if !retryCounts.isEmpty { retryCounts[id] = nil }
            if !pendingRetries.isEmpty { pendingRetries[id] = nil }
            if !entry.verifyDeadline.isNaN {
                entry.verifyDeadline = .nan
            }
            if !verifyAttempts.isEmpty { verifyAttempts[id] = nil }
            if !settling.isEmpty { settling[id] = nil }
            scheduleRetryWakeLocked()
            scheduleVerifyWakeLocked()
            stateLock.unlock()
            owner?.clearPending(entry)
        }

        func forget(entries: [WindowCacheEntry]) {
            stateLock.lock()
            let hasStreaming = !streaming.isEmpty
            let hasRetries = !retryCounts.isEmpty
            let hasPendingRetries = !pendingRetries.isEmpty
            let hasVerifyAttempts = !verifyAttempts.isEmpty
            let hasSettling = !settling.isEmpty
            for entry in entries {
                entry.desiredItem = nil
                entry.latestItem = nil
                let id = entry.id
                if hasStreaming { streaming[id] = nil }
                if hasRetries { retryCounts[id] = nil }
                if hasPendingRetries { pendingRetries[id] = nil }
                if !entry.verifyDeadline.isNaN {
                    entry.verifyDeadline = .nan
                }
                if hasVerifyAttempts { verifyAttempts[id] = nil }
                if hasSettling { settling[id] = nil }
            }
            scheduleRetryWakeLocked()
            scheduleVerifyWakeLocked()
            stateLock.unlock()
            owner?.clearPendingEntries(entries)
        }

        func cancel() {
            stateLock.lock()
            stopped = true
            var affected: [WindowCacheEntry] = []
            affected.reserveCapacity(desiredEntries.count + pendingRetries.count)
            for entry in desiredEntries {
                if entry.desiredItem != nil {
                    entry.desiredItem = nil
                    affected.append(entry)
                }
            }
            for (_, pending) in pendingRetries {
                affected.append(pending.item.entry)
            }
            desiredEntries.removeAll()
            streaming.removeAll()
            pendingRetries.removeAll()
            for entry in verifyEntries {
                entry.verifyDeadline = .nan
                entry.inVerifyList = false
            }
            verifyEntries.removeAll()
            verifyAttempts.removeAll()
            cancelWakesLocked()
            stateLock.unlock()
            owner?.clearPendingEntries(affected)
        }

        func stopAndFlush() {
            lane.sync { [self] in
                stateLock.lock()
                stopped = true
                cancelWakesLocked()
                for entry in verifyEntries {
                    entry.verifyDeadline = .nan
                    entry.inVerifyList = false
                }
                verifyEntries.removeAll()
                verifyAttempts.removeAll()
                streaming.removeAll()
                var pending: [WindowId: Item] = [:]
                pending.reserveCapacity(pendingRetries.count + desiredEntries.count)
                for (id, retry) in pendingRetries { pending[id] = retry.item }
                for entry in desiredEntries {
                    if let item = entry.desiredItem {
                        entry.desiredItem = nil
                        pending[entry.id] = item
                    }
                }
                pendingRetries.removeAll()
                desiredEntries.removeAll()
                drainScheduled = false
                stateLock.unlock()

                // Every write before this one gave the default timeout back, so this one runs under it.
                let flushItems = Array(pending.values)
                var prevBoxes: [Box?] = []
                if let owner {
                    owner.fillLastWrittenBoxes(for: flushItems, into: &prevBoxes)
                } else {
                    prevBoxes = Array(repeating: nil, count: flushItems.count)
                }
                var fgKeys: [OrderKey] = []
                var bgKeys: [OrderKey] = []
                partitionAndSort(flushItems, previousBoxes: prevBoxes, fg: &fgKeys, bg: &bgKeys)
                let orderedKeys = fgKeys + bgKeys
                for key in orderedKeys {
                    let item = flushItems[key.index]
                    guard item.isLive else { continue }
                    let previous = prevBoxes[key.index]
                    let ok = owner?.applyFrame(
                        item.record,
                        item.frame,
                        previous ?? item.observed,
                        item.positionFirst
                            || (item.anchoredRight
                                && FrameApplier.anchoredRightMovesFirst(
                                    reference: previous ?? item.observed,
                                    target: item.frame
                                )),
                        item.forceSize,
                        item.sizeWritten
                    ).applied ?? false
                    if ok {
                        owner?.recordLastWrittenBatch([(item: item, clearPending: true)])
                    } else {
                        owner?.clearPending(item.entry, ticket: item)
                    }
                    owner?.report(
                        ok ? .succeeded(item.record) : .failed(item.record),
                        ticket: item
                    )
                }
            }
        }

        /// A write that a newer one superseded after the lane took it, before the lane wrote
        /// it, hands the newer one its forced size and its order when both write one frame:
        /// the strength of a write lasts until a write of that frame has happened. The lane is
        /// the only one that drains, so the newer write still waits in `desired`.
        private func handOver(_ item: Item) {
            stateLock.lock()
            defer { stateLock.unlock() }
            guard let newer = item.entry.desiredItem, FrameApplier.boxesEqual(newer.frame, item.frame) else { return }
            newer.strengthen(by: item)
        }

        private func drain() {
            drainItemsScratch.removeAll(keepingCapacity: true)
            stateLock.lock()
            if drainItemsScratch.capacity < desiredEntries.count {
                drainItemsScratch.reserveCapacity(desiredEntries.count)
            }
            for entry in desiredEntries {
                if let item = entry.desiredItem {
                    entry.desiredItem = nil
                    drainItemsScratch.append(item)
                }
            }
            desiredEntries.removeAll(keepingCapacity: true)
            drainScheduled = false
            let isStopped = stopped
            stateLock.unlock()
            defer {
                drainItemsScratch.removeAll(keepingCapacity: true)
                drainPrevBoxesScratch.removeAll(keepingCapacity: true)
                fgKeysScratch.removeAll(keepingCapacity: true)
                bgKeysScratch.removeAll(keepingCapacity: true)
                appliedWritesScratch.removeAll(keepingCapacity: true)
                writtenBatchScratch.removeAll(keepingCapacity: true)
            }
            guard let owner else { return }
            guard !isStopped else {
                owner.clearPendingBatch(drainItemsScratch)
                return
            }
            guard !drainItemsScratch.isEmpty else { return }

            let itemCount = drainItemsScratch.count
            owner.fillLastWrittenBoxes(for: drainItemsScratch, into: &drainPrevBoxesScratch)
            var callCount = 0
            for i in 0..<itemCount {
                callCount += expectedAXCallCount(drainItemsScratch[i], previous: drainPrevBoxesScratch[i])
            }
            partitionAndSort(
                drainItemsScratch,
                previousBoxes: drainPrevBoxesScratch,
                fg: &fgKeysScratch,
                bg: &bgKeysScratch
            )
            let callTimeout = InteractionLatencyPolicy.frameCallTimeout(
                callCount: callCount
            )
            let traceOn = Trace.quickEnabled()
            let startedAt = traceOn ? CFAbsoluteTimeGetCurrent() : 0
            if traceOn {
                var oldestEnqueuedAt = startedAt
                for item in drainItemsScratch {
                    if item.enqueuedAt < oldestEnqueuedAt { oldestEnqueuedAt = item.enqueuedAt }
                }
                Trace.log("drain begin pid=\(lane.pid) windows=\(itemCount) calls=\(callCount) wait=\(Trace.ms(oldestEnqueuedAt, startedAt))")
            }
            var verifyDirty = false
            var localItems: [Item] = []
            swap(&localItems, &drainItemsScratch)
            var localPrevBoxes: [Box?] = []
            swap(&localPrevBoxes, &drainPrevBoxesScratch)
            var localAppliedWrites: [(item: Item, verifyDeadline: TimeInterval)] = []
            swap(&localAppliedWrites, &appliedWritesScratch)
            if localAppliedWrites.capacity < itemCount {
                localAppliedWrites.reserveCapacity(itemCount)
            }
            defer {
                localItems.removeAll(keepingCapacity: true)
                swap(&localItems, &drainItemsScratch)
                localPrevBoxes.removeAll(keepingCapacity: true)
                swap(&localPrevBoxes, &drainPrevBoxesScratch)
                localAppliedWrites.removeAll(keepingCapacity: true)
                swap(&localAppliedWrites, &appliedWritesScratch)
            }

            let writerRef = windowWriter
            let clockRef = clock
            let callTimeoutSeconds = Double(callTimeout)

            @inline(__always)
            func processItem(
                _ item: Item,
                previous: Box?,
                appliedWrites: inout [(item: Item, verifyDeadline: TimeInterval)],
                verifyDirty: inout Bool
            ) {
                let entry = item.entry
                let id = entry.id
                let liveness = item.checkLiveness()
                guard liveness.lifetimeValid else { return }
                guard liveness.isLive else {
                    if traceOn {
                        Trace.log("transition op=\(item.operation?.id ?? 0) refused landing window=\(id): not live")
                    }
                    handOver(item)
                    owner.clearPending(entry, ticket: item)
                    return
                }
                if !item.forceSize,
                    let previous, FrameApplier.boxesEqual(previous, item.frame)
                {
                    let wasStreamed = item.verifiable && owner.lastWrittenWasStreamed(entry)
                    stateLock.lock()
                    if wasStreamed {
                        if !settling.isEmpty { settling[id] = nil }
                        setVerifyDeadlineLocked(
                            entry,
                            clockRef.now() + InteractionLatencyPolicy.frameVerificationDelay
                        )
                        verifyDirty = true
                    }
                    let current = !stopped && entry.latestItem === item && item.isValid
                    if current && !retryCounts.isEmpty { retryCounts[id] = nil }
                    let stillPending = current && (entry.desiredItem != nil || (!pendingRetries.isEmpty && pendingRetries[id] != nil))
                    stateLock.unlock()
                    if current, !stillPending {
                        owner.clearPending(entry, ticket: item)
                    }
                    return
                }

                let writeStart = traceOn ? CFAbsoluteTimeGetCurrent() : 0
                writerRef.setCallTimeout(item.record, seconds: callTimeoutSeconds)
                let outcome = owner.applyFrame(
                    item.record,
                    item.frame,
                    previous ?? item.observed,
                    item.positionFirst
                            || (item.anchoredRight
                                && FrameApplier.anchoredRightMovesFirst(
                                    reference: previous ?? item.observed,
                                    target: item.frame
                                )),
                    item.forceSize,
                    item.sizeWritten
                )
                writerRef.setCallTimeout(item.record, seconds: FrameApplier.defaultCallTimeout)
                if outcome.applied {
                    let verifyDeadline = item.verifiable
                        ? clockRef.now() + InteractionLatencyPolicy.frameVerificationDelay
                        : 0
                    if traceOn {
                        Trace.log("write ok id=\(id) pid=\(lane.pid) owner=\(item.record.ownerName) \(Trace.ms(writeStart))")
                    }
                    appliedWrites.append((item, verifyDeadline))
                } else {
                    item.sizeWritten = outcome.sizeWritten
                    scheduleRetryOrFail(id, item: item, writeStartedAt: writeStart)
                }
            }

            if itemCount == 1 {
                processItem(localItems[0], previous: localPrevBoxes[0], appliedWrites: &localAppliedWrites, verifyDirty: &verifyDirty)
            } else {
                var localFg: [OrderKey] = []
                swap(&localFg, &fgKeysScratch)
                for key in localFg {
                    let i = key.index
                    processItem(localItems[i], previous: localPrevBoxes[i], appliedWrites: &localAppliedWrites, verifyDirty: &verifyDirty)
                }
                swap(&localFg, &fgKeysScratch)
                var localBg: [OrderKey] = []
                swap(&localBg, &bgKeysScratch)
                for key in localBg {
                    let i = key.index
                    processItem(localItems[i], previous: localPrevBoxes[i], appliedWrites: &localAppliedWrites, verifyDirty: &verifyDirty)
                }
                swap(&localBg, &bgKeysScratch)
            }

            var batchSucceeded: [Item] = []
            if !localAppliedWrites.isEmpty {
                Trace.Metrics.record(.frameWrites, localAppliedWrites.count)
                if writtenBatchScratch.capacity < localAppliedWrites.count {
                    writtenBatchScratch.reserveCapacity(localAppliedWrites.count)
                }
                let reportSuccesses = owner.wantsSuccessReport
                if reportSuccesses {
                    batchSucceeded.reserveCapacity(localAppliedWrites.count)
                }
                stateLock.lock()
                let hasRetries = !retryCounts.isEmpty
                let hasPendingRetries = !pendingRetries.isEmpty
                let hasSettling = !settling.isEmpty
                owner.ticketLock.lock()
                for applied in localAppliedWrites {
                    let item = applied.item
                    let entry = item.entry
                    let id = entry.id
                    if item.verifiable {
                        if hasSettling { settling[id] = nil }
                        setVerifyDeadlineLocked(entry, applied.verifyDeadline)
                        verifyDirty = true
                    }
                    let current = !stopped && entry.latestItem === item && item.valid && item.lifetime.valid
                    if current && hasRetries { retryCounts[id] = nil }
                    let stillPending = current && (entry.desiredItem != nil
                        || (hasPendingRetries && pendingRetries[id] != nil))
                    let clear = current && !stillPending
                    writtenBatchScratch.append((item, clear))
                    if clear && reportSuccesses {
                        batchSucceeded.append(item)
                    }
                }
                owner.ticketLock.unlock()
                if verifyDirty {
                    scheduleVerifyWakeLocked()
                }
                stateLock.unlock()
                owner.recordLastWrittenBatch(writtenBatchScratch)
            } else if verifyDirty {
                stateLock.lock()
                scheduleVerifyWakeLocked()
                stateLock.unlock()
            }
            if !batchSucceeded.isEmpty {
                owner.reportBatch(succeeded: batchSucceeded, failed: [])
            }
            if traceOn {
                Trace.log("drain end pid=\(lane.pid) total=\(Trace.ms(startedAt))")
            }
        }

        private func expectedAXCallCount(_ item: Item, previous: Box?) -> Int {
            let reference = previous ?? item.observed
            let sizeChanges = reference.width != item.frame.width
                || reference.height != item.frame.height
            let positionChanges = abs(reference.x - item.frame.x) >= 0.5
                || abs(reference.y - item.frame.y) >= 0.5
            let writesSize = !item.record.isFixedSize && (item.forceSize || (sizeChanges && !item.sizeWritten))
            let skipsPosition = !positionChanges && !item.positionFirst && !item.forceSize
                && sizeChanges && !item.record.isFixedSize && !item.sizeWritten
            let writesPosition = !skipsPosition
            return (writesSize ? 1 : 0) + (writesPosition ? 1 : 0)
        }

        private struct OrderKey {
            let x: Double
            let y: Double
            let id: WindowId
            let index: Int
        }

        @inline(__always)
        private static func comesBeforeLeft(_ a: OrderKey, _ b: OrderKey) -> Bool {
            if abs(a.x - b.x) > 0.5 { return a.x < b.x }
            if abs(a.y - b.y) > 0.5 { return a.y < b.y }
            return a.id < b.id
        }

        @inline(__always)
        private static func comesBeforeRight(_ a: OrderKey, _ b: OrderKey) -> Bool {
            if abs(a.x - b.x) > 0.5 { return a.x > b.x }
            if abs(a.y - b.y) > 0.5 { return a.y < b.y }
            return a.id < b.id
        }

        private static func sortKeys(_ keys: inout [OrderKey], movesRight: Bool) {
            let n = keys.count
            guard n > 1 else { return }
            if n <= 32 {
                if movesRight {
                    for i in 1..<n {
                        let key = keys[i]
                        var j = i
                        while j > 0 && comesBeforeRight(key, keys[j - 1]) {
                            keys[j] = keys[j - 1]
                            j -= 1
                        }
                        keys[j] = key
                    }
                } else {
                    for i in 1..<n {
                        let key = keys[i]
                        var j = i
                        while j > 0 && comesBeforeLeft(key, keys[j - 1]) {
                            keys[j] = keys[j - 1]
                            j -= 1
                        }
                        keys[j] = key
                    }
                }
                return
            }
            var sorted = true
            if movesRight {
                for i in 1..<n {
                    if comesBeforeRight(keys[i], keys[i - 1]) {
                        sorted = false
                        break
                    }
                }
                if !sorted {
                    keys.sort { a, b in comesBeforeRight(a, b) }
                }
            } else {
                for i in 1..<n {
                    if comesBeforeLeft(keys[i], keys[i - 1]) {
                        sorted = false
                        break
                    }
                }
                if !sorted {
                    keys.sort { a, b in comesBeforeLeft(a, b) }
                }
            }
        }

        private func partitionAndSort(
            _ work: [Item],
            previousBoxes: [Box?],
            fg: inout [OrderKey],
            bg: inout [OrderKey]
        ) {
            fg.removeAll(keepingCapacity: true)
            bg.removeAll(keepingCapacity: true)
            let count = work.count
            guard count > 1 else {
                if count == 1 {
                    let item = work[0]
                    fg.append(OrderKey(x: item.frame.x, y: item.frame.y, id: item.record.windowID, index: 0))
                }
                return
            }
            var hasRightwardMotion = false
            var horizontalRight = true
            for i in 0..<count {
                let item = work[i]
                let key = OrderKey(x: item.frame.x, y: item.frame.y, id: item.record.windowID, index: i)
                if item.background {
                    bg.append(key)
                } else {
                    fg.append(key)
                    if horizontalRight {
                        let from = previousBoxes[i] ?? item.observed
                        if item.frame.x > from.x { hasRightwardMotion = true }
                        if !(item.frame.x >= from.x
                            && item.frame.y == from.y
                            && item.frame.width == from.width && item.frame.height == from.height)
                        {
                            horizontalRight = false
                        }
                    }
                }
            }
            let movesRight = horizontalRight && hasRightwardMotion
            Self.sortKeys(&fg, movesRight: movesRight)
            Self.sortKeys(&bg, movesRight: movesRight)
        }

        private func complete(_ id: WindowId, item: Item, result: WriteResult?) {
            let entry = item.entry
            stateLock.lock()
            let current = entry.latestItem === item && item.isLive
            if current && !retryCounts.isEmpty { retryCounts[id] = nil }
            let stillPending = entry.desiredItem != nil || (!pendingRetries.isEmpty && pendingRetries[id] != nil)
            stateLock.unlock()
            guard !stillPending else { return }
            owner?.clearPending(entry, ticket: item)
            if current, let result { owner?.report(result, ticket: item) }
        }

        private func scheduleRetryOrFail(
            _ id: WindowId,
            item: Item,
            writeStartedAt: CFAbsoluteTime
        ) {
            let entry = item.entry
            stateLock.lock()
            guard !stopped, entry.latestItem === item, item.isLive else {
                stateLock.unlock()
                owner?.clearPending(entry, ticket: item)
                return
            }
            retryCounts[id, default: 0] += 1
            let count = retryCounts[id, default: 0]
            stateLock.unlock()

            guard let delay = InteractionLatencyPolicy.frameRetryDelay(count: count) else {
                Trace.log("write FAILED id=\(id) pid=\(lane.pid) \(Trace.ms(writeStartedAt))")
                stateLock.lock()
                let shouldInvalidate = !stopped && entry.latestItem === item && item.isLive
                stateLock.unlock()
                if shouldInvalidate {
                    owner?.invalidate(id)
                }
                complete(id, item: item, result: .failed(item.record))
                return
            }

            Trace.Metrics.record(.frameRetries)
            Trace.log("write busy-retry id=\(id) pid=\(lane.pid) lane=\(delay)s \(Trace.ms(writeStartedAt))")
            stateLock.lock()
            guard !stopped, entry.latestItem === item, item.isLive else {
                stateLock.unlock()
                owner?.clearPending(entry, ticket: item)
                return
            }
            pendingRetries[id] = PendingRetry(
                item: item,
                deadline: clock.now() + delay
            )
            scheduleRetryWakeLocked()
            stateLock.unlock()
        }

        private func cancelWakesLocked() {
            if let wake = retryWake { clock.cancel(wake) }
            if let wake = verifyWake { clock.cancel(wake) }
            retryWake = nil
            verifyWake = nil
            verifyWakeDeadline = nil
        }

        private func scheduleRetryWakeLocked() {
            if let wake = retryWake { clock.cancel(wake) }
            retryWake = nil
            guard !stopped, let next = pendingRetries.values.min(by: { $0.deadline < $1.deadline })
            else { return }
            retryWake = clock.schedule(lane, max(0, next.deadline - clock.now())) { [weak self] in
                self?.fireDueRetries()
            }
        }

        private func scheduleVerifyWakeLocked() {
            var minDeadline = Double.infinity
            var writeIdx = 0
            for i in 0..<verifyEntries.count {
                let entry = verifyEntries[i]
                let d = entry.verifyDeadline
                if !d.isNaN {
                    if d < minDeadline { minDeadline = d }
                    if writeIdx != i { verifyEntries[writeIdx] = entry }
                    writeIdx += 1
                } else {
                    entry.inVerifyList = false
                }
            }
            if writeIdx < verifyEntries.count {
                verifyEntries.removeSubrange(writeIdx..<verifyEntries.count)
            }
            guard !stopped, minDeadline.isFinite else {
                if let wake = verifyWake { clock.cancel(wake) }
                verifyWake = nil
                verifyWakeDeadline = nil
                return
            }
            if verifyWake != nil, let current = verifyWakeDeadline, current <= minDeadline {
                return
            }
            if let wake = verifyWake { clock.cancel(wake) }
            verifyWakeDeadline = minDeadline
            verifyWake = clock.schedule(lane, max(0, minDeadline - clock.now())) { [weak self] in
                self?.fireDueVerifications()
            }
        }

        func deferVerification(_ id: WindowId) {
            stateLock.lock()
            let existing = verifyEntries.first(where: { $0.id == id && !$0.verifyDeadline.isNaN })
            guard existing != nil || verifyAttempts[id] != nil else {
                stateLock.unlock()
                return
            }
            verifyAttempts[id] = nil
            if let existing {
                existing.verifyDeadline = clock.now() + InteractionLatencyPolicy.frameVerificationDelay
            }
            verifyWakeDeadline = nil
            scheduleVerifyWakeLocked()
            stateLock.unlock()
        }

        func acceptVerification(_ id: WindowId) {
            stateLock.lock()
            for entry in verifyEntries where entry.id == id {
                entry.verifyDeadline = .nan
            }
            verifyAttempts[id] = nil
            settling[id] = nil
            verifyWakeDeadline = nil
            scheduleVerifyWakeLocked()
            stateLock.unlock()
        }

        func verificationAttemptCount(_ id: WindowId) -> Int {
            stateLock.lock()
            defer { stateLock.unlock() }
            return verifyAttempts[id] ?? 0
        }

        func unsettledVerifications() -> Set<WindowId> {
            stateLock.lock()
            defer { stateLock.unlock() }
            var result: Set<WindowId> = []
            for entry in verifyEntries where !entry.verifyDeadline.isNaN {
                result.insert(entry.id)
            }
            if !verifyAttempts.isEmpty {
                result.formUnion(verifyAttempts.keys)
            }
            return result
        }

        private func fireDueVerifications() {
            let now = clock.now()
            stateLock.lock()
            verifyWake = nil
            verifyWakeDeadline = nil
            var comparable: [WindowId: Item] = [:]
            for cacheEntry in verifyEntries {
                let d = cacheEntry.verifyDeadline
                guard !d.isNaN, d <= now else { continue }
                cacheEntry.verifyDeadline = .nan
                let id = cacheEntry.id
                // A write whose transition ended, or whose window was forgotten, is verified by
                // the write that follows it; re-arming it here woke the lane 20 times a second
                // for as long as nothing did.
                guard let item = cacheEntry.latestItem, item.isLive else {
                    verifyAttempts[id] = nil
                    settling[id] = nil
                    continue
                }
                guard cacheEntry.desiredItem == nil, pendingRetries[id] == nil else {
                    cacheEntry.verifyDeadline = now + InteractionLatencyPolicy.frameVerificationDelay
                    continue
                }
                comparable[id] = item
            }
            scheduleVerifyWakeLocked()
            let isStopped = stopped
            stateLock.unlock()
            guard !comparable.isEmpty, !isStopped else { return }
            let liveIDs = Set(comparable.compactMap { $0.value.isLive ? $0.key : nil })
            guard !liveIDs.isEmpty else { return }

            Trace.Metrics.record(.frameVerifies)
            let observed = owner?.windowWriter.probeFrames(liveIDs) ?? [:]
            var mismatches: [(WindowId, Item, Box)] = []
            var verifiedEntries: [WindowCacheEntry] = []
            stateLock.lock()
            for (id, item) in comparable {
                // A write another one superseded, or one whose frame cannot be read, is verified by
                // what follows it: its attempts end here, or outstanding would list it for good.
                guard item.isLive, item.entry.latestItem === item, let frame = observed[id] else {
                    verifyAttempts[id] = nil
                    settling[id] = nil
                    continue
                }
                let target = item.frame
                if FrameApplier.verificationMatch(target, frame, positionOnly: item.record.isFixedSize) {
                    verifyAttempts[id] = nil
                    settling[id] = nil
                    verifiedEntries.append(item.entry)
                } else {
                    let settlingSince = settling[id]?.since ?? now
                    if FrameApplier.frameMoving(frame, settling[id]?.frame ?? item.observed),
                        now - settlingSince < InteractionLatencyPolicy.frameSettleLimit
                    {
                        if settling[id] == nil {
                            Trace.log("verify settling id=\(id) pid=\(lane.pid)")
                        }
                        settling[id] = (frame: frame, since: settlingSince)
                        setVerifyDeadlineLocked(
                            item.entry,
                            now + InteractionLatencyPolicy.frameVerificationDelay
                        )
                        continue
                    }
                    settling[id] = nil
                    let attempts = (verifyAttempts[id] ?? 0) + 1
                    if attempts <= InteractionLatencyPolicy.frameVerificationRewrites + 1 {
                        verifyAttempts[id] = attempts
                        setVerifyDeadlineLocked(
                            item.entry,
                            clock.now() + InteractionLatencyPolicy.frameVerificationDelay
                        )
                        mismatches.append((id, item, frame))
                    } else {
                        // The last rewrite was written: the verification of this write is over.
                        verifyAttempts[id] = nil
                    }
                }
            }
            scheduleVerifyWakeLocked()
            stateLock.unlock()
            if !verifiedEntries.isEmpty {
                owner?.verified(verifiedEntries)
            }
            for (id, item, frame) in mismatches {
                let target = item.frame
                Trace.log("verify mismatch id=\(id) pid=\(lane.pid) target=(\(target.x),\(target.y),\(target.width)x\(target.height)) observed=(\(frame.x),\(frame.y),\(frame.width)x\(frame.height))")
                owner?.reportMismatch(id, target: target, observed: frame, ticket: item)
            }
        }

        private func fireDueRetries() {
            let now = clock.now()
            stateLock.lock()
            retryWake = nil
            let due = pendingRetries.filter { $0.value.deadline <= now }
            for (id, pending) in due {
                pendingRetries[id] = nil
                let entry = pending.item.entry
                // drain handles an ended transition and releases its pending ticket.
                if !stopped, entry.latestItem === pending.item {
                    if entry.desiredItem == nil { desiredEntries.append(entry) }
                    entry.desiredItem = pending.item
                }
            }
            scheduleRetryWakeLocked()
            let shouldDrain = !desiredEntries.isEmpty && !drainScheduled
            if shouldDrain { drainScheduled = true }
            stateLock.unlock()
            if shouldDrain { drain() }
        }
    }

    private enum WriteResult {
        case succeeded(WindowRecord)
        case failed(WindowRecord)
    }

    private let injectedApplyFrame: ApplyFrame?
    private let clock: LaneClock
    private let lanesLock = UnfairLock()
    private var writers: [pid_t: ApplicationWriter] = [:]
    private var acceptingWrites = true

    private let cacheLock = UnfairLock()
    private let ticketLock = UnfairLock()
    private let windowCache = FlatWindowMap<WindowCacheEntry>(minimumCapacity: 64)
    private var pendingCount = 0
    private var constraintCount = 0
    private var echoCount = 0
    // Main-thread scratch buffers for batch coalescing, ticket cancellation, and item release.
    private var coalesceDepth = 0
    private var coalescedWrites: [BatchWrite] = []
    private var cancelTicketsScratch: [Item] = []
    private var supersededScratch: [Item] = []
    private var batchItemsScratch: [Item] = []
    private let echoDuration: Double = 0.35

    /// Where a write, its timeout, a read-back and the application's lane come from.
    package let windowWriter: any WindowWriter

    /// A lane reports a write's result while the engine says where the report goes, so the closure
    /// is read and swapped under one lock.
    private let resultLock = UnfairLock()
    private var resultSink: (([WindowRecord], [WindowRecord]) -> Void)?
    private var needsSuccessReport = true

    private func withResultSink<T>(_ access: (inout (([WindowRecord], [WindowRecord]) -> Void)?) -> T) -> T {
        resultLock.lock()
        defer { resultLock.unlock() }
        return access(&resultSink)
    }

    package func setNeedsSuccessReport(_ needed: Bool) {
        resultLock.lock()
        needsSuccessReport = needed
        resultLock.unlock()
    }

    private var wantsSuccessReport: Bool {
        resultLock.lock()
        let wanted = resultSink != nil && needsSuccessReport
        resultLock.unlock()
        return wanted
    }

    package var onFrameMismatch: ((WindowId, Box, Box) -> Void)?

    package var onWriteResults: (([WindowRecord], [WindowRecord]) -> Void)? {
        get { withResultSink { $0 } }
        set { withResultSink { $0 = newValue } }
    }

    /// `applyFrame` stands in for the whole write when a suite scripts what the application took.
    package init(writer: any WindowWriter, applyFrame: ApplyFrame? = nil, clock: LaneClock = .lane) {
        self.windowWriter = writer
        injectedApplyFrame = applyFrame
        self.clock = clock
    }

    /// `reference` is the frame the window last wrote or was seen at when the write was
    /// queued; the record's own frame belongs to the main thread.
    private func applyFrame(
        _ record: WindowRecord,
        _ frame: Box,
        _ reference: Box,
        _ positionFirst: Bool,
        _ forceSize: Bool,
        _ sizeWritten: Bool
    ) -> ApplyOutcome {
        if let injectedApplyFrame {
            return ApplyOutcome(
                applied: injectedApplyFrame(record, frame, reference, positionFirst, forceSize),
                sizeWritten: false
            )
        }
        return FrameApplier.applyStrike(
            record, frame, reference: reference,
            positionFirst: positionFirst, forceSize: forceSize,
            sizeWritten: sizeWritten
        ) { attribute, value in
            windowWriter.setAttribute(attribute, of: record, to: value)
        }
    }

    func registerEcho(_ id: WindowId) {
        let deadline = CFAbsoluteTimeGetCurrent() + echoDuration
        cacheLock.lock()
        let entry: WindowCacheEntry
        if let existing = windowCache[id] {
            entry = existing
        } else {
            entry = WindowCacheEntry(id: id)
            windowCache[id] = entry
        }
        if entry.echoDeadline == 0 { echoCount += 1 }
        entry.echoDeadline = deadline
        cacheLock.unlock()
    }

    func consumeEcho(_ id: WindowId) -> Bool {
        cacheLock.lock()
        guard echoCount > 0, let entry = windowCache[id], entry.echoDeadline > 0 else {
            cacheLock.unlock()
            return false
        }
        if CFAbsoluteTimeGetCurrent() > entry.echoDeadline {
            entry.echoDeadline = 0
            echoCount -= 1
            cacheLock.unlock()
            return false
        }
        cacheLock.unlock()
        return true
    }

    func sweepExpired() {
        cacheLock.lock()
        guard echoCount > 0 else {
            cacheLock.unlock()
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        windowCache.forEach { _, entry in
            if entry.echoDeadline > 0 && entry.echoDeadline <= now {
                entry.echoDeadline = 0
                echoCount -= 1
            }
        }
        cacheLock.unlock()
    }

    func invalidate(_ id: WindowId) {
        cacheLock.lock()
        if let entry = windowCache[id] {
            entry.lastWritten = nil
            entry.lastWrittenAt = nil
            entry.streamed = false
        }
        cacheLock.unlock()
    }

    /// `forceSize` writes the size although the reference holds it already;
    /// `positionFirst` writes it after the position, for a window that may
    /// have been fitted to another display on its way to the frame.
    package func enqueue(
        _ record: WindowRecord,
        frame: Box,
        verifiable: Bool = true,
        anchoredRight: Bool = false,
        forceSize: Bool = false,
        positionFirst: Bool = false,
        background: Bool = false,
        operation: TransitionOperation? = nil
    ) {
        lanesLock.lock()
        guard acceptingWrites else {
            lanesLock.unlock()
            return
        }
        let writer: ApplicationWriter
        if let existing = writers[record.pid] {
            writer = existing
        } else {
            writer = ApplicationWriter(owner: self, lane: windowWriter.lane(for: record.pid), writer: windowWriter, clock: clock)
            writers[record.pid] = writer
        }
        lanesLock.unlock()

        let now = CFAbsoluteTimeGetCurrent()
        let echoDeadline = now + echoDuration
        let id = record.windowID
        let item: Item
        var oldTicketToCancel: Item?
        cacheLock.lock()
        let entry: WindowCacheEntry
        if let existing = windowCache[id] {
            entry = existing
            entry.pid = record.pid
            if let constraint = entry.constraint {
                if FrameApplier.verificationMatch(constraint.target, frame) {
                    cacheLock.unlock()
                    return
                }
                entry.constraint = nil
                constraintCount -= 1
            }
            if !forceSize, !entry.pending, !entry.streamed,
                let prev = entry.lastWritten,
                FrameApplier.boxesEqual(prev, frame)
            {
                cacheLock.unlock()
                return
            }
        } else {
            entry = WindowCacheEntry(id: id, pid: record.pid)
            windowCache[id] = entry
        }
        let lifetime: WriteTicket
        if let existing = entry.lifetime {
            lifetime = existing
        } else {
            lifetime = WriteTicket(lock: ticketLock)
            entry.lifetime = lifetime
        }
        item = Item(
            ticketLock: ticketLock, lifetime: lifetime, entry: entry, record: record, frame: frame,
            observed: record.frame, verifiable: verifiable, anchoredRight: anchoredRight,
            forceSize: forceSize, positionFirst: positionFirst, background: background,
            sizeWritten: false, operation: operation, enqueuedAt: now
        )
        oldTicketToCancel = entry.ticket
        entry.ticket = item
        if !entry.pending {
            entry.pending = true
            pendingCount += 1
        }
        if entry.echoDeadline == 0 { echoCount += 1 }
        entry.echoDeadline = echoDeadline
        cacheLock.unlock()
        if let oldTicketToCancel { oldTicketToCancel.cancel() }
        writer.enqueue(item, isFresh: true)
    }

    struct BatchWrite {
        let record: WindowRecord
        let frame: Box
        let verifiable: Bool
        let anchoredRight: Bool
        let forceSize: Bool
        let positionFirst: Bool
        let background: Bool
    }

    /// Coalesces multiple `enqueueBatch` calls (e.g. active relayout + inactive workspace parking)
    /// into a single lock acquisition and single lane wake so the worker thread does not contend
    /// on `cacheLock` while the main thread is still preparing the rest of the mutation.
    package func withCoalescedBatches<T>(_ body: () throws -> T) rethrows -> T {
        coalesceDepth += 1
        defer {
            coalesceDepth -= 1
            if coalesceDepth == 0 && !coalescedWrites.isEmpty {
                var writes: [BatchWrite] = []
                swap(&writes, &coalescedWrites)
                enqueueBatchNow(writes)
                writes.removeAll(keepingCapacity: true)
                if coalescedWrites.isEmpty {
                    swap(&writes, &coalescedWrites)
                }
            }
        }
        return try body()
    }

    func enqueueBatch(_ writes: [BatchWrite]) {
        guard !writes.isEmpty else { return }
        if coalesceDepth > 0 {
            coalescedWrites.append(contentsOf: writes)
            return
        }
        enqueueBatchNow(writes)
    }

    private func enqueueBatchNow(_ writes: [BatchWrite]) {
        guard !writes.isEmpty else { return }
        if writes.count == 1 {
            let w = writes[0]
            enqueue(
                w.record, frame: w.frame, verifiable: w.verifiable,
                anchoredRight: w.anchoredRight, forceSize: w.forceSize, positionFirst: w.positionFirst,
                background: w.background
            )
            return
        }

        // 1. Resolve ApplicationWriter per write under a single lanesLock acquisition.
        var resolvedWriters: [ApplicationWriter] = []
        let firstPid = writes[0].record.pid
        var singlePid = true
        lanesLock.lock()
        guard acceptingWrites else {
            lanesLock.unlock()
            return
        }
        var lastPid = firstPid
        var lastWriter: ApplicationWriter
        if let existing = writers[firstPid] {
            lastWriter = existing
        } else {
            lastWriter = ApplicationWriter(owner: self, lane: windowWriter.lane(for: firstPid), writer: windowWriter, clock: clock)
            writers[firstPid] = lastWriter
        }
        for i in 1..<writes.count {
            let pid = writes[i].record.pid
            if pid == lastPid {
                if !singlePid { resolvedWriters.append(lastWriter) }
            } else {
                if singlePid {
                    singlePid = false
                    resolvedWriters.reserveCapacity(writes.count)
                    for _ in 0..<i { resolvedWriters.append(lastWriter) }
                }
                let writer: ApplicationWriter
                if let existing = writers[pid] {
                    writer = existing
                } else {
                    writer = ApplicationWriter(owner: self, lane: windowWriter.lane(for: pid), writer: windowWriter, clock: clock)
                    writers[pid] = writer
                }
                lastPid = pid
                lastWriter = writer
                resolvedWriters.append(writer)
            }
        }
        lanesLock.unlock()

        // 2. Issue tickets, update caches, and stamp echoes under cacheLock.
        // Cancel and release superseded tickets AFTER releasing `cacheLock` so worker
        // threads never stall behind ticket cancellation or ARC deallocations.
        let now = CFAbsoluteTimeGetCurrent()
        let echoDeadline = now + echoDuration
        var items: [Item] = []
        swap(&items, &batchItemsScratch)
        items.removeAll(keepingCapacity: true)
        if items.capacity < writes.count { items.reserveCapacity(writes.count) }
        var itemWriters: [ApplicationWriter] = []
        if !singlePid { itemWriters.reserveCapacity(writes.count) }
        var toCancel: [Item] = []
        swap(&toCancel, &cancelTicketsScratch)
        toCancel.removeAll(keepingCapacity: true)

        cacheLock.lock()
        let cache = windowCache
        let hasConstraints = constraintCount > 0
        for i in 0..<writes.count {
            let w = writes[i]
            let record = w.record
            let id = record.windowID
            let entry: WindowCacheEntry
            if let existing = cache[id] {
                entry = existing
                entry.pid = record.pid
                if hasConstraints, let constraint = entry.constraint {
                    if FrameApplier.verificationMatch(constraint.target, w.frame) {
                        continue
                    }
                    entry.constraint = nil
                    constraintCount -= 1
                }
                if !w.forceSize, !entry.pending, !entry.streamed,
                    let prev = entry.lastWritten,
                    FrameApplier.boxesEqual(prev, w.frame)
                {
                    continue
                }
            } else {
                entry = WindowCacheEntry(id: id, pid: record.pid)
                cache[id] = entry
            }
            let lifetime: WriteTicket
            if let existing = entry.lifetime {
                lifetime = existing
            } else {
                lifetime = WriteTicket(lock: ticketLock)
                entry.lifetime = lifetime
            }
            let item = Item(
                ticketLock: ticketLock, lifetime: lifetime, entry: entry, record: record, frame: w.frame,
                observed: record.frame, verifiable: w.verifiable,
                anchoredRight: w.anchoredRight, forceSize: w.forceSize,
                positionFirst: w.positionFirst, background: w.background,
                sizeWritten: false, operation: nil, enqueuedAt: now
            )
            if let oldTicket = entry.ticket {
                toCancel.append(oldTicket)
            }
            entry.ticket = item
            if !entry.pending {
                entry.pending = true
                pendingCount += 1
            }
            if entry.echoDeadline == 0 { echoCount += 1 }
            entry.echoDeadline = echoDeadline
            items.append(item)
            if !singlePid { itemWriters.append(resolvedWriters[i]) }
        }
        cacheLock.unlock()

        if !toCancel.isEmpty {
            ticketLock.lock()
            for old in toCancel { old.valid = false }
            ticketLock.unlock()
            toCancel.removeAll(keepingCapacity: true)
        }
        swap(&toCancel, &cancelTicketsScratch)
        guard !items.isEmpty else {
            swap(&items, &batchItemsScratch)
            return
        }

        // 3. Hand off to ApplicationWriter(s).
        var superseded: [Item] = []
        swap(&superseded, &supersededScratch)
        if singlePid {
            lastWriter.enqueueBatch(items, superseded: &superseded)
        } else {
            var grouped: [ObjectIdentifier: (ApplicationWriter, [Item])] = [:]
            grouped.reserveCapacity(min(items.count, 8))
            for i in 0..<items.count {
                let writer = itemWriters[i]
                let key = ObjectIdentifier(writer)
                if let idx = grouped.index(forKey: key) {
                    grouped.values[idx].1.append(items[i])
                } else {
                    grouped[key] = (writer, [items[i]])
                }
            }
            for (_, pair) in grouped {
                pair.0.enqueueBatch(pair.1, superseded: &superseded)
            }
        }
        swap(&superseded, &supersededScratch)
        items.removeAll(keepingCapacity: true)
        swap(&items, &batchItemsScratch)
    }

    /// A glide's frame: written once, newest first, never read back.
    package func stream(
        _ record: WindowRecord, frame: Box, anchoredRight: Bool = false, forceSize: Bool = false,
        operation: TransitionOperation? = nil
    ) {
        lanesLock.lock()
        guard acceptingWrites else {
            lanesLock.unlock()
            return
        }
        let writer: ApplicationWriter
        if let existing = writers[record.pid] {
            writer = existing
        } else {
            writer = ApplicationWriter(owner: self, lane: windowWriter.lane(for: record.pid), writer: windowWriter, clock: clock)
            writers[record.pid] = writer
        }
        lanesLock.unlock()

        let now = CFAbsoluteTimeGetCurrent()
        let echoDeadline = now + echoDuration
        let id = record.windowID
        let entry: WindowCacheEntry
        let lifetime: WriteTicket
        cacheLock.lock()
        if let existing = windowCache[id] {
            entry = existing
            entry.pid = record.pid
            if let existingLifetime = entry.lifetime {
                lifetime = existingLifetime
            } else {
                lifetime = WriteTicket(lock: ticketLock)
                entry.lifetime = lifetime
            }
        } else {
            entry = WindowCacheEntry(id: id, pid: record.pid)
            lifetime = WriteTicket(lock: ticketLock)
            entry.lifetime = lifetime
            windowCache[id] = entry
        }
        if entry.echoDeadline == 0 { echoCount += 1 }
        entry.echoDeadline = echoDeadline
        cacheLock.unlock()
        writer.glide(entry: entry)
        writer.stream(
            Item(
                ticketLock: ticketLock, lifetime: lifetime, entry: entry, record: record, frame: frame,
                observed: record.frame, verifiable: false, anchoredRight: anchoredRight,
                forceSize: forceSize, positionFirst: false, background: false, sizeWritten: false,
                operation: operation, enqueuedAt: now
            )
        )
    }

    package func cancelPending(windowIDs: Set<WindowId>) {
        var byPID: [pid_t: [WindowCacheEntry]] = [:]
        cacheLock.lock()
        ticketLock.lock()
        for id in windowIDs {
            guard let entry = windowCache[id] else { continue }
            entry.ticket?.valid = false
            entry.ticket = nil
            entry.lifetime?.valid = false
            entry.lifetime = nil
            let pid = entry.pid
            if pid != 0 { byPID[pid, default: []].append(entry) }
            if entry.pending {
                entry.pending = false
                pendingCount -= 1
                entry.lastWritten = nil
                entry.lastWrittenAt = nil
                entry.streamed = false
            }
        }
        ticketLock.unlock()
        cacheLock.unlock()
        lanesLock.lock()
        let affected = byPID.compactMap { pid, entries in writers[pid].map { ($0, entries) } }
        lanesLock.unlock()
        for (writer, entries) in affected { writer.forget(entries: entries) }
    }

    package func forget(window id: WindowId) {
        cacheLock.lock()
        let old = windowCache.removeValue(forKey: id)
        if let old {
            ticketLock.lock()
            old.ticket?.valid = false
            old.lifetime?.valid = false
            ticketLock.unlock()
            if old.pending {
                old.pending = false
                pendingCount -= 1
            }
            if old.constraint != nil {
                old.constraint = nil
                constraintCount -= 1
            }
            if old.echoDeadline > 0 {
                old.echoDeadline = 0
                echoCount -= 1
            }
        }
        cacheLock.unlock()

        if let old, old.pid != 0 {
            lanesLock.lock()
            let writer = writers[old.pid]
            lanesLock.unlock()
            writer?.forget(window: old)
        }
    }

    package func forget(pid: pid_t) {
        lanesLock.lock()
        let writer = writers.removeValue(forKey: pid)
        lanesLock.unlock()
        writer?.cancel()

        cacheLock.lock()
        var ids: [WindowId] = []
        windowCache.forEach { id, entry in
            if entry.pid == pid { ids.append(id) }
        }
        ticketLock.lock()
        for id in ids {
            if let old = windowCache.removeValue(forKey: id) {
                old.ticket?.valid = false
                old.lifetime?.valid = false
                if old.pending {
                    old.pending = false
                    pendingCount -= 1
                }
                if old.constraint != nil {
                    old.constraint = nil
                    constraintCount -= 1
                }
                if old.echoDeadline > 0 {
                    old.echoDeadline = 0
                    echoCount -= 1
                }
            }
        }
        ticketLock.unlock()
        cacheLock.unlock()
    }

    private func clearPending(_ entry: WindowCacheEntry, ticket: Item? = nil) {
        cacheLock.lock()
        if entry.pending, ticket == nil || entry.ticket === ticket {
            entry.pending = false
            pendingCount -= 1
        }
        cacheLock.unlock()
    }

    private func clearPendingEntries(_ entries: [WindowCacheEntry]) {
        guard !entries.isEmpty else { return }
        cacheLock.lock()
        for entry in entries where entry.pending {
            entry.pending = false
            pendingCount -= 1
        }
        cacheLock.unlock()
    }

    private func clearPendingBatch(_ items: [Item]) {
        guard !items.isEmpty else { return }
        cacheLock.lock()
        for item in items {
            let entry = item.entry
            if entry.pending, entry.ticket === item {
                entry.pending = false
                pendingCount -= 1
            }
        }
        cacheLock.unlock()
    }

    private func lastWrittenBox(_ id: WindowId) -> Box? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return windowCache[id]?.lastWritten
    }

    private func fillLastWrittenBoxes(for items: [Item], into result: inout [Box?]) {
        result.removeAll(keepingCapacity: true)
        if result.capacity < items.count { result.reserveCapacity(items.count) }
        cacheLock.lock()
        for item in items {
            result.append(item.entry.lastWritten)
        }
        cacheLock.unlock()
    }

    /// Whether the cached frame is a glide's, written without a read-back: a landing on it
    /// is verified, while a landing on a frame the applier verified already is not.
    private func lastWrittenWasStreamed(_ entry: WindowCacheEntry) -> Bool {
        cacheLock.lock()
        let streamed = entry.streamed
        cacheLock.unlock()
        return streamed
    }

    /// A read-back confirmed the windows at their cached frames: a landing on them needs no new one.
    private func verified(_ entries: [WindowCacheEntry]) {
        cacheLock.lock()
        for entry in entries { entry.streamed = false }
        cacheLock.unlock()
    }

    private func recordLastWrittenBatch(_ entries: [(item: Item, clearPending: Bool)]) {
        let now = CFAbsoluteTimeGetCurrent()
        cacheLock.lock()
        ticketLock.lock()
        for entry in entries {
            let item = entry.item
            let cacheEntry = item.entry
            if item.lifetime.valid {
                cacheEntry.lastWritten = item.frame
                cacheEntry.lastWrittenAt = now
                cacheEntry.streamed = false
            }
            if entry.clearPending, cacheEntry.pending, cacheEntry.ticket === item {
                cacheEntry.pending = false
                pendingCount -= 1
            }
        }
        ticketLock.unlock()
        cacheLock.unlock()
    }

    private func recordStreamResult(_ item: Item, applied: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let entry = item.entry
        guard windowCache[entry.id] === entry, entry.lifetime === item.lifetime else { return }
        entry.lastWritten = applied ? item.frame : nil
        entry.lastWrittenAt = applied ? now : nil
        entry.streamed = applied
    }

    private func report(_ result: WriteResult, ticket: Item) {
        guard let report = onWriteResults else { return }
        DispatchQueue.main.async(flags: Self.emptyFlags) {
            guard ticket.isValid else { return }
            switch result {
            case .succeeded(let record): report([record], [])
            case .failed(let record): report([], [record])
            }
        }
    }

    private func reportBatch(succeeded: [Item], failed: [Item]) {
        guard let report = onWriteResults else { return }
        let lock = ticketLock
        DispatchQueue.main.async(flags: Self.emptyFlags) {
            var ok: [WindowRecord] = []
            var bad: [WindowRecord] = []
            lock.lock()
            if !succeeded.isEmpty {
                ok.reserveCapacity(succeeded.count)
                for item in succeeded where item.valid && item.lifetime.valid {
                    ok.append(item.record)
                }
            }
            if !failed.isEmpty {
                bad.reserveCapacity(failed.count)
                for item in failed where item.valid && item.lifetime.valid {
                    bad.append(item.record)
                }
            }
            lock.unlock()
            if !ok.isEmpty || !bad.isEmpty {
                report(ok, bad)
            }
        }
    }

    func adoptionReassertTarget(_ id: WindowId, target: Box) -> Box? {
        guard let observed = windowWriter.probeFrames([id])[id] else { return target }
        return FrameApplier.verificationMatch(target, observed) ? nil : target
    }

    package func isConstrained(_ id: WindowId, frame: Box) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard constraintCount > 0, let constraint = windowCache[id]?.constraint else { return false }
        return FrameApplier.verificationMatch(constraint.target, frame)
    }

    func verificationExhausted(_ id: WindowId) -> Bool {
        let attempts = writer(for: id)?.verificationAttemptCount(id) ?? 0
        return attempts > InteractionLatencyPolicy.frameVerificationRewrites
    }

    func deferVerification(_ id: WindowId) {
        writer(for: id)?.deferVerification(id)
    }

    /// Ends the verification of a window without judging its target: nothing the display can
    /// show was written for it, so its frame confirms or refuses nothing, and a later layout
    /// asks for the target again.
    func cancelVerification(_ id: WindowId) {
        writer(for: id)?.acceptVerification(id)
    }

    package func accept(_ id: WindowId, infeasible target: Box, shown: Box? = nil) {
        Trace.log("frame accepted id=\(id) target=(\(target.x),\(target.y),\(target.width)x\(target.height))")
        cacheLock.lock()
        let entry: WindowCacheEntry
        if let existing = windowCache[id] {
            entry = existing
        } else {
            entry = WindowCacheEntry(id: id)
            windowCache[id] = entry
        }
        if entry.constraint == nil { constraintCount += 1 }
        entry.constraint = AcceptedConstraint(target: target, shown: shown)
        cacheLock.unlock()
        writer(for: id)?.acceptVerification(id)
    }

    private func writer(for id: WindowId) -> ApplicationWriter? {
        cacheLock.lock()
        let pid = windowCache[id]?.pid
        cacheLock.unlock()
        guard let pid, pid != 0 else { return nil }
        lanesLock.lock()
        defer { lanesLock.unlock() }
        return writers[pid]
    }

    private func reportMismatch(_ id: WindowId, target: Box, observed: Box, ticket: Item) {
        DispatchQueue.main.async { [weak self] in
            guard ticket.isValid else { return }
            self?.onFrameMismatch?(id, target, observed)
        }
    }

    package var hasPendingWork: Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return pendingCount > 0
    }

    package func unsettledWrites() -> (queued: Set<WindowId>, verifying: Set<WindowId>) {
        cacheLock.lock()
        var queued: Set<WindowId> = []
        if pendingCount > 0 {
            queued.reserveCapacity(pendingCount)
            windowCache.forEach { id, entry in
                if entry.pending { queued.insert(id) }
            }
        }
        cacheLock.unlock()
        lanesLock.lock()
        let current = writers.isEmpty ? [] : Array(writers.values)
        lanesLock.unlock()
        guard !current.isEmpty else { return (queued, []) }
        var verifying: Set<WindowId> = []
        for writer in current {
            let pending = writer.unsettledVerifications()
            if !pending.isEmpty { verifying.formUnion(pending) }
        }
        return (queued, verifying)
    }

    package func acceptedConstraints() -> [WindowId: AcceptedConstraint] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard constraintCount > 0 else { return [:] }
        var result: [WindowId: AcceptedConstraint] = [:]
        result.reserveCapacity(constraintCount)
        windowCache.forEach { id, entry in
            if let constraint = entry.constraint {
                result[id] = constraint
            }
        }
        return result
    }

    /// `now` is the engine's clock: the lane stamps a write with the system's time, and a suite
    /// moves the engine's clock past the 150 ms instead of waiting it out.
    func classifyOwnWriteInFlight(_ id: WindowId, observed: Box? = nil, now: CFAbsoluteTime) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let entry = windowCache[id] else { return false }
        return Self.ownWriteInFlight(
            pending: entry.pending,
            lastWritten: entry.lastWritten,
            writtenAt: entry.lastWrittenAt,
            observed: observed,
            now: now
        )
    }

    /// Runs `body` under a single `cacheLock` acquisition so batch callers (reconcile drift and
    /// inactive-parking sweeps) can query in-flight and constraint state without N lock round trips.
    func withReadOnlyWriteState<T>(
        now: CFAbsoluteTime,
        _ body: (_ inFlight: (WindowId) -> Bool, _ isConstrained: (WindowId, Box) -> Bool) -> T
    ) -> T {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        let hasConstraints = constraintCount > 0
        return body(
            { id in
                guard let entry = windowCache[id] else { return false }
                return Self.ownWriteInFlight(
                    pending: entry.pending,
                    lastWritten: entry.lastWritten,
                    writtenAt: entry.lastWrittenAt,
                    observed: nil,
                    now: now
                )
            },
            { id, frame in
                guard hasConstraints, let constraint = windowCache[id]?.constraint else { return false }
                return FrameApplier.verificationMatch(constraint.target, frame)
            }
        )
    }

    package static func ownWriteInFlight(
        pending: Bool,
        lastWritten: Box?,
        writtenAt: CFAbsoluteTime?,
        observed: Box?,
        now: CFAbsoluteTime
    ) -> Bool {
        if pending { return true }
        guard let lastWritten else { return false }
        if let observed, boxesEqual(lastWritten, observed) { return true }
        if let writtenAt, now - writtenAt < 0.15 { return true }
        return false
    }

    package func flushAndWait() {
        lanesLock.lock()
        acceptingWrites = false
        let currentWriters = Array(writers.values)
        lanesLock.unlock()
        for writer in currentWriters { writer.stopAndFlush() }
    }

    private static func boxesEqual(_ left: Box, _ right: Box) -> Bool {
        abs(left.x - right.x) < 0.5 && abs(left.y - right.y) < 0.5
            && abs(left.width - right.width) < 0.5
            && abs(left.height - right.height) < 0.5
    }

    package static func verificationMatch(_ target: Box, _ observed: Box, positionOnly: Bool = false) -> Bool {
        abs(target.x - observed.x) <= 1 && abs(target.y - observed.y) <= 1
            && (positionOnly || (abs(target.width - observed.width) <= 1 && abs(target.height - observed.height) <= 1))
    }

    package static func frameMoving(_ a: Box, _ b: Box) -> Bool {
        abs(a.x - b.x) >= 0.5 || abs(a.y - b.y) >= 0.5
            || abs(a.width - b.width) >= 0.5 || abs(a.height - b.height) >= 0.5
    }

    /// Writes `frame` to the window `record` holds through `setAttribute`, the size before the
    /// position unless `positionFirst`; a size `reference` already has is left alone unless `forceSize`.
    package static func applyNow(
        _ record: WindowRecord,
        _ frame: Box,
        previous: Box?,
        positionFirst: Bool = false,
        forceSize: Bool = false,
        setAttribute: (WriteAttribute, Box) -> Bool
    ) -> Bool {
        applyStrike(
            record, frame, reference: previous ?? record.frame,
            positionFirst: positionFirst, forceSize: forceSize,
            setAttribute: setAttribute
        ).applied
    }

    private static func applyStrike(
        _ record: WindowRecord,
        _ frame: Box,
        reference: Box,
        positionFirst: Bool = false,
        forceSize: Bool = false,
        sizeWritten: Bool = false,
        setAttribute: (WriteAttribute, Box) -> Bool
    ) -> ApplyOutcome {
        let sizeChanges = reference.width != frame.width || reference.height != frame.height
        let positionChanges = abs(reference.x - frame.x) >= 0.5 || abs(reference.y - frame.y) >= 0.5
        let skipPosition = !positionChanges && !positionFirst && !forceSize
            && sizeChanges && !record.isFixedSize && !sizeWritten
        var sizeAccepted = sizeWritten
        func writeSize() -> Bool {
            if record.isFixedSize { return true }
            if sizeWritten && !forceSize { return true }
            guard sizeChanges || forceSize else { return true }
            guard setAttribute(.size, frame) else { return false }
            sizeAccepted = true
            return true
        }
        func writePosition() -> Bool {
            if skipPosition {
                Trace.Metrics.record(.frameSkippedPos)
                return true
            }
            return setAttribute(.position, frame)
        }
        let applied = positionFirst ? writePosition() && writeSize() : writeSize() && writePosition()
        return ApplyOutcome(applied: applied, sizeWritten: sizeAccepted)
    }

    package static func anchoredRightMovesFirst(reference: Box, target: Box) -> Bool {
        target.x > reference.x + 0.5
    }

    /// Whether moving the window to `target`'s origin before resizing avoids AppKit clamping
    /// the new size against the display's bottom or right edge from `reference`'s origin,
    /// without pushing `reference`'s current size past `workArea`.
    package static func positionBeforeSize(
        reference: Box,
        target: Box,
        workArea: Box
    ) -> Bool {
        let sizeChanges = reference.width != target.width || reference.height != target.height
        guard sizeChanges else { return false }
        let maxX = workArea.x + workArea.width + 1
        let maxY = workArea.y + workArea.height + 1
        let sizeFirstOverflows = !reference.overlaps(workArea)
            || reference.x + target.width > maxX
            || reference.y + target.height > maxY
        guard sizeFirstOverflows else { return false }
        return target.x + reference.width <= maxX && target.y + reference.height <= maxY
    }
}

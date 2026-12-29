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
        private var valid = true
        init(lock: UnfairLock) { self.lock = lock }
        var isValid: Bool { lock.lock(); defer { lock.unlock() }; return valid }
        func cancel() { lock.lock(); valid = false; lock.unlock() }
    }

    private struct Item {
        let ticket: WriteTicket
        let lifetime: WriteTicket
        let record: WindowRecord
        let frame: Box
        /// The record's frame when the write was queued, read on the queuing thread. Scans move
        /// the record's frame on the main thread while a lane writes, so the lane never reads it.
        let observed: Box
        let verifiable: Bool
        let anchoredRight: Bool
        let forceSize: Bool
        /// AppKit fits a window to whichever display holds most of it, the one
        /// it still lies on included, so a size written after a move follows
        /// the position.
        let positionFirst: Bool
        var sizeWritten: Bool
        /// The transition the frame belongs to, when a provider asked for it during one.
        var operation: (any TransitionOperation)? = nil
        /// Monotonic enqueue time for queue-dwell instrumentation.
        var enqueuedAt: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
        /// Whether the write may still run: the ticket was not cancelled and the
        /// transition the frame belongs to, if any, is still live.
        var isLive: Bool { ticket.isValid && operation?.isLive != false }

        /// This write with the strength of `other`: a forced size or a position-first order
        /// lasts until a write of the frame has happened, whichever write asked for it.
        func strengthened(by other: Item) -> Item {
            Item(
                ticket: ticket, lifetime: lifetime, record: record, frame: frame, observed: observed,
                verifiable: verifiable, anchoredRight: anchoredRight,
                forceSize: forceSize || other.forceSize,
                positionFirst: positionFirst || other.positionFirst, sizeWritten: sizeWritten,
                operation: operation, enqueuedAt: min(enqueuedAt, other.enqueuedAt)
            )
        }
    }

    private final class ApplicationWriter {
        private weak var owner: FrameApplier?
        private let lane: ApplicationLane
        private let windowWriter: any WindowWriter
        private let stateLock = UnfairLock()
        private var desired: [WindowId: Item] = [:]
        private var latest: [WindowId: Item] = [:]
        private struct PendingRetry {
            let item: Item
            let deadline: TimeInterval
        }

        private var retryCounts: [WindowId: Int] = [:]
        private var pendingRetries: [WindowId: PendingRetry] = [:]
        private var retryWake: AnyObject?
        private var verifyAt: [WindowId: TimeInterval] = [:]
        private var verifyAttempts: [WindowId: Int] = [:]
        private var settling: [WindowId: (frame: Box, since: TimeInterval)] = [:]
        private var verifyWake: AnyObject?
        private var drainScheduled = false
        private var streaming: [WindowId: (item: Item, landing: UInt64)] = [:]
        private var landings: [WindowId: UInt64] = [:]
        private var streamScheduled = false
        private var stopped = false
        private let clock: LaneClock

        init(owner: FrameApplier, lane: ApplicationLane, writer: any WindowWriter, clock: LaneClock) {
            self.owner = owner
            self.lane = lane
            self.windowWriter = writer
            self.clock = clock
        }

        func enqueue(_ item: Item, isFresh: Bool = false) {
            let id = item.record.windowID
            stateLock.lock()
            guard !stopped else {
                stateLock.unlock()
                return
            }
            guard isFresh ? item.operation?.isLive != false : item.isLive else { stateLock.unlock(); return }
            var item = item
            if let waiting = desired[id], waiting.frame == item.frame {
                // The settle of a glide repeats a landing's frame before the lane
                // wrote it; the stronger write survives.
                item = item.strengthened(by: waiting)
            }
            // Every landing retires the glide frames queued before it, a park's too: its
            // block would otherwise write the old frame over the park, since the drain of the
            // landing runs first when one is scheduled.
            landings[id, default: 0] += 1
            if !streaming.isEmpty { streaming[id] = nil }
            if latest[id]?.frame != item.frame {
                retryCounts[id] = 0
                if !verifyAttempts.isEmpty { verifyAttempts[id] = nil }
                if !verifyAt.isEmpty { verifyAt[id] = nil }
            }
            latest[id] = item
            desired[id] = item
            if !pendingRetries.isEmpty, pendingRetries.removeValue(forKey: id) != nil {
                scheduleRetryWakeLocked()
            }
            let shouldSchedule = !drainScheduled
            if shouldSchedule { drainScheduled = true }
            stateLock.unlock()

            if shouldSchedule {
                lane.async { [weak self] in self?.drain() }
            }
        }

        func enqueueBatch(_ items: [Item]) {
            stateLock.lock()
            guard !stopped else {
                stateLock.unlock()
                return
            }
            var enqueuedAny = false
            var removedRetry = false
            for rawItem in items {
                guard rawItem.operation?.isLive != false else { continue }
                let id = rawItem.record.windowID
                var item = rawItem
                if let waiting = desired[id], waiting.frame == item.frame {
                    item = item.strengthened(by: waiting)
                }
                landings[id, default: 0] += 1
                if !streaming.isEmpty { streaming[id] = nil }
                if latest[id]?.frame != item.frame {
                    retryCounts[id] = 0
                    if !verifyAttempts.isEmpty { verifyAttempts[id] = nil }
                    if !verifyAt.isEmpty { verifyAt[id] = nil }
                }
                latest[id] = item
                desired[id] = item
                if !pendingRetries.isEmpty, pendingRetries.removeValue(forKey: id) != nil {
                    removedRetry = true
                }
                enqueuedAny = true
            }
            if removedRetry {
                scheduleRetryWakeLocked()
            }
            let shouldSchedule = enqueuedAny && !drainScheduled
            if shouldSchedule { drainScheduled = true }
            stateLock.unlock()

            if shouldSchedule {
                lane.async { [weak self] in self?.drain() }
            }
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
            var item = item
            if let waiting = streaming[id], waiting.item.forceSize, !item.forceSize {
                // The frame that was to write the size again is superseded
                // before the lane wrote it; the newest frame carries it.
                item = Item(
                    ticket: item.ticket, lifetime: item.lifetime, record: item.record, frame: item.frame,
                    observed: item.observed,
                    verifiable: item.verifiable, anchoredRight: item.anchoredRight,
                    forceSize: true, positionFirst: item.positionFirst, sizeWritten: item.sizeWritten,
                    operation: item.operation
                )
            }
            streaming[id] = (item, landings[id, default: 0])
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
            var candidates: [(key: WindowId, item: Item)] = []
            candidates.reserveCapacity(streaming.count)
            for (id, entry) in streaming {
                if entry.landing == landings[id, default: 0] {
                    candidates.append((id, entry.item))
                }
            }
            streaming.removeAll(keepingCapacity: true)
            stateLock.unlock()
            // One pass over the queued frames: each frame's liveness was read twice, under a
            // lock, by the three filters. (Dec 18)
            var work: [(key: WindowId, item: Item)] = []
            work.reserveCapacity(candidates.count)
            var refused = 0
            for entry in candidates where entry.item.lifetime.isValid {
                if entry.item.isLive {
                    work.append(entry)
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
                if outcome.applied {
                    // The frame went to a window the engine forgot meanwhile: its number is
                    // the next window's, and the frame is no reference for it.
                    if item.lifetime.isValid { owner.recordLastWritten(id, item.frame) }
                } else {
                    owner.invalidate(id)
                }
            }
        }

        func forget(window id: WindowId) { forget(windows: [id]) }

        /// A glide takes the window over: a write still queued or awaiting its
        /// verification is dropped, since it would read a glide frame back, call
        /// it a mismatch and rewrite the old frame under the glide.
        func glide(id: WindowId) {
            stateLock.lock()
            guard desired[id] != nil || latest[id] != nil || pendingRetries[id] != nil
                || verifyAt[id] != nil || verifyAttempts[id] != nil || settling[id] != nil
            else {
                stateLock.unlock()
                return
            }
            desired[id] = nil
            latest[id] = nil
            retryCounts[id] = nil
            pendingRetries[id] = nil
            verifyAt[id] = nil
            verifyAttempts[id] = nil
            settling[id] = nil
            scheduleRetryWakeLocked()
            scheduleVerifyWakeLocked()
            stateLock.unlock()
            owner?.clearPending(id)
        }

        func forget(windows ids: Set<WindowId>) {
            stateLock.lock()
            for id in ids {
                desired[id] = nil
                latest[id] = nil
                streaming[id] = nil
                retryCounts[id] = nil
                pendingRetries[id] = nil
                verifyAt[id] = nil
                verifyAttempts[id] = nil
                settling[id] = nil
            }
            scheduleRetryWakeLocked()
            scheduleVerifyWakeLocked()
            stateLock.unlock()
            for id in ids { owner?.clearPending(id) }
        }

        func cancel() {
            stateLock.lock()
            stopped = true
            let ids = Set(desired.keys).union(pendingRetries.keys)
            desired.removeAll()
            streaming.removeAll()
            pendingRetries.removeAll()
            verifyAt.removeAll()
            verifyAttempts.removeAll()
            cancelWakesLocked()
            stateLock.unlock()
            for id in ids { owner?.clearPending(id) }
        }

        func stopAndFlush() {
            lane.sync { [self] in
                stateLock.lock()
                stopped = true
                cancelWakesLocked()
                verifyAt.removeAll()
                verifyAttempts.removeAll()
                streaming.removeAll()
                var pending = pendingRetries.mapValues(\.item)
                for (id, item) in desired { pending[id] = item }
                pendingRetries.removeAll()
                desired.removeAll()
                drainScheduled = false
                stateLock.unlock()

                // Every write before this one gave the default timeout back, so this one runs under it.
                for (id, item) in ordered(pending) {
                    guard item.isLive else { continue }
                    let previous = owner?.lastWrittenBox(id)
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
                    if ok { owner?.recordLastWritten(id, item.frame, ticket: item.ticket) }
                    owner?.clearPending(id, ticket: item.ticket)
                    owner?.report(
                        ok ? .succeeded(item.record) : .failed(item.record),
                        ticket: item.ticket
                    )
                }
            }
        }

        /// A write that a newer one superseded after the lane took it, before the lane wrote
        /// it, hands the newer one its forced size and its order when both write one frame:
        /// the strength of a write lasts until a write of that frame has happened. The lane is
        /// the only one that drains, so the newer write still waits in `desired`.
        private func handOver(_ id: WindowId, _ item: Item) {
            stateLock.lock()
            defer { stateLock.unlock() }
            guard var newer = desired[id], FrameApplier.boxesEqual(newer.frame, item.frame) else { return }
            newer = newer.strengthened(by: item)
            desired[id] = newer
        }

        private func drain() {
            stateLock.lock()
            let work = desired
            desired.removeAll(keepingCapacity: true)
            drainScheduled = false
            let isStopped = stopped
            stateLock.unlock()
            guard !isStopped else {
                for (id, item) in work { owner?.clearPending(id, ticket: item.ticket) }
                return
            }
            guard !work.isEmpty else { return }

            let orderedWork = work.count <= 1 ? Array(work) : ordered(work)
            let callCount = orderedWork.reduce(into: 0) { total, entry in
                total += expectedAXCallCount(entry.key, item: entry.value)
            }
            let callTimeout = InteractionLatencyPolicy.frameCallTimeout(
                callCount: callCount
            )
            let startedAt = CFAbsoluteTimeGetCurrent()
            let oldestEnqueuedAt = orderedWork.reduce(startedAt) { min($0, $1.value.enqueuedAt) }
            Trace.log("drain begin pid=\(lane.pid) windows=\(work.count) calls=\(callCount) wait=\(Trace.ms(oldestEnqueuedAt, startedAt))")
            for (id, item) in orderedWork {
                guard item.lifetime.isValid else { continue }
                guard item.isLive else {
                    Trace.log("transition op=\(item.operation?.id ?? 0) refused landing window=\(id): not live")
                    handOver(id, item)
                    owner?.clearPending(id, ticket: item.ticket)
                    continue
                }
                let previous = owner?.lastWrittenBox(id)
                if !item.forceSize,
                    let previous, FrameApplier.boxesEqual(previous, item.frame)
                {
                    if item.verifiable, owner?.lastWrittenWasStreamed(id) == true {
                        stateLock.lock()
                        settling[id] = nil
                        verifyAt[id] = clock.now() + InteractionLatencyPolicy.frameVerificationDelay
                        scheduleVerifyWakeLocked()
                        stateLock.unlock()
                    }
                    complete(id, item: item, result: nil)
                    continue
                }

                let writeStart = CFAbsoluteTimeGetCurrent()
                windowWriter.setCallTimeout(item.record, seconds: Double(callTimeout))
                let outcome = owner?.applyFrame(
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
                ) ?? ApplyOutcome(applied: false, sizeWritten: item.sizeWritten)
                windowWriter.setCallTimeout(item.record, seconds: FrameApplier.defaultCallTimeout)
                if outcome.applied {
                    Trace.Metrics.record(.frameWrites)
                    owner?.recordLastWritten(id, item.frame, ticket: item.lifetime)
                    if item.verifiable {
                        stateLock.lock()
                        settling[id] = nil
                        verifyAt[id] = clock.now() + InteractionLatencyPolicy.frameVerificationDelay
                        scheduleVerifyWakeLocked()
                        stateLock.unlock()
                    }
                    guard isLatest(id, item) else { continue }
                    Trace.log("write ok id=\(id) pid=\(lane.pid) owner=\(item.record.ownerName) \(Trace.ms(writeStart))")
                    complete(id, item: item, result: .succeeded(item.record))
                } else {
                    var retried = item
                    retried.sizeWritten = outcome.sizeWritten
                    scheduleRetryOrFail(id, item: retried, writeStartedAt: writeStart)
                }
            }
            Trace.log("drain end pid=\(lane.pid) total=\(Trace.ms(startedAt))")
        }

        private func expectedAXCallCount(_ id: WindowId, item: Item) -> Int {
            let reference = owner?.lastWrittenBox(id) ?? item.observed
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

        private func ordered(_ work: [WindowId: Item]) -> [(key: WindowId, value: Item)] {
            var hasRightwardMotion = false
            let horizontalRight = work.allSatisfy { id, item in
                let from = owner?.lastWrittenBox(id) ?? item.observed
                if item.frame.x > from.x { hasRightwardMotion = true }
                return item.frame.x >= from.x
                    && item.frame.y == from.y
                    && item.frame.width == from.width && item.frame.height == from.height
            }
            let movesRight = horizontalRight && hasRightwardMotion
            return work.sorted { left, right in
                if abs(left.value.frame.x - right.value.frame.x) > 0.5 {
                    return movesRight ? left.value.frame.x > right.value.frame.x
                        : left.value.frame.x < right.value.frame.x
                }
                if abs(left.value.frame.y - right.value.frame.y) > 0.5 {
                    return left.value.frame.y < right.value.frame.y
                }
                return left.key < right.key
            }
        }

        private func isLatest(_ id: WindowId, _ item: Item) -> Bool {
            stateLock.lock()
            defer { stateLock.unlock() }
            guard !stopped, let current = latest[id] else { return false }
            return current.ticket === item.ticket && item.isLive
        }

        private func complete(_ id: WindowId, item: Item, result: WriteResult?) {
            stateLock.lock()
            let current = latest[id]?.ticket === item.ticket && item.isLive
            if current { retryCounts[id] = 0 }
            let stillPending = desired[id] != nil || pendingRetries[id] != nil
            stateLock.unlock()
            guard current, !stillPending else { return }
            owner?.clearPending(id, ticket: item.ticket)
            if let result { owner?.report(result, ticket: item.ticket) }
        }

        private func scheduleRetryOrFail(
            _ id: WindowId,
            item: Item,
            writeStartedAt: CFAbsoluteTime
        ) {
            stateLock.lock()
            guard !stopped, latest[id]?.ticket === item.ticket, item.isLive else {
                stateLock.unlock()
                return
            }
            retryCounts[id, default: 0] += 1
            let count = retryCounts[id, default: 0]
            stateLock.unlock()

            guard let delay = InteractionLatencyPolicy.frameRetryDelay(count: count) else {
                Trace.log("write FAILED id=\(id) pid=\(lane.pid) \(Trace.ms(writeStartedAt))")
                stateLock.lock()
                let shouldInvalidate = !stopped && latest[id]?.ticket === item.ticket && item.isLive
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
            guard !stopped, latest[id]?.ticket === item.ticket, item.isLive else {
                stateLock.unlock()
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
            if let wake = verifyWake { clock.cancel(wake) }
            verifyWake = nil
            guard !stopped, let next = verifyAt.values.min()
            else { return }
            verifyWake = clock.schedule(lane, max(0, next - clock.now())) { [weak self] in
                self?.fireDueVerifications()
            }
        }

        func deferVerification(_ id: WindowId) {
            stateLock.lock()
            guard verifyAt[id] != nil || verifyAttempts[id] != nil else {
                stateLock.unlock()
                return
            }
            verifyAttempts[id] = nil
            verifyAt[id] = clock.now() + InteractionLatencyPolicy.frameVerificationDelay
            scheduleVerifyWakeLocked()
            stateLock.unlock()
        }

        func acceptVerification(_ id: WindowId) {
            stateLock.lock()
            verifyAt[id] = nil
            verifyAttempts[id] = nil
            settling[id] = nil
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
            if verifyAt.isEmpty && verifyAttempts.isEmpty { return [] }
            return Set(verifyAt.keys).union(verifyAttempts.keys)
        }

        private func fireDueVerifications() {
            let now = clock.now()
            stateLock.lock()
            verifyWake = nil
            var comparable: [WindowId: Item] = [:]
            for (id, deadline) in verifyAt where deadline <= now {
                verifyAt[id] = nil
                // A write whose transition ended, or whose window was forgotten, is verified by
                // the write that follows it; re-arming it here woke the lane 20 times a second
                // for as long as nothing did.
                guard let item = latest[id], item.isLive else {
                    verifyAttempts[id] = nil
                    settling[id] = nil
                    continue
                }
                guard desired[id] == nil, pendingRetries[id] == nil else {
                    verifyAt[id] = now + InteractionLatencyPolicy.frameVerificationDelay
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
            var verifiedIDs: [WindowId] = []
            stateLock.lock()
            for (id, item) in comparable {
                // A write another one superseded, or one whose frame cannot be read, is verified by
                // what follows it: its attempts end here, or outstanding would list it for good.
                guard item.isLive, latest[id]?.ticket === item.ticket, let frame = observed[id] else {
                    verifyAttempts[id] = nil
                    settling[id] = nil
                    continue
                }
                let target = item.frame
                if FrameApplier.verificationMatch(target, frame, positionOnly: item.record.isFixedSize) {
                    verifyAttempts[id] = nil
                    settling[id] = nil
                    verifiedIDs.append(id)
                } else {
                    let settlingSince = settling[id]?.since ?? now
                    if FrameApplier.frameMoving(frame, settling[id]?.frame ?? item.observed),
                        now - settlingSince < InteractionLatencyPolicy.frameSettleLimit
                    {
                        if settling[id] == nil {
                            Trace.log("verify settling id=\(id) pid=\(lane.pid)")
                        }
                        settling[id] = (frame: frame, since: settlingSince)
                        verifyAt[id] = now + InteractionLatencyPolicy.frameVerificationDelay
                        continue
                    }
                    settling[id] = nil
                    let attempts = (verifyAttempts[id] ?? 0) + 1
                    if attempts <= InteractionLatencyPolicy.frameVerificationRewrites + 1 {
                        verifyAttempts[id] = attempts
                        verifyAt[id] = clock.now() + InteractionLatencyPolicy.frameVerificationDelay
                        mismatches.append((id, item, frame))
                    } else {
                        // The last rewrite was written: the verification of this write is over.
                        verifyAttempts[id] = nil
                    }
                }
            }
            scheduleVerifyWakeLocked()
            stateLock.unlock()
            if !verifiedIDs.isEmpty {
                owner?.verified(verifiedIDs)
            }
            for (id, item, frame) in mismatches {
                let target = item.frame
                Trace.log("verify mismatch id=\(id) pid=\(lane.pid) target=(\(target.x),\(target.y),\(target.width)x\(target.height)) observed=(\(frame.x),\(frame.y),\(frame.width)x\(frame.height))")
                owner?.reportMismatch(id, target: target, observed: frame, ticket: item.ticket)
            }
        }

        private func fireDueRetries() {
            let now = clock.now()
            stateLock.lock()
            retryWake = nil
            let due = pendingRetries.filter { $0.value.deadline <= now }
            for (id, pending) in due {
                pendingRetries[id] = nil
                if !stopped, latest[id]?.ticket === pending.item.ticket, pending.item.isLive {
                    desired[id] = pending.item
                }
            }
            scheduleRetryWakeLocked()
            let shouldDrain = !desired.isEmpty && !drainScheduled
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
    private var pendingFrames: Set<WindowId> = []
    private var windowPids: [WindowId: pid_t] = [:]
    private var writeTickets: [WindowId: WriteTicket] = [:]
    private var writeLifetimes: [WindowId: WriteTicket] = [:]
    private var lastWritten: [WindowId: Box] = [:]
    private var lastWrittenAt: [WindowId: CFAbsoluteTime] = [:]
    private var lastWrittenByStream: Set<WindowId> = []
    package struct AcceptedConstraint {
        let target: Box
        let shown: Box?
    }

    private var constraints: [WindowId: AcceptedConstraint] = [:]

    /// Where a write, its timeout, a read-back and the application's lane come from.
    package let windowWriter: any WindowWriter

    /// A lane reports a write's result while the engine says where the report goes, so the closure
    /// is read and swapped under one lock.
    private let resultLock = UnfairLock()
    private var resultSink: (([WindowRecord], [WindowRecord]) -> Void)?

    private func withResultSink<T>(_ access: (inout (([WindowRecord], [WindowRecord]) -> Void)?) -> T) -> T {
        resultLock.lock()
        defer { resultLock.unlock() }
        return access(&resultSink)
    }

    package var onFrameMismatch: ((WindowId, Box, Box) -> Void)?

    private var pendingEchoes: [WindowId: CFAbsoluteTime] = [:]
    private let echoLock = UnfairLock()
    private let echoDuration: Double = 0.35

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
        echoLock.lock()
        pendingEchoes[id] = CFAbsoluteTimeGetCurrent() + echoDuration
        echoLock.unlock()
    }

    func consumeEcho(_ id: WindowId) -> Bool {
        echoLock.lock()
        defer { echoLock.unlock() }
        guard let deadline = pendingEchoes[id] else { return false }
        if CFAbsoluteTimeGetCurrent() > deadline {
            pendingEchoes[id] = nil
            return false
        }
        return true
    }

    func sweepExpired() {
        echoLock.lock()
        guard !pendingEchoes.isEmpty else {
            echoLock.unlock()
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        var expired: [WindowId] = []
        for (id, deadline) in pendingEchoes where deadline <= now {
            expired.append(id)
        }
        for id in expired { pendingEchoes[id] = nil }
        echoLock.unlock()
    }

    func invalidate(_ id: WindowId) {
        cacheLock.lock()
        lastWritten[id] = nil
        lastWrittenAt[id] = nil
        lastWrittenByStream.remove(id)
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

        cacheLock.lock()
        windowPids[record.windowID] = record.pid
        if !constraints.isEmpty, let constraint = constraints[record.windowID] {
            if FrameApplier.verificationMatch(constraint.target, frame) {
                cacheLock.unlock()
                return
            }
            constraints[record.windowID] = nil
        }
        let ticket = WriteTicket(lock: ticketLock)
        writeTickets[record.windowID]?.cancel()
        writeTickets[record.windowID] = ticket
        pendingFrames.insert(record.windowID)
        let lifetime: WriteTicket
        if let existing = writeLifetimes[record.windowID] {
            lifetime = existing
        } else {
            lifetime = WriteTicket(lock: ticketLock)
            writeLifetimes[record.windowID] = lifetime
        }
        cacheLock.unlock()
        registerEcho(record.windowID)
        writer.enqueue(
            Item(ticket: ticket, lifetime: lifetime, record: record, frame: frame, observed: record.frame, verifiable: verifiable, anchoredRight: anchoredRight, forceSize: forceSize, positionFirst: positionFirst, sizeWritten: false, operation: operation),
            isFresh: true
        )
    }

    struct BatchWrite {
        let record: WindowRecord
        let frame: Box
        let verifiable: Bool
        let anchoredRight: Bool
        let forceSize: Bool
        let positionFirst: Bool
    }

    func enqueueBatch(_ writes: [BatchWrite]) {
        guard !writes.isEmpty else { return }
        if writes.count == 1 {
            let w = writes[0]
            enqueue(
                w.record, frame: w.frame, verifiable: w.verifiable,
                anchoredRight: w.anchoredRight, forceSize: w.forceSize, positionFirst: w.positionFirst
            )
            return
        }

        // 1. Resolve ApplicationWriter per write under a single lanesLock acquisition.
        var resolvedWriters: [ApplicationWriter] = []
        resolvedWriters.reserveCapacity(writes.count)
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
        for w in writes {
            let pid = w.record.pid
            if pid == lastPid {
                resolvedWriters.append(lastWriter)
            } else {
                singlePid = false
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

        // 2. Issue tickets and update caches under a single cacheLock acquisition.
        var items: [Item] = []
        var itemWriters: [ApplicationWriter] = []
        items.reserveCapacity(writes.count)
        if !singlePid { itemWriters.reserveCapacity(writes.count) }
        cacheLock.lock()
        let hasConstraints = !constraints.isEmpty
        for i in 0..<writes.count {
            let w = writes[i]
            let id = w.record.windowID
            windowPids[id] = w.record.pid
            if hasConstraints, let constraint = constraints[id] {
                if FrameApplier.verificationMatch(constraint.target, w.frame) {
                    continue
                }
                constraints[id] = nil
            }
            let ticket = WriteTicket(lock: ticketLock)
            writeTickets[id]?.cancel()
            writeTickets[id] = ticket
            pendingFrames.insert(id)
            let lifetime: WriteTicket
            if let existing = writeLifetimes[id] {
                lifetime = existing
            } else {
                lifetime = WriteTicket(lock: ticketLock)
                writeLifetimes[id] = lifetime
            }
            items.append(
                Item(
                    ticket: ticket, lifetime: lifetime, record: w.record, frame: w.frame,
                    observed: w.record.frame, verifiable: w.verifiable,
                    anchoredRight: w.anchoredRight, forceSize: w.forceSize,
                    positionFirst: w.positionFirst, sizeWritten: false, operation: nil
                )
            )
            if !singlePid { itemWriters.append(resolvedWriters[i]) }
        }
        cacheLock.unlock()
        guard !items.isEmpty else { return }

        // 3. Register echoes under a single echoLock and single timestamp read.
        let echoDeadline = CFAbsoluteTimeGetCurrent() + echoDuration
        echoLock.lock()
        for item in items {
            pendingEchoes[item.record.windowID] = echoDeadline
        }
        echoLock.unlock()

        // 4. Hand off to ApplicationWriter(s).
        if singlePid {
            lastWriter.enqueueBatch(items)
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
                pair.0.enqueueBatch(pair.1)
            }
        }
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

        cacheLock.lock()
        windowPids[record.windowID] = record.pid
        let lifetime: WriteTicket
        if let existing = writeLifetimes[record.windowID] {
            lifetime = existing
        } else {
            lifetime = WriteTicket(lock: ticketLock)
            writeLifetimes[record.windowID] = lifetime
        }
        cacheLock.unlock()
        registerEcho(record.windowID)
        writer.glide(id: record.windowID)
        writer.stream(
            Item(ticket: lifetime, lifetime: lifetime, record: record, frame: frame, observed: record.frame, verifiable: false, anchoredRight: anchoredRight, forceSize: forceSize, positionFirst: false, sizeWritten: false, operation: operation)
        )
    }

    package func cancelPending(windowIDs: Set<WindowId>) {
        var byPID: [pid_t: Set<WindowId>] = [:]
        cacheLock.lock()
        for id in windowIDs {
            writeTickets.removeValue(forKey: id)?.cancel()
            writeLifetimes.removeValue(forKey: id)?.cancel()
            if let pid = windowPids[id] { byPID[pid, default: []].insert(id) }
            if pendingFrames.contains(id) {
                lastWritten[id] = nil
                lastWrittenAt[id] = nil
                lastWrittenByStream.remove(id)
            }
            pendingFrames.remove(id)
        }
        cacheLock.unlock()
        lanesLock.lock()
        let affected = byPID.compactMap { pid, ids in writers[pid].map { ($0, ids) } }
        lanesLock.unlock()
        for (writer, ids) in affected { writer.forget(windows: ids) }
    }

    package func forget(window id: WindowId) {
        cacheLock.lock()
        writeTickets.removeValue(forKey: id)?.cancel()
        writeLifetimes.removeValue(forKey: id)?.cancel()
        let pid = windowPids.removeValue(forKey: id)
        pendingFrames.remove(id)
        lastWritten[id] = nil
        lastWrittenAt[id] = nil
        lastWrittenByStream.remove(id)
        constraints[id] = nil
        cacheLock.unlock()

        if let pid {
            lanesLock.lock()
            let writer = writers[pid]
            lanesLock.unlock()
            writer?.forget(window: id)
        }
        echoLock.lock()
        pendingEchoes[id] = nil
        echoLock.unlock()
    }

    package func forget(pid: pid_t) {
        lanesLock.lock()
        let writer = writers.removeValue(forKey: pid)
        lanesLock.unlock()
        writer?.cancel()

        cacheLock.lock()
        let ids = windowPids.compactMap { $0.value == pid ? $0.key : nil }
        for id in ids {
            writeTickets.removeValue(forKey: id)?.cancel()
            writeLifetimes.removeValue(forKey: id)?.cancel()
            windowPids[id] = nil
            pendingFrames.remove(id)
            lastWritten[id] = nil
            lastWrittenAt[id] = nil
            lastWrittenByStream.remove(id)
            constraints[id] = nil
        }
        cacheLock.unlock()
        echoLock.lock()
        for id in ids { pendingEchoes[id] = nil }
        echoLock.unlock()
    }

    private func clearPending(_ id: WindowId, ticket: WriteTicket? = nil) {
        cacheLock.lock()
        if ticket == nil || writeTickets[id] === ticket { pendingFrames.remove(id) }
        cacheLock.unlock()
    }

    private func lastWrittenBox(_ id: WindowId) -> Box? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return lastWritten[id]
    }

    /// Whether the cached frame is a glide's, written without a read-back: a landing on it
    /// is verified, while a landing on a frame the applier verified already is not.
    private func lastWrittenWasStreamed(_ id: WindowId) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return lastWrittenByStream.contains(id)
    }

    /// A read-back confirmed the windows at their cached frames: a landing on them needs no new one.
    private func verified(_ ids: [WindowId]) {
        cacheLock.lock()
        for id in ids { lastWrittenByStream.remove(id) }
        cacheLock.unlock()
    }

    private func recordLastWritten(_ id: WindowId, _ box: Box, ticket: WriteTicket) {
        cacheLock.lock()
        guard ticket.isValid else { cacheLock.unlock(); return }
        lastWritten[id] = box
        lastWrittenAt[id] = CFAbsoluteTimeGetCurrent()
        lastWrittenByStream.remove(id)
        cacheLock.unlock()
    }

    private func recordLastWritten(_ id: WindowId, _ box: Box) {
        cacheLock.lock()
        lastWritten[id] = box
        lastWrittenAt[id] = CFAbsoluteTimeGetCurrent()
        lastWrittenByStream.insert(id)
        cacheLock.unlock()
    }

    private func report(_ result: WriteResult, ticket: WriteTicket) {
        guard let report = onWriteResults else { return }
        DispatchQueue.main.async {
            guard ticket.isValid else { return }
            switch result {
            case .succeeded(let record): report([record], [])
            case .failed(let record): report([], [record])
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
        guard let constraint = constraints[id] else { return false }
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
        constraints[id] = AcceptedConstraint(target: target, shown: shown)
        cacheLock.unlock()
        writer(for: id)?.acceptVerification(id)
    }

    private func writer(for id: WindowId) -> ApplicationWriter? {
        cacheLock.lock()
        let pid = windowPids[id]
        cacheLock.unlock()
        guard let pid else { return nil }
        lanesLock.lock()
        defer { lanesLock.unlock() }
        return writers[pid]
    }

    private func reportMismatch(_ id: WindowId, target: Box, observed: Box, ticket: WriteTicket) {
        DispatchQueue.main.async { [weak self] in
            guard ticket.isValid else { return }
            self?.onFrameMismatch?(id, target, observed)
        }
    }

    package var hasPendingWork: Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return !pendingFrames.isEmpty
    }

    package func unsettledWrites() -> (queued: Set<WindowId>, verifying: Set<WindowId>) {
        cacheLock.lock()
        let queued = pendingFrames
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
        return constraints
    }

    /// `now` is the engine's clock: the lane stamps a write with the system's time, and a suite
    /// moves the engine's clock past the 150 ms instead of waiting it out.
    func classifyOwnWriteInFlight(_ id: WindowId, observed: Box? = nil, now: CFAbsoluteTime) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return Self.ownWriteInFlight(
            pending: pendingFrames.contains(id),
            lastWritten: lastWritten[id],
            writtenAt: lastWrittenAt[id],
            observed: observed,
            now: now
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

import CoreGraphics
import Foundation
import WmCore

/// A window the listing showed that no application resolved yet, and why.
package struct RememberedSurface {
    package init(
        pid: pid_t,
        cause: Cause,
        since: CFAbsoluteTime,
        nextAskAt: CFAbsoluteTime = 0,
        reaskInterval: CFTimeInterval = RememberedSurface.reaskEvery
    ) {
        self.pid = pid
        self.cause = cause
        self.since = since
        self.nextAskAt = nextAskAt
        self.reaskInterval = reaskInterval
    }
    package enum Cause: Equatable {
        case awaitingAX
        case unmanagedProcess
        case nonWindowRole(String)
        case unclassifiableSubrole(String)
    }

    package let pid: pid_t
    package let cause: Cause
    package let since: CFAbsoluteTime
    package let nextAskAt: CFAbsoluteTime
    package let reaskInterval: CFTimeInterval

    package static let giveUpAfter: CFTimeInterval = 5
    package static let reaskEvery: CFTimeInterval = 30
    package static let maxReaskInterval: CFTimeInterval = 300

    package func isBlocked(at now: CFAbsoluteTime) -> Bool {
        guard cause == .awaitingAX else { return true }
        let age = now - since
        guard age >= Self.giveUpAfter else { return false }
        return now < max(since + Self.reaskEvery, nextAskAt)
    }

    package func renewed(at now: CFAbsoluteTime, for cause: Cause) -> RememberedSurface {
        guard self.cause == .awaitingAX else {
            return RememberedSurface(pid: pid, cause: cause, since: now)
        }
        if cause != .awaitingAX {
            return RememberedSurface(pid: pid, cause: cause, since: since)
        }
        guard now - since >= Self.giveUpAfter else {
            return self
        }
        // Past the initial grace window, each failed re-probe backs off exponentially (30 s ->
        // 60 s -> 120 s -> 240 s -> 300 s) with a per-pid stagger so dozens of non-AX helper
        // processes do not wake in lockstep on the same scan tick.
        let nextInterval = min(max(reaskInterval, Self.reaskEvery) * 2, Self.maxReaskInterval)
        let stagger = CFTimeInterval(abs(Int(pid)) % 17)
        return RememberedSurface(
            pid: pid,
            cause: .awaitingAX,
            since: since,
            nextAskAt: now + nextInterval + stagger,
            reaskInterval: nextInterval
        )
    }
}

package struct SurfaceDelta {
    package var added: [pid_t: [CGWindowSnapshot]] = [:]
    package var evicted: [WindowId] = []
}

/// The half of a scan that the listing answers alone: what the window server says before any
/// application is asked. Pure; the platform's scan calls `listing` and then asks the applications.
package enum WindowScan {
    /// Where scans and launch probes run, one at a time.
    package static let scanQueue = DispatchQueue(label: "wm.catalog-scan", qos: .utility)


    /// A listing read: the scan so far, and what is left for the applications to answer.
    package struct Listing {
        /// The scan so far: no window discovered yet.
        package var scan: CatalogScan
        /// The windows the listing showed that the ledger does not hold, by owner.
        package var added: [pid_t: [CGWindowSnapshot]]
        /// Each listed window's window-server layer.
        package var layers: [WindowId: Int]
        /// The remembered surfaces the listing no longer shows.
        package var evicted: [WindowId]
    }

    private static let ownPID: pid_t = getpid()

    /// What the window server says before any application is asked: frames read back, windows off
    /// screen, and the windows that are new. A surface remembered for an application is left out
    /// until it gives up.
    package static func listing(
        _ snapshots: [CGWindowSnapshot],
        known: Set<WindowId>,
        frames: [WindowId: Box],
        remembered: [WindowId: RememberedSurface],
        observedAt: CFAbsoluteTime
    ) -> Listing {
        let ownPID = Self.ownPID
        var layers: [WindowId: Int] = [:]
        var offScreen: Set<WindowId> = []
        var ownerPIDs: [WindowId: pid_t] = [:]
        var listed: Set<WindowId> = []
        var seen: Set<WindowId> = []
        var frameUpdates: [WindowId: Box] = [:]
        var added: [pid_t: [CGWindowSnapshot]] = [:]
        layers.reserveCapacity(snapshots.count)
        ownerPIDs.reserveCapacity(snapshots.count)
        listed.reserveCapacity(snapshots.count)
        offScreen.reserveCapacity(snapshots.count / 2)
        seen.reserveCapacity(known.count)
        let hasKnown = !known.isEmpty
        let hasRemembered = !remembered.isEmpty

        for snapshot in snapshots {
            let id = snapshot.id
            layers[id] = snapshot.layer
            ownerPIDs[id] = snapshot.pid
            listed.insert(id)
            if !snapshot.onScreen {
                offScreen.insert(id)
            }
            guard snapshot.layer == 0,
                snapshot.pid != ownPID,
                snapshot.pid > 0
            else { continue }
            if hasKnown && known.contains(id) {
                if let frame = snapshot.bounds, frame != frames[id] {
                    frameUpdates[id] = frame
                }
                seen.insert(id)
            } else {
                if hasRemembered, let r = remembered[id], r.pid == snapshot.pid, r.isBlocked(at: observedAt) {
                    continue
                }
                added[snapshot.pid, default: []].append(snapshot)
            }
        }

        var evicted: [WindowId] = []
        if hasRemembered {
            for id in remembered.keys where !listed.contains(id) {
                evicted.append(id)
            }
        }
        var scan = CatalogScan(knownAtScanStart: known, observedAt: observedAt)
        scan.seen = seen
        scan.frameUpdates = frameUpdates
        scan.offScreen = offScreen
        scan.listed = listed
        scan.ownerPIDs = ownerPIDs
        return Listing(scan: scan, added: added, layers: layers, evicted: evicted)
    }

    package static func surfaceDelta(
        byPID: [pid_t: [CGWindowSnapshot]],
        listed: Set<WindowId>,
        known: Set<WindowId>,
        remembered: [WindowId: RememberedSurface],
        now: CFAbsoluteTime
    ) -> SurfaceDelta {
        var delta = SurfaceDelta()
        let hasRemembered = !remembered.isEmpty
        if hasRemembered {
            for id in remembered.keys where !listed.contains(id) {
                delta.evicted.append(id)
            }
        }
        let hasKnown = !known.isEmpty
        for (pid, entries) in byPID {
            for entry in entries {
                if hasKnown && known.contains(entry.id) { continue }
                if hasRemembered, let r = remembered[entry.id], r.pid == pid, r.isBlocked(at: now) { continue }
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
        // Two of the three tables take every listed window; growing them by rehash was a third of the intake.
        byPID.reserveCapacity(min(snapshots.count, 32))
        layers.reserveCapacity(snapshots.count)
        ownerPIDs.reserveCapacity(snapshots.count)
        offScreen.reserveCapacity(snapshots.count / 2)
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

    /// Adds to the scan's accumulators what one application's listing says about its known
    /// windows; the listing asks with the accumulators themselves, not a copy per application.
    /// (Dec 18)
    package static func knownFrameUpdates(
        _ entries: [CGWindowSnapshot],
        known: Set<WindowId>,
        frameSnapshot: [WindowId: Box],
        into updates: inout [WindowId: Box],
        seen: inout Set<WindowId>
    ) {
        guard !known.isEmpty else { return }
        for entry in entries where known.contains(entry.id) {
            if let frame = entry.bounds, frame != frameSnapshot[entry.id] {
                updates[entry.id] = frame
            }
            seen.insert(entry.id)
        }
    }
}

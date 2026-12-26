import CoreGraphics
import Foundation
import WmCore

/// A window the listing showed that no application resolved yet, and why.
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

    package let pid: pid_t
    package let cause: Cause
    package let since: CFAbsoluteTime

    package static let giveUpAfter: CFTimeInterval = 5
    package static let reaskEvery: CFTimeInterval = 30

    package func isBlocked(at now: CFAbsoluteTime) -> Bool {
        guard cause == .awaitingAX else { return true }
        let age = now - since
        return age >= Self.giveUpAfter
            && age.truncatingRemainder(dividingBy: Self.reaskEvery) >= Self.giveUpAfter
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
        let intake = layoutSurfaceIntake(snapshots, ownPID: getpid())
        var seen: Set<WindowId> = []
        var frameUpdates: [WindowId: Box] = [:]
        seen.reserveCapacity(known.count)
        for (_, entries) in intake.byPID {
            knownFrameUpdates(entries, known: known, frameSnapshot: frames, into: &frameUpdates, seen: &seen)
        }
        let listed = Set(intake.ownerPIDs.keys)
        let delta = surfaceDelta(
            byPID: intake.byPID, listed: listed, known: known, remembered: remembered, now: observedAt)
        var scan = CatalogScan(knownAtScanStart: known, observedAt: observedAt)
        scan.seen = seen
        scan.frameUpdates = frameUpdates
        scan.offScreen = intake.offScreen
        scan.listed = listed
        scan.ownerPIDs = intake.ownerPIDs
        return Listing(scan: scan, added: delta.added, layers: intake.layers, evicted: delta.evicted)
    }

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
                if known.contains(entry.id) { continue }
                if let r = remembered[entry.id], r.pid == pid, r.isBlocked(at: now) { continue }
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
        for entry in entries where known.contains(entry.id) {
            if let frame = entry.bounds, frame != frameSnapshot[entry.id] {
                updates[entry.id] = frame
            }
            seen.insert(entry.id)
        }
    }
}

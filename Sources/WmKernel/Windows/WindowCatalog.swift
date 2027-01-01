import Foundation
import WmCore

/// The ledger of windows: what the machine showed, held by window id. It asks the platform for every
/// scan and decides what a scan means; it reads nothing of the machine itself. Every scan counts once,
/// however fast two follow each other: a scan is an observation, not a clock tick.
public final class WindowCatalog {
    public private(set) var records: [WindowId: WindowRecord] = [:] {
        didSet { cachedIDs = nil }
    }
    package let fastRecords = FlatWindowMap<WindowRecord>()
    private var cachedIDs: Set<WindowId>?
    private var constrainedCount = 0
    func hasSizeConstraints(in columns: [[WindowId]]) -> Bool {
        guard constrainedCount > 0 else { return false }
        return columns.contains { column in
            column.contains { records[$0]?.minimumSize != nil }
        }
    }
    private let recordsLock = UnfairLock()

    func record(for id: WindowId) -> WindowRecord? {
        recordsLock.lock()
        defer { recordsLock.unlock() }
        return records[id]
    }

    package private(set) var floatingOwners: [WindowId: Set<String>] = [:]

    private let platform: any PlatformPort

    var rules: [WindowRule]
    private(set) var ignored: [WindowId: pid_t] = [:]

    package init(platform: any PlatformPort, rules: [WindowRule] = []) {
        self.rules = rules
        self.platform = platform
    }

    public var floatingWindowIDs: Set<WindowId> {
        floatingOwners.isEmpty ? [] : Set(floatingOwners.keys)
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

    package private(set) var windowServerIDs: Set<WindowId>?
    private(set) var discoveredIDs: Set<WindowId> = []
    private(set) var recycledIDs: Set<WindowId> = []
    private(set) var removedIDs: Set<WindowId> = []
    private(set) var lastScanFailed = false
    private(set) var verdictStreak = 0
    private(set) var lastScanVerdict = PresencePolicy.Verdict(allowsRemoval: true, streak: 0)

    private var changedDuringScan: Set<WindowId>?

    public func refresh() {
        _ = beginScan()
        changedDuringScan = nil
        let ledger = snapshot()
        let scan = WindowScan.scanQueue.sync { platform.scanWindows(known: ledger.known, frames: ledger.frames, floating: ledger.floating) }
        apply(scan)
    }

    public func refreshAsync(completion: @escaping (Bool) -> Void) {
        let generation = beginScan()
        changedDuringScan = []
        let ledger = snapshot()
        Trace.log("catalog scan")
        WindowScan.scanQueue.async { [weak self] in
            guard let self else { return }
            // A scan that waited behind another was superseded meanwhile: its window-list copy
            // and probes were the whole of a scan, spent on a result dropped at the end. (Dec 18)
            guard self.scanIsCurrent(generation) else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            let scan = self.platform.scanWindows(
                known: ledger.known, frames: ledger.frames, floating: ledger.floating)
            DispatchQueue.main.async {
                guard self.scanIsCurrent(generation) else { completion(false); return }
                var current = scan
                if let changed = self.changedDuringScan, !changed.isEmpty {
                    for id in changed {
                        current.knownAtScanStart.remove(id)
                        current.seen.remove(id)
                        current.offScreen.remove(id)
                        current.frameUpdates[id] = nil
                        current.ownerPIDs[id] = nil
                        if self.records[id] == nil {
                            current.listed?.remove(id)
                        } else {
                            current.listed?.insert(id)
                        }
                    }
                }
                self.changedDuringScan = nil
                self.apply(current)
                completion(true)
            }
        }
    }

    /// What the ledger holds as a scan begins, read on the caller's thread.
    private struct Ledger {
        let known: Set<WindowId>
        let frames: [WindowId: Box]
        let floating: Set<WindowId>
    }

    private func snapshot() -> Ledger {
        let known = cachedIDs ?? Set(records.keys)
        cachedIDs = known
        return Ledger(known: ignored.isEmpty ? known : known.union(ignored.keys), frames: records.mapValues { $0.frame }, floating: floatingWindowIDs)
    }

    /// Written on the main thread, read on the scan queue as a queued scan is about to run.
    private let generationLock = UnfairLock()
    private var scanGeneration = 0

    private func beginScan() -> Int {
        generationLock.lock()
        scanGeneration &+= 1
        let generation = scanGeneration
        generationLock.unlock()
        return generation
    }

    private func scanIsCurrent(_ generation: Int) -> Bool {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generation == scanGeneration
    }

    package private(set) var lastScanReportedChange = true
    /// Monotonically incremented whenever a window is added to or removed from `records`.
    package private(set) var membershipVersion: UInt64 = 0

    private func apply(_ scan: CatalogScan) {
        if let listed = scan.listed {
            if scan.seen.isEmpty || scan.seen.allSatisfy({ listed.contains($0) }) {
                windowServerIDs = listed
            } else {
                windowServerIDs = listed.union(scan.seen)
            }
        } else {
            windowServerIDs = nil
        }
        if let listed = scan.listed, !ignored.isEmpty {
            ignored = ignored.filter { id, pid in
                listed.contains(id) && (scan.ownerPIDs[id] ?? pid) == pid
            }
        }
        lastScanFailed = scan.listed == nil
        discoveredIDs.removeAll(keepingCapacity: true)
        recycledIDs.removeAll(keepingCapacity: true)
        removedIDs.removeAll(keepingCapacity: true)
        var missing: [WindowId] = []
        var managedCount = 0
        let hasOwnerPIDs = scan.listed != nil && !scan.ownerPIDs.isEmpty
        let hasSeen = !scan.seen.isEmpty
        for id in scan.knownAtScanStart {
            guard let record = fastRecords[id] else { continue }
            managedCount += 1
            if !hasSeen || !scan.seen.contains(id) { missing.append(id) }
            if hasOwnerPIDs, let listedOwner = scan.ownerPIDs[id], listedOwner > 0,
                record.pid > 0, listedOwner != record.pid, record.createdAt < scan.observedAt
            {
                recycledIDs.insert(id)
            }
        }
        // A record this scan discovered is stored before the scan's findings are applied, so
        // that a window the listing reports off-screen (minimized, or on a Space that is not
        // shown) is stored off-screen and is left for the Space that shows it to adopt.
        if scan.listed != nil, !scan.discovered.isEmpty {
            recordsLock.lock()
            for record in scan.discovered
            where scan.seen.contains(record.windowID) && records[record.windowID] == nil {
                guard let record = admitted(record) else { continue }
                records[record.windowID] = record
                fastRecords[record.windowID] = record
                discoveredIDs.insert(record.windowID)
                if record.minimumSize != nil { constrainedCount += 1 }
                membershipVersion &+= 1
            }
            recordsLock.unlock()
        }
        var restoredAny = false
        var minimizedAny = false
        var frameChanged = false
        for (id, frame) in scan.frameUpdates {
            guard let record = fastRecords[id], scan.observedAt >= record.frameObservedAt else { continue }
            if record.frame != frame {
                record.frame = frame
                frameChanged = true
            }
            record.frameObservedAt = scan.observedAt
        }
        let hasOffScreen = !scan.offScreen.isEmpty
        if hasOffScreen || !scan.seen.isEmpty {
            fastRecords.forEach { id, record in
                if hasOffScreen && scan.offScreen.contains(id) {
                    if !record.offScreen {
                        record.offScreen = true
                        minimizedAny = true
                        Trace.log("window minimized id=\(id) owner=\(record.ownerName)")
                    }
                } else if record.offScreen && scan.seen.contains(id) {
                    record.offScreen = false
                    restoredAny = true
                    Trace.log("window restored id=\(id) owner=\(record.ownerName)")
                }
            }
        }
        let sessionBlind = !missing.isEmpty && platform.sessionIsBlind
        lastScanReportedChange = frameChanged
            || !discoveredIDs.isEmpty
            || restoredAny || minimizedAny
            || !recycledIDs.isEmpty
            || (scan.listed != nil && !missing.isEmpty && !sessionBlind)
        guard scan.listed != nil else {
            lastScanVerdict = PresencePolicy.Verdict(
                allowsRemoval: false, streak: verdictStreak)
            return
        }
        let verdict = PresencePolicy.verdict(
            missing: missing.count,
            total: managedCount,
            sessionUnavailable: sessionBlind,
            streak: verdictStreak
        )
        verdictStreak = verdict.streak
        lastScanVerdict = verdict
        guard verdict.allowsRemoval else { return }
        var toRemove: [WindowId] = []
        for id in missing {
            guard platform.windowServerInfo(id, caller: #function) == nil else { continue }
            toRemove.append(id)
        }
        if !toRemove.isEmpty {
            recordsLock.lock()
            for id in toRemove {
                if let removed = records.removeValue(forKey: id) {
                    fastRecords.removeValue(forKey: id)
                    if removed.minimumSize != nil { constrainedCount -= 1 }
                    membershipVersion &+= 1
                }
            }
            recordsLock.unlock()
            removedIDs.formUnion(toRemove)
        }
    }

    private func admitted(_ record: WindowRecord) -> WindowRecord? {
        let id = record.windowID
        guard ignored[id] != record.pid else { return nil }
        ignored[id] = nil
        guard !rules.isEmpty, floatingOwners[id] == nil,
            let rule = rules.first(where: { $0.matches(record) }) else { return record }
        if rule.classification == .unmanaged {
            ignored[id] = record.pid
            return nil
        }
        return record.classified(as: rule.classification)
    }

    public func register(_ record: WindowRecord) {
        recordsLock.lock()
        defer { recordsLock.unlock() }
        guard records[record.windowID] == nil, let record = admitted(record) else { return }
        records[record.windowID] = record
        fastRecords[record.windowID] = record
        changedDuringScan?.insert(record.windowID)
        if record.minimumSize != nil { constrainedCount += 1 }
        membershipVersion &+= 1
    }

    public func forget(_ id: WindowId) {
        recordsLock.lock()
        changedDuringScan?.insert(id)
        ignored[id] = nil
        discoveredIDs.remove(id)
        if let removed = records.removeValue(forKey: id) {
            fastRecords.removeValue(forKey: id)
            if removed.minimumSize != nil { constrainedCount -= 1 }
            membershipVersion &+= 1
        }
        recordsLock.unlock()
    }

    func isRecycled(_ id: WindowId) -> Bool {
        recycledIDs.contains(id)
    }
}

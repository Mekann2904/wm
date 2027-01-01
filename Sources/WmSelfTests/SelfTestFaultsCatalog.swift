import AppKit
import ApplicationServices
import Foundation
import WmCore
import WmDarwin
import WmKernel

final class CatalogWorld {
    var monitors: [MonitorInfo]
    let basePID: Int
    let spaceID = 7
    var live: Set<WindowId>
    var dead: Set<WindowId> = []
    var listing: Set<WindowId>?
    var onList: (() -> Void)?

    var monitor: MonitorInfo { monitors[0] }

    init(monitors: [MonitorInfo], live: Set<WindowId>, basePID: Int) {
        self.monitors = monitors
        self.live = live
        self.basePID = basePID
        listing = live
    }

    convenience init(monitor: MonitorInfo, live: Set<WindowId>, basePID: Int) {
        self.init(monitors: [monitor], live: live, basePID: basePID)
    }

    func pid(for id: WindowId) -> pid_t {
        pid_t(basePID + Int(id % 512))
    }

    func frame(for id: WindowId) -> Box {
        let monitor = monitors[Int(id % UInt64(monitors.count))]
        return Box(
            x: monitor.frame.x + 100 + Double(id % 3) * 20, y: 100,
            width: 400, height: 400)
    }

    func draft(_ id: WindowId) -> NewWindowDraft {
        return NewWindowDraft(
            windowID: id, pid: pid(for: id),
            ownerName: "Catalog fixture", title: "title \(id)", classification: .tiled,
            frame: frame(for: id))
    }

    func snapshot(for id: WindowId) -> CGWindowSnapshot? {
        guard !dead.contains(id) else { return nil }
        return CGWindowSnapshot(
            id: id, pid: pid(for: id), layer: 0, ownerName: "Catalog fixture",
            bounds: frame(for: id), onScreen: true)
    }

    func windowList(known: Set<WindowId>) -> [CGWindowSnapshot]? {
        defer { onList = nil }
        onList?()
        guard let listing else { return nil }
        return listing.sorted().compactMap { snapshot(for: $0) }
    }

    func probe(_ id: WindowId) -> CGWindowSnapshot? {
        guard live.contains(id) else { return nil }
        return snapshot(for: id)
    }

    func frames(_ ids: Set<WindowId>) -> [WindowId: Box] {
        var result: [WindowId: Box] = [:]
        for id in ids {
            if let frame = snapshot(for: id)?.bounds { result[id] = frame }
        }
        return result
    }

    func spaceSnapshot() -> SpaceSight.Snapshot {
        SpaceSight.Snapshot(
            displays: Dictionary(
                uniqueKeysWithValues: monitors.map {
                    ($0.id, SpaceSight.DisplaySpace(id: spaceID, isUserSpace: true))
                }),
            focusedSpace: spaceID, separateSpaces: false)
    }

    func kill(_ ids: Set<WindowId>) {
        live.subtract(ids)
        dead.formUnion(ids)
    }
}

extension SelfTest {
    static func catalogEngine(_ world: CatalogWorld) -> Engine {
        var config = Config()
        config.animationDurationMs = 0
        let engine = Self.engineFixture(
            monitors: world.monitors, config: config,
            windowList: { world.windowList(known: $0) })
        SelfTest.scriptedPlatform(of: engine).title = { _ in nil }
        SelfTest.scriptedPlatform(of: engine).nativeFullscreen = { _ in false }
        Self.scriptedPlatform(of: engine).spaces = { _ in world.spaceSnapshot() }
        Self.scriptedPlatform(of: engine).info = { world.probe($0) }
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        SelfTest.scriptedWriter(of: engine).frames = { world.frames($0) }
        return engine
    }

    static func catalogRows(_ engine: Engine, _ id: WindowId) -> Int {
        var count = 0
        for monitor in engine.store.monitors {
            for workspace in engine.store.workspaces(for: monitor.id) {
                count += workspace.state.columns.flatMap { $0 }.filter { $0 == id }.count
                if workspace.floating[id] != nil { count += 1 }
            }
        }
        return count
    }

    static func catalogRecord(
        _ id: WindowId, _ world: CatalogWorld, title: String
    ) -> WindowRecord {
        let record = WindowRecord(
            windowID: id, pid: world.pid(for: id),
            ownerName: "Catalog fixture", title: title, classification: .tiled,
            frame: world.frame(for: id))
        record.spaceID = world.spaceID
        record.offScreen = false
        return record
    }

    mutating func catalogFaults() {
        aDeadUnplacedRecordStopsObservation()
        aKnownWindowAboveLayerZeroIsStillPresent()
        partialListingKeepsRecords()
        liveWindowMissingFromTheListingKeepsItsRecord()
        massVanishingHoldsForThreeScansThenForgets()
        confirmedMassRemovalClearsWorkspaceRows()
        scansThatShareAClockTickBothCount()
        deadRowDiesAfterTheScanThatListsNothing()
        discoveredRecordNeedsTheListingToConfirmIt()
        discoveredRecordOffScreenIsStoredOffScreen()
        rebuildLeavesTheWindowsOfOtherSpacesAlone()
        destroyedThenCreatedForOneIdLeavesOneRow()
        displayDetachedInsideAScanAdoptsNothing()
    }

    private mutating func aDeadUnplacedRecordStopsObservation() {
        let monitor = Self.isolatedDisplay(923, x: 922_000)
        let id: WindowId = 1_610_355
        let world = CatalogWorld(monitor: monitor, live: [id], basePID: 1_602_000)
        let engine = Self.catalogEngine(world)
        Self.scriptedPlatform(of: engine).runningApplication = { _ in true }
        let record = Self.catalogRecord(id, world, title: "unplaced")
        record.spaceID = 9
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.catalog.register(record)
        let watch = Self.scriptedWatch(of: engine)
        check(engine.assignment(of: id) == nil && watch.forgotten.isEmpty,
              "fixture: the record has no placement")
        world.kill([id])
        world.listing = []
        engine.fullReconcile()
        check(engine.catalog.records[id] == nil && watch.forgotten == [id],
              "a dead unplaced record releases its observation on the confirming scan")
    }

    private mutating func aKnownWindowAboveLayerZeroIsStillPresent() {
        let monitor = Self.isolatedDisplay(924, x: 0)
        let id: WindowId = 1_610_356
        let world = CatalogWorld(monitor: monitor, live: [id], basePID: 1_602_000)
        let record = Self.catalogRecord(id, world, title: "always on top")
        let snapshots = [id, id + 1].map {
            CGWindowSnapshot(id: $0, pid: record.pid, layer: 3, ownerName: nil,
                             bounds: record.frame, onScreen: true)
        }
        let engine = Self.engineFixture(monitors: [monitor], windowList: { _ in snapshots })
        engine.catalog.register(record)
        for _ in 0..<5 { engine.catalog.refresh() }
        check(engine.catalog.records[id] === record && !engine.catalog.lastScanReportedChange,
              "a listed higher-layer window neither disappears nor keeps the scan busy")
        check(engine.catalog.records[id + 1] == nil, "a new higher-layer surface is not admitted")
    }

    mutating func partialListingKeepsRecords() {
        let monitor = Self.isolatedDisplay(921, x: 920_000)
        let ids: [WindowId] = [1_610_101, 1_610_102, 1_610_103]
        let world = CatalogWorld(monitor: monitor, live: Set(ids), basePID: 1_600_000)
        let engine = Self.catalogEngine(world)
        Self.scriptedPlatform(of: engine).runningApplication = { _ in true }
        for id in ids {
            engine.catalog.register(Self.catalogRecord(id, world, title: "title \(id)"))
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: ids.map { [$0] }, focused: ids[0])
        engine.focusedWindowID = ids[0]

        engine.fullReconcile()
        check(
            engine.catalog.records.count == 3,
            "H1: the full listing keeps all three records (\(engine.catalog.records.count))"
        )

        world.listing = Set([ids[0], ids[1]])
        engine.fullReconcile()
        check(
            engine.catalog.records.count == 3,
            "H1: a partial listing keeps the unlisted record (\(engine.catalog.records.count))"
        )
        check(
            engine.catalog.records[ids[2]]?.tilingMode == .tiled
                && engine.catalog.records[ids[2]]?.spaceID == world.spaceID
                && engine.catalog.records[ids[2]]?.title == "title \(ids[2])",
            "H1: the unlisted record keeps its tiling mode, space and title"
        )
        check(
            engine.tiledAssignment(of: ids[2]) != nil,
            "H1: the unlisted window keeps its row"
        )
        check(engine.audit().isEmpty, "H1: a partial listing leaves a valid engine")
    }

    mutating func liveWindowMissingFromTheListingKeepsItsRecord() {
        let monitor = Self.isolatedDisplay(922, x: 921_000)
        let ids: [WindowId] = [1_610_201, 1_610_202]
        let world = CatalogWorld(monitor: monitor, live: Set(ids), basePID: 1_601_000)
        let engine = Self.catalogEngine(world)
        Self.scriptedPlatform(of: engine).runningApplication = { _ in true }
        for id in ids {
            engine.catalog.register(Self.catalogRecord(id, world, title: "title \(id)"))
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: ids.map { [$0] }, focused: ids[0])
        engine.focusedWindowID = ids[0]
        engine.fullReconcile()
        var probed = Set<WindowId>()
        Self.scriptedPlatform(of: engine).info = { id in
            probed.insert(id)
            return world.probe(id)
        }

        world.listing = Set([ids[0]])
        engine.fullReconcile()
        check(
            engine.catalog.records[ids[1]] != nil,
            "H1: a live window omitted from the listing keeps its record"
        )
        check(
            probed.contains(ids[1]),
            "H1: the forget candidate is probed before it is dropped"
        )
        check(engine.tiledAssignment(of: ids[1]) != nil, "H1: the live window keeps its row")
        check(engine.audit().isEmpty, "H1: a live omission leaves a valid engine")
    }

    mutating func confirmedMassRemovalClearsWorkspaceRows() {
        let monitor = Self.isolatedDisplay(923, x: 922_000)
        let ids: [WindowId] = [1_610_351, 1_610_352]
        let world = CatalogWorld(monitor: monitor, live: Set(ids), basePID: 1_602_000)
        let engine = Self.catalogEngine(world)
        Self.scriptedPlatform(of: engine).runningApplication = { _ in true }
        for id in ids { engine.catalog.register(Self.catalogRecord(id, world, title: "closing")) }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: ids.map { [$0] }, focused: ids[0])
        engine.focusedWindowID = ids[0]
        engine.fullReconcile()
        world.kill(Set(ids))
        world.listing = []
        for _ in 0..<3 {
            engine.fullReconcile()
            check(workspace.state.columns == ids.map { [$0] }, "a mass disappearance waits for confirmation")
        }
        engine.fullReconcile()
        check(ids.allSatisfy { engine.catalog.records[$0] == nil }, "the fourth scan confirms both deaths")
        check(workspace.state.columns.isEmpty && engine.focusedWindowID == nil,
              "confirmed deaths clear both workspace rows and keyboard focus on the same scan")
    }

    mutating func massVanishingHoldsForThreeScansThenForgets() {
        let monitor = Self.isolatedDisplay(923, x: 922_000)
        let ids: [WindowId] = [1_610_301, 1_610_302, 1_610_303]
        let world = CatalogWorld(monitor: monitor, live: Set(ids), basePID: 1_602_000)
        let engine = Self.catalogEngine(world)
        for id in ids {
            engine.catalog.register(Self.catalogRecord(id, world, title: "title \(id)"))
        }
        engine.catalog.refresh()
        check(engine.catalog.records.count == 3, "H1: the ladder starts from three records")

        world.kill(Set(ids))
        world.listing = []
        for scan in 0..<3 {
            engine.catalog.refresh()
            check(
                engine.catalog.records.count == 3,
                "H1: a mass vanish is held on scan \(scan + 1) (\(engine.catalog.records.count))"
            )
        }
        engine.catalog.refresh()
        check(
            engine.catalog.records.count == 0,
            "H1: a fourth sighted mass vanish is trusted (\(engine.catalog.records.count))"
        )
    }

    /// Two scans are two observations, even when the clock does not move between them: a verdict
    /// ladder counts scans, not clock ticks. A scripted scan is faster than the clock's tick.
    mutating func scansThatShareAClockTickBothCount() {
        let monitor = Self.isolatedDisplay(924, x: 922_000)
        let ids: Set<WindowId> = [1_620_301, 1_620_302]
        let world = CatalogWorld(monitor: monitor, live: ids, basePID: 1_602_000)
        let engine = Self.catalogEngine(world)
        for id in ids {
            engine.catalog.register(Self.catalogRecord(id, world, title: "title \(id)"))
        }
        engine.catalog.refresh()
        world.kill(ids)
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: [], frameUpdates: [:], discovered: [],
                 observedAt: 1_000, offScreen: [], listed: [])
        }
        for _ in 0 ..< 4 { engine.catalog.refresh() }
        check(
            engine.catalog.records.isEmpty,
            "H1: four scans at one clock tick forget a vanished pair (\(engine.catalog.records.count))"
        )
    }

    mutating func deadRowDiesAfterTheScanThatListsNothing() {
        let monitor = Self.isolatedDisplay(924, x: 923_000)
        let id = WindowId(1_610_401)
        let world = CatalogWorld(monitor: monitor, live: [id], basePID: 1_603_000)
        let engine = Self.catalogEngine(world)
        Self.scriptedPlatform(of: engine).runningApplication = { _ in true }
        engine.catalog.register(Self.catalogRecord(id, world, title: "title \(id)"))
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[id]], focused: id)
        engine.focusedWindowID = id
        engine.fullReconcile()
        check(engine.tiledAssignment(of: id) != nil, "H20: the adopted window starts with a row")

        world.kill([id])
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.tiledAssignment(of: id) != nil,
            "H20: a dead window keeps its row for one relayout, until the listing moves"
        )

        world.listing = []
        engine.fullReconcile()
        check(
            engine.catalog.records[id] == nil,
            "H20: the scan that no longer lists the id drops its record"
        )
        check(
            engine.tiledAssignment(of: id) == nil,
            "H20: the same scan drops its row"
        )
        check(engine.audit().isEmpty, "H20: the dead row leaves a valid engine")
    }

    mutating func discoveredRecordNeedsTheListingToConfirmIt() {
        let monitor = Self.isolatedDisplay(925, x: 924_000)
        let world = CatalogWorld(
            monitor: monitor, live: [1_610_501], basePID: 1_604_000)
        let id = WindowId(1_610_501)
        let record = Self.catalogRecord(id, world, title: "title \(id)")
        let platform = ScriptedPlatform()
        let catalog = WindowCatalog(platform: platform)
        platform.readScan = { _, _ in
            .init(
                knownAtScanStart: [], seen: [], frameUpdates: [:], discovered: [record],
                observedAt: 1, offScreen: [], listed: [])
        }
        catalog.refresh()
        check(
            catalog.records[id] == nil,
            "H2: a discovered record the same scan did not list is not stored"
        )
        platform.readScan = { _, _ in
            .init(
                knownAtScanStart: [], seen: [id], frameUpdates: [:], discovered: [record],
                observedAt: 2, offScreen: [], listed: [id])
        }
        catalog.refresh()
        check(
            catalog.records[id] === record,
            "H2: a discovered record the same scan listed is stored"
        )
    }

    mutating func discoveredRecordOffScreenIsStoredOffScreen() {
        let monitor = Self.isolatedDisplay(925, x: 924_000)
        let world = CatalogWorld(
            monitor: monitor, live: [1_610_502], basePID: 1_604_000)
        let id = WindowId(1_610_502)
        let record = Self.catalogRecord(id, world, title: "title \(id)")
        let platform = ScriptedPlatform()
        let catalog = WindowCatalog(platform: platform)
        platform.readScan = { _, _ in
            .init(
                knownAtScanStart: [], seen: [id], frameUpdates: [:], discovered: [record],
                observedAt: 1, offScreen: [id], listed: [id])
        }
        catalog.refresh()
        check(
            catalog.records[id] === record,
            "a discovered record the same scan listed off-screen is stored"
        )
        check(
            catalog.records[id]?.offScreen == true,
            "a record the discovering scan reports off-screen is stored off-screen, not as a window of the shown Space"
        )
    }

    mutating func rebuildLeavesTheWindowsOfOtherSpacesAlone() {
        let monitor = Self.isolatedDisplay(927, x: 926_000)
        let here = WindowId(1_610_701)
        let elsewhere = WindowId(1_610_702)
        let world = CatalogWorld(monitor: monitor, live: [here, elsewhere], basePID: 1_606_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        engine.stateWriter = StateWriter { _ in true }
        let shown = Self.catalogRecord(here, world, title: "shown")
        let hidden = Self.catalogRecord(elsewhere, world, title: "on another Space")
        // First sighting: the listing says which windows are on the shown Space; neither is tagged yet.
        shown.spaceID = nil
        hidden.spaceID = nil
        SelfTest.scriptedPlatform(of: engine).readScan = { _, _ in
            .init(
                knownAtScanStart: [], seen: [here, elsewhere], frameUpdates: [:],
                discovered: [shown, hidden], observedAt: 1, offScreen: [elsewhere], listed: [here, elsewhere])
        }
        engine.rebuildFromWindows()
        check(
            Self.catalogRows(engine, here) == 1 && shown.spaceID == 7,
            "a window the listing reports on the shown Space is adopted by a rebuild "
                + "(rows \(Self.catalogRows(engine, here)), space \(shown.spaceID.map(String.init) ?? "nil"))"
        )
        check(
            Self.catalogRows(engine, elsewhere) == 0 && hidden.spaceID == nil && hidden.offScreen,
            "a window the listing reports off-screen is neither adopted nor tagged by a rebuild "
                + "(rows \(Self.catalogRows(engine, elsewhere)), space \(hidden.spaceID.map(String.init) ?? "nil"), off-screen \(hidden.offScreen))"
        )
    }

    mutating func destroyedThenCreatedForOneIdLeavesOneRow() {
        let monitor = Self.isolatedDisplay(926, x: 925_000)
        let id = WindowId(1_610_601)
        let world = CatalogWorld(monitor: monitor, live: [id], basePID: 1_605_000)
        let engine = Self.catalogEngine(world)
        Self.scriptedPlatform(of: engine).runningApplication = { _ in true }
        defer {
            engine.focusController.cancelPendingFocus()
            for pid in 0..<8 { ApplicationLane.retire(pid: pid_t(1_605_000 + pid)) }
        }

        engine.tell(.created(id, draft: world.draft(id)))
        check(
            engine.catalog.records.count == 1,
            "H24: the created event registers one record"
        )
        check(Self.catalogRows(engine, id) == 1, "H24: the created event places one row")

        engine.tell(.windowGone(id))
        engine.tell(.created(id, draft: world.draft(id)))
        check(
            engine.catalog.records.count == 1,
            "H24: a destroyed event followed by a created event keeps one record"
        )
        check(
            Self.catalogRows(engine, id) == 1,
            "H24: a destroyed event followed by a created event keeps one row"
        )

        world.kill([id])
        engine.windowDestroyedNow(id)
        check(
            engine.catalog.records[id] == nil,
            "H24: the probe-dead destroy forgets the record"
        )
        check(engine.tiledAssignment(of: id) == nil, "H24: the probe-dead destroy drops the row")

        world.live.insert(id)
        world.dead.remove(id)
        engine.tell(.created(id, draft: world.draft(id)))
        check(
            engine.catalog.records.count == 1,
            "H24: the recreated id registers exactly one record"
        )
        check(
            Self.catalogRows(engine, id) == 1,
            "H24: the recreated id occupies exactly one row"
        )
        check(engine.store.audit().isEmpty, "H24: the recreated id owns one workspace")
        check(engine.audit().isEmpty, "H24: the recreated id leaves a valid engine")
    }

    mutating func destroyedEventForAReusedIDForgetsTheOldRecord() {
        let monitor = Self.isolatedDisplay(945, x: 144_000)
        let id = WindowId(1_610_801)
        let world = CatalogWorld(monitor: monitor, live: [id], basePID: 1_607_000)
        let engine = Self.catalogEngine(world)
        Self.scriptedPlatform(of: engine).runningApplication = { _ in true }
        let newOwner: pid_t = 1_607_900
        defer {
            engine.focusController.cancelPendingFocus()
            for pid in 0..<8 { ApplicationLane.retire(pid: pid_t(1_607_000 + pid)) }
            ApplicationLane.retire(pid: newOwner)
        }

        engine.tell(.created(id, draft: world.draft(id)))
        let oldOwner = world.pid(for: id)
        check(
            engine.catalog.records[id]?.pid == oldOwner && Self.catalogRows(engine, id) == 1,
            "N1 fixture: the created event holds the old owner's record in one row"
        )
        let reused = CGWindowSnapshot(
            id: id, pid: newOwner, layer: 0, ownerName: "Catalog fixture",
            bounds: world.frame(for: id), onScreen: true
        )
        Self.scriptedPlatform(of: engine).info = { listed in
            listed == id ? reused : world.probe(listed)
        }
        check(
            WindowObserver.destroyProbeOutcome(listedOwnerPID: reused.pid, destroyedOwnerPID: oldOwner) == .confirmedClose,
            "N1: the observer confirms the old owner's close once the id is listed for another owner"
        )

        engine.tell(.windowGone(id))
        check(
            engine.catalog.records[id] == nil,
            "N1: the destroy event forgets the old owner's record at once"
        )
        check(engine.tiledAssignment(of: id) == nil, "N1: the old owner's row goes with it")

        engine.tell(.created(id, draft: NewWindowDraft(
            windowID: id, pid: newOwner, ownerName: "Catalog fixture", title: "title \(id)",
            classification: .tiled, frame: world.frame(for: id)
        )))
        check(
            engine.catalog.records[id]?.pid == newOwner && Self.catalogRows(engine, id) == 1,
            "N1: the new owner's created event holds one record in one row"
        )
    }

    mutating func displayDetachedInsideAScanAdoptsNothing() {
        let a = Self.isolatedDisplay(927, x: 926_000)
        let b = Self.isolatedDisplay(928, x: 927_000)
        let id = WindowId(1_610_701)
        let retired = WindowId(1_610_702)
        let pinned = WindowId(1_610_703)
        let world = CatalogWorld(
            monitors: [a, b], live: [id, retired, pinned], basePID: 1_606_000)
        let engine = Self.catalogEngine(world)
        Self.scriptedPlatform(of: engine).runningApplication = { _ in true }
        defer {
            engine.focusController.cancelPendingFocus()
            for pid in 0..<8 { ApplicationLane.retire(pid: pid_t(1_606_000 + pid)) }
        }
        for window in [id, retired, pinned] {
            engine.catalog.register(Self.catalogRecord(window, world, title: "title \(window)"))
        }
        let workspace = engine.store.activeWorkspace(for: a.id)!
        workspace.state = WorkspaceState(columns: [[id]], focused: id)
        engine.store.activeWorkspace(for: b.id)!.state = WorkspaceState(
            columns: [[retired]], focused: retired)
        engine.pinnedPlacements[pinned] = Engine.PinnedPlacement(
            monitor: b.id, frame: world.frame(for: pinned))
        engine.focusedWindowID = id

        world.onList = { _ = engine.updateDisplayContexts(to: [a]) }
        engine.catalog.refresh()

        check(
            engine.store.monitors.count == 1,
            "H30 fence: a display detached inside the scan leaves one monitor"
        )
        check(
            engine.tiledPlacements().allSatisfy { $0.value.monitor == a.id },
            "H30 fence: no tiled entry references the detached monitor"
        )
        check(
            engine.floatingPlacements().allSatisfy { $0.value.monitor == a.id },
            "H30 fence: no floating entry references the detached monitor"
        )
        check(
            engine.pinnedPlacements.allSatisfy { $0.value.monitor == a.id },
            "H30 fence: no pinned entry references the detached monitor"
        )
        check(
            engine.pinnedPlacements[pinned]?.monitor == a.id,
            "H30 fence: the detached display's pin anchors to a monitor in the store"
        )
        check(
            engine.spaceContexts.keys.allSatisfy { $0.monitor == a.id },
            "H30 fence: no archived context references the detached monitor"
        )
        check(engine.store.audit().isEmpty, "H30 fence: the store stays valid")
        check(engine.audit().isEmpty, "H30 fence: the engine stays valid")

        engine.reconcileScanTick()
        Self.drainMainQueue()
        check(
            engine.store.monitors.count == 1,
            "H30 fence: the next scan tick keeps one monitor"
        )
        check(
            engine.catalog.records[id] != nil && engine.tiledAssignment(of: id) != nil,
            "H30 fence: the next scan tick keeps the window"
        )
        check(
            engine.catalog.records[retired] != nil,
            "H30 fence: the next scan tick keeps the window of the detached display"
        )
        check(engine.audit().isEmpty, "H30 fence: the next scan tick converges")
    }
}

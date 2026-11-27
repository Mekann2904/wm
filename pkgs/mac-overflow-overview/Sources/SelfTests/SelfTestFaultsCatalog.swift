@testable import OverflowKit
import AppKit
import ApplicationServices
import Foundation

final class CatalogWorld {
    let monitor: MonitorInfo
    let basePID: Int
    let spaceID = 7
    var live: Set<WindowId>
    var dead: Set<WindowId> = []
    var listing: Set<WindowId>?
    var onList: (() -> Void)?

    init(monitor: MonitorInfo, live: Set<WindowId>, basePID: Int) {
        self.monitor = monitor
        self.live = live
        self.basePID = basePID
        listing = live
    }

    func pid(for id: WindowId) -> pid_t {
        pid_t(basePID + Int(id % 512))
    }

    func frame(for id: WindowId) -> Box {
        Box(
            x: monitor.frame.x + 100 + Double(id % 3) * 20, y: 100,
            width: 400, height: 400)
    }

    func snapshot(for id: WindowId) -> AXKernel.CGWindowSnapshot? {
        guard !dead.contains(id) else { return nil }
        return AXKernel.CGWindowSnapshot(
            id: id, pid: pid(for: id), layer: 0, ownerName: "Catalog fixture",
            bounds: frame(for: id), onScreen: true)
    }

    func windowList(known: Set<WindowId>) -> [AXKernel.CGWindowSnapshot]? {
        defer { onList = nil }
        onList?()
        guard let listing else { return nil }
        return listing.sorted().compactMap { snapshot(for: $0) }
    }

    func probe(_ id: WindowId) -> AXKernel.CGWindowSnapshot? {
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
            displays: [monitor.id: SpaceSight.DisplaySpace(id: spaceID, isUserSpace: true)],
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
            monitors: [world.monitor], config: config,
            windowList: { world.windowList(known: $0) })
        engine.readTitle = { _, _ in nil }
        engine.readNativeFullscreen = { _ in false }
        engine.readSpaceSnapshot = { _ in world.spaceSnapshot() }
        engine.livenessProbe = { world.probe($0) }
        engine.applier.onWrite = { _, _, _ in true }
        engine.applier.probeFrames = { world.frames($0) }
        return engine
    }

    static func catalogRecord(
        _ id: WindowId, _ world: CatalogWorld, title: String
    ) -> WindowRecord {
        let element = AXUIElementCreateApplication(world.pid(for: id))
        let record = WindowRecord(
            windowID: id, pid: world.pid(for: id), element: element, appElement: element,
            ownerName: "Catalog fixture", title: title, classification: .tiled,
            frame: world.frame(for: id))
        record.spaceID = world.spaceID
        record.presumedMinimized = false
        return record
    }

    mutating func catalogFaults() {
        partialListingKeepsRecords()
        liveWindowMissingFromTheListingKeepsItsRecord()
        massVanishingHoldsForThreeScansThenForgets()
        deadRowDiesAfterTheScanThatListsNothing()
        discoveredRecordNeedsTheListingToConfirmIt()
    }

    mutating func partialListingKeepsRecords() {
        let priorApply = FocusController.apply
        let priorLiveness = FocusController.livenessCheck
        defer {
            FocusController.apply = priorApply
            FocusController.livenessCheck = priorLiveness
        }
        FocusController.apply = { _, _ in }
        FocusController.livenessCheck = { _ in true }
        let monitor = Self.isolatedDisplay(921, x: 920_000)
        let ids: [WindowId] = [1_610_101, 1_610_102, 1_610_103]
        let world = CatalogWorld(monitor: monitor, live: Set(ids), basePID: 1_600_000)
        let engine = Self.catalogEngine(world)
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
            engine.assignments[ids[2]] != nil,
            "H1: the unlisted window keeps its row"
        )
        check(engine.audit().isEmpty, "H1: a partial listing leaves a valid engine")
    }

    mutating func liveWindowMissingFromTheListingKeepsItsRecord() {
        let priorApply = FocusController.apply
        let priorLiveness = FocusController.livenessCheck
        defer {
            FocusController.apply = priorApply
            FocusController.livenessCheck = priorLiveness
        }
        FocusController.apply = { _, _ in }
        FocusController.livenessCheck = { _ in true }
        let monitor = Self.isolatedDisplay(922, x: 921_000)
        let ids: [WindowId] = [1_610_201, 1_610_202]
        let world = CatalogWorld(monitor: monitor, live: Set(ids), basePID: 1_601_000)
        let engine = Self.catalogEngine(world)
        for id in ids {
            engine.catalog.register(Self.catalogRecord(id, world, title: "title \(id)"))
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: ids.map { [$0] }, focused: ids[0])
        engine.focusedWindowID = ids[0]
        engine.fullReconcile()
        var probed = Set<WindowId>()
        engine.livenessProbe = { id in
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
        check(engine.assignments[ids[1]] != nil, "H1: the live window keeps its row")
        check(engine.audit().isEmpty, "H1: a live omission leaves a valid engine")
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

    mutating func deadRowDiesAfterTheScanThatListsNothing() {
        let priorApply = FocusController.apply
        let priorLiveness = FocusController.livenessCheck
        defer {
            FocusController.apply = priorApply
            FocusController.livenessCheck = priorLiveness
        }
        FocusController.apply = { _, _ in }
        FocusController.livenessCheck = { _ in true }
        let monitor = Self.isolatedDisplay(924, x: 923_000)
        let id = WindowId(1_610_401)
        let world = CatalogWorld(monitor: monitor, live: [id], basePID: 1_603_000)
        let engine = Self.catalogEngine(world)
        engine.catalog.register(Self.catalogRecord(id, world, title: "title \(id)"))
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [[id]], focused: id)
        engine.focusedWindowID = id
        engine.fullReconcile()
        check(engine.assignments[id] != nil, "H20: the adopted window starts with a row")

        world.kill([id])
        engine.relayout(monitor: monitor, animated: false)
        check(
            engine.assignments[id] != nil,
            "H20: a dead window keeps its row for one relayout, until the listing moves"
        )

        world.listing = []
        engine.fullReconcile()
        check(
            engine.catalog.records[id] == nil,
            "H20: the scan that no longer lists the id drops its record"
        )
        check(
            engine.assignments[id] == nil,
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
        let catalog = WindowCatalog(windowList: { _ in [] })
        catalog.readScan = { _, _ in
            .init(
                knownAtScanStart: [], seen: [], frameUpdates: [:], discovered: [record],
                observedAt: 1, offScreen: [], listed: [])
        }
        catalog.refresh()
        check(
            catalog.records[id] == nil,
            "H2: a discovered record the same scan did not list is not stored"
        )
        catalog.readScan = { _, _ in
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
}

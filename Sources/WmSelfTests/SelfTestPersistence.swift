import Foundation
import WmCore
import WmKernel

extension SelfTest {
    mutating func stateWriterReportsFlushFailure() {
        let writer = StateWriter(save: { _ in false })
        let snapshot = StatePersistence.Snapshot()
        var falseSuccesses = 0
        for _ in 0..<1000 {
            writer.enqueue(snapshot)
            if writer.flushNow(snapshot) { falseSuccesses += 1 }
        }
        check(falseSuccesses == 0, "failed state flushes never report success (\(falseSuccesses) false successes)")
        check(StateWriter(save: { _ in true }).flushNow(snapshot), "successful state flush reports success")
    }

    /// Waiting for the writes lets a queued save finish, so an exit after it orphans no temp file.
    mutating func waitingForWritesDrainsTheWriter() {
        let snapshot = StatePersistence.Snapshot()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let writer = StateWriter { _ in
            entered.signal()
            release.wait()
            done.signal()
            return true
        }
        let engine = Self.isolatedEngine(config: Config())
        engine.stateWriter = writer
        writer.enqueue(snapshot)
        check(entered.wait(timeout: .now() + 2) == .success && done.wait(timeout: .now()) == .timedOut,
              "fixture: the save is in flight")
        DispatchQueue.global().async { release.signal() }
        engine.waitForWrites()
        check(done.wait(timeout: .now()) == .success, "waiting for the writer lets the queued save finish")
    }

    mutating func legacyMigrationRejections() {
        let baseMonitor = #""monitors":[{"monitorID":7,"activeWorkspaceID":1,"workspaces":[{"id":1,"state":{"columns":[[10]],"viewport":0,"focused":10,"displayedPage":null,"pageGroups":[],"nextGroupId":1},"floating":[]}]}]"#
        let common = #""savedAt":1,"lastApplied":[],"focusedWindowID":10"#
        func v4(_ placements: String) -> String {
            "{\(baseMonitor),\(common),\"version\":4,\"placements\":[\(placements)]}"
        }
        let cases: [(String, String)] = [
            (
                "duplicate placement ids",
                v4(#"{"id":10,"monitorID":7,"workspaceID":1,"disposition":"tiled"},{"id":10,"monitorID":7,"workspaceID":1,"disposition":"tiled"}"#)
            ),
            (
                "tiled window with no placement",
                v4("[]")
            ),
            (
                "placement pointing at a foreign workspace",
                v4(#"{"id":10,"monitorID":7,"workspaceID":2,"disposition":"tiled"}"#)
            ),
            (
                "placement pointing at a foreign monitor",
                v4(#"{"id":10,"monitorID":8,"workspaceID":1,"disposition":"tiled"}"#)
            ),
        ]
        for (name, json) in cases {
            let decoded = json.data(using: .utf8).flatMap(StatePersistenceMigration.decode)
            check(decoded == nil, "migration rejects: \(name)")
        }
        let floatingMonitor = baseMonitor.replacingOccurrences(
            of: "\"columns\":[[10]],\"viewport\":0,\"focused\":10",
            with: "\"columns\":[],\"viewport\":0,\"focused\":null"
        )
        let floatingFrame = floatingMonitor.replacingOccurrences(
            of: "\"floating\":[]",
            with: "\"floating\":[{\"id\":30,\"box\":{\"x\":0,\"y\":0,\"width\":10,\"height\":10}}]"
        )
        let mismatched = "{\(floatingFrame),\(common),\"version\":4,\"placements\":[{\"id\":30,\"monitorID\":7,\"workspaceID\":1,\"disposition\":\"tiled\"}]}"
        check(
            mismatched.data(using: .utf8).flatMap(StatePersistenceMigration.decode) == nil,
            "migration rejects: a floating frame with a tiled disposition"
        )
    }

    mutating func legacyMigrationPinnedCarry() {
        let pinnedMonitor = #""monitors":[{"monitorID":7,"activeWorkspaceID":1,"workspaces":[{"id":1,"state":{"columns":[[10]],"viewport":0,"focused":10,"displayedPage":null,"pageGroups":[],"nextGroupId":1},"floating":[]}]}]"#
        let withFrame = "{\(pinnedMonitor),\"savedAt\":1,\"focusedWindowID\":10,\"version\":4,\"placements\":[{\"id\":10,\"monitorID\":7,\"workspaceID\":1,\"disposition\":\"tiled\"},{\"id\":40,\"monitorID\":7,\"workspaceID\":-1,\"disposition\":\"userFloating\"}],\"lastApplied\":[{\"id\":40,\"box\":{\"x\":12,\"y\":34,\"width\":300,\"height\":200}}]}"
        let carried = withFrame.data(using: .utf8).flatMap(StatePersistenceMigration.decode)
        let pinned = carried?.monitors.first?.pinned.first
        check(
            pinned?.id == 40 && pinned?.frame == Box(x: 12, y: 34, width: 300, height: 200),
            "a legacy pinned window carries its lastApplied frame into pinned"
        )
        let withoutFrame = withFrame.replacingOccurrences(
            of: "\"id\":40,\"box\":{\"x\":12,\"y\":34,\"width\":300,\"height\":200}",
            with: "\"id\":41,\"box\":{\"x\":12,\"y\":34,\"width\":300,\"height\":200}"
        )
        let bare = withoutFrame.data(using: .utf8).flatMap(StatePersistenceMigration.decode)
        check(
            bare?.monitors.first?.pinned.first?.frame == Box(),
            "a legacy pinned window without a recorded frame restores at the zero box"
        )
    }

    mutating func aStateFileThatPlacesAWindowTwiceIsRefusedBeforeItIsReadIntoTables() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let ids: [WindowId] = [995_881, 995_882, 995_883, 995_884]
        func boot() -> Engine {
            let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
            engine.stateWriter = StateWriter { _ in true }
            for id in ids {
                let record = Self.isolatedRecord(id, on: monitor, space: 7)
                record.offScreen = false
                engine.catalog.register(record)
            }
            return engine
        }
        let engine = boot()
        let first = engine.store.workspaces(for: monitor.id)[0]
        first.state = WorkspaceState(columns: [[ids[0]]], focused: ids[0])
        let floating = engine.catalog.records[ids[1]]!
        floating.tilingMode = .userFloating
        first.floating[ids[1]] = Box(x: monitor.frame.x + 40, y: 40, width: 300, height: 200)
        if let second = engine.store.ensureWorkspace(id: 2, for: monitor.id) {
            second.state = WorkspaceState(columns: [[ids[2]]], focused: ids[2])
        }
        engine.catalog.records[ids[3]]!.tilingMode = .userFloating
        engine.pinnedPlacements[ids[3]] = Engine.PinnedPlacement(
            monitor: monitor.id, frame: Box(x: monitor.frame.x + 500, y: 500, width: 300, height: 200))
        let saved = engine.snapshotForPersistence()
        check(boot().restore(from: saved), "duplicate placement fixture: the saved state restores into a fresh daemon")
        guard saved.monitors.count == 1, saved.monitors[0].workspaces.count == 2,
            saved.monitors[0].workspaces[0].floating.count == 1, saved.monitors[0].pinned.count == 1
        else {
            check(false, "duplicate placement fixture: one display, two saved workspaces, one float, one pin")
            return
        }
        let placement = saved.monitors[0].workspaces[0].floating[0]

        var invalid = placement
        invalid.id = 0
        var zeroFloat = saved
        zeroFloat.monitors[0].workspaces[0].floating.append(invalid)
        check(!boot().restore(from: zeroFloat), "restore refuses a floating window with id zero")

        var zeroPin = saved
        zeroPin.monitors[0].pinned.append(invalid)
        check(!boot().restore(from: zeroPin), "restore refuses a pinned window with id zero")

        var zeroFrame = saved
        zeroFrame.lastApplied.append(.init(id: 0, box: placement.frame))
        check(!boot().restore(from: zeroFrame), "restore refuses an applied frame with window id zero")

        var floatedTwice = saved
        floatedTwice.monitors[0].workspaces[0].floating = [placement, placement]
        check(StatePersistence.rejection(of: floatedTwice) != nil && !boot().restore(from: floatedTwice),
              "a file that floats one window twice is refused, not read into a dictionary of its frames")

        let groupedState = WorkspaceState(
            columns: [[10, 20, 30], [40]],
            focused: 10,
            pageGroups: [
                PageGroup(id: 1, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[0.2, 0.5, 0.3], [1.0]]),
            ],
            nextGroupId: 2
        )
        let groupedSnapshot = StatePersistence.Snapshot(
            savedAt: 1,
            monitors: [StatePersistence.MonitorSnapshot(
                monitorID: 1,
                activeWorkspaceID: 1,
                workspaces: [StatePersistence.WorkspaceSnapshot(id: 1, state: groupedState)]
            )],
            lastApplied: [],
            focusedWindowID: 10
        )
        let filteredMulti = StatePersistence.liveFiltered(groupedSnapshot, liveIds: [10, 30, 40])
        let multiGroup = filteredMulti.monitors[0].workspaces[0].state.pageGroups.first
        check(
            multiGroup?.rowShares.count == 2
                && multiGroup?.rowShares[0].count == 2
                && abs((multiGroup?.rowShares[0][0] ?? 0) - 0.2) < 0.001
                && abs((multiGroup?.rowShares[0][1] ?? 0) - 0.8) < 0.001,
            "liveFiltered hands a gone stacked window's share to its neighbour, as a removal does at run time"
        )
        let stack: [WindowId] = [10, 11, 12, 13, 14, 15, 16]
        let weights = [0.1, 0.05, 0.2, 0.15, 0.25, 0.05, 0.2]
        var stacked = groupedSnapshot
        stacked.monitors[0].workspaces[0].state.columns[0] = stack
        stacked.monitors[0].workspaces[0].state.pageGroups[0].rowShares[0] = weights
        for mask in 1..<(1 << stack.count) {
            let live = Set(stack.indices.filter { mask & (1 << $0) != 0 }.map { stack[$0] })
            var expected = weights
            for slot in stack.indices.reversed() where !live.contains(stack[slot]) {
                let removed = expected.remove(at: slot)
                expected[min(slot, expected.count - 1)] += removed
            }
            let filtered = StatePersistence.liveFiltered(stacked, liveIds: live.union([40]))
            let group = filtered.monitors[0].workspaces[0].state.pageGroups.first
            check(group?.rowShares == [expected, [1.0]],
                  "restored row shares match individual removals for live mask \(mask)")
        }

        let singleColState = WorkspaceState(
            columns: [[10, 20]],
            focused: 10,
            pageGroups: [PageGroup(id: 1, firstColumn: 0, columnShares: [1.0], rowShares: [[0.4, 0.6]])],
            nextGroupId: 2
        )
        let singleColSnapshot = StatePersistence.Snapshot(
            savedAt: 1,
            monitors: [StatePersistence.MonitorSnapshot(
                monitorID: 1,
                activeWorkspaceID: 1,
                workspaces: [StatePersistence.WorkspaceSnapshot(id: 1, state: singleColState)]
            )],
            lastApplied: [],
            focusedWindowID: 10
        )
        let filteredSingle = StatePersistence.liveFiltered(singleColSnapshot, liveIds: [10])
        check(
            filteredSingle.monitors[0].workspaces[0].state.pageGroups.isEmpty,
            "liveFiltered drops a page group that shrinks below two live members"
        )

        var pinnedTwice = saved
        pinnedTwice.monitors[0].workspaces[0].floating = []
        pinnedTwice.monitors[0].pinned = [placement, placement]
        check(StatePersistence.rejection(of: pinnedTwice) != nil && !boot().restore(from: pinnedTwice),
              "a file that pins one window twice is refused")

        var pinnedAndFloated = saved
        pinnedAndFloated.monitors[0].pinned = [placement]
        check(StatePersistence.rejection(of: pinnedAndFloated) != nil && !boot().restore(from: pinnedAndFloated),
              "a file that both floats and pins one window is refused")

        var floatedInTwoWorkspaces = saved
        floatedInTwoWorkspaces.monitors[0].workspaces[1].floating = [placement]
        check(StatePersistence.rejection(of: floatedInTwoWorkspaces) != nil
                && !boot().restore(from: floatedInTwoWorkspaces),
              "a file that floats one window in two workspaces is refused")

        let switched = boot()
        let restored = switched.restore(from: saved)
        switched.activeSpaceID = 7
        switched.spaceOfDisplay = [monitor.id: 7]
        check(restored && switched.pinnedPlacements[ids[3]] != nil,
              "duplicate placement fixture: the float and the pin restore together")
        switched.commitSpaceChange(to: 8, on: monitor.id)
        switched.commitSpaceChange(to: 7, on: monitor.id)
        let back = switched.store.workspaces(for: monitor.id)
        check(back[0].floating.keys.sorted() == [ids[1]] && switched.pinnedPlacements.keys.sorted() == [ids[3]]
                && back.allSatisfy { $0.floating[ids[3]] == nil },
              "a Space switch and its return keep the float and the pin in one table each")
        check(StatePersistence.rejection(of: switched.snapshotForPersistence()) == nil,
              "the state after the round trip saves")
    }

    mutating func stateSnapshotRoundTrip() {
        let monitor = MonitorInfo(
            id: 7,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])

        _ = engine.store.selectWorkspace(id: 2, for: monitor.id)
        let first = engine.store.workspaces(for: monitor.id)[0]
        first.state.columns = [[10, 11], [12]]
        first.state.viewport = 502.5
        first.state.focused = 10
        first.state.displayedPage = DisplayedPage(anchorWindow: 11, columnCount: 3)
        first.state.pageGroups = [
            PageGroup(id: 1, firstColumn: 0, columnShares: [1.5, 1.0], rowShares: [[1.0, 1.0]])
        ]
        first.state.nextGroupId = 2
        engine.store.workspaces(for: monitor.id)[1].state.columns = [[20]]
        engine.store.setActiveWorkspace(index: 1, for: monitor.id)

        var snapshot = engine.snapshotForPersistence()
        snapshot.monitors[0].workspaces[0].floating = [
            StatePersistence.FloatingPlacement(
                id: 30,
                disposition: .userFloating,
                frame: Box(x: 10, y: 10, width: 100, height: 100)
            ),
            StatePersistence.FloatingPlacement(
                id: 99,
                disposition: .writeFailureFloating,
                frame: Box(x: 20, y: 20, width: 100, height: 100)
            ),
        ]

        check(StatePersistence.isValid(snapshot), "snapshot has one canonical membership per window")
        check(
            snapshot.monitors[0].workspaces[1].state.columns == [[20]],
            "snapshot keeps tiled membership in workspace columns"
        )
        check(
            snapshot.monitors[0].workspaces[0].floating.first { $0.id == 30 }?.disposition == .userFloating,
            "snapshot keeps floating disposition and frame atomically"
        )
        check(snapshot.monitors.first?.activeWorkspaceID == 2, "snapshot records active workspace")

        guard let data = try? JSONEncoder().encode(snapshot),
            var decoded = try? JSONDecoder().decode(StatePersistence.Snapshot.self, from: data)
        else {
            check(false, "snapshot codable round trip failed")
            return
        }
        decoded.lastApplied.append(
            StatePersistence.FrameEntry(id: 10, box: Box(x: 0, y: 25, width: 497, height: 750))
        )
        let workspaceOne = decoded.monitors.first?.workspaces.first { $0.id == 1 }
        check(decoded.monitors.count == 1, "decoded snapshot keeps monitors")
        check(workspaceOne?.state.columns == [[10, 11], [12]], "decoded snapshot keeps columns")
        check(workspaceOne?.state.viewport == 502.5, "decoded snapshot keeps viewport")
        check(
            workspaceOne?.state.displayedPage == DisplayedPage(anchorWindow: 11, columnCount: 3),
            "decoded snapshot keeps page profiles"
        )
        check(workspaceOne?.state.pageGroups.count == 1, "decoded snapshot keeps page groups")
        check(
            workspaceOne?.floatingFrames[30] == Box(x: 10, y: 10, width: 100, height: 100),
            "decoded snapshot keeps floating frames"
        )
        check(
            workspaceOne?.floating.first { $0.id == 30 }?.disposition == .userFloating,
            "decoded snapshot keeps floating disposition"
        )

        let live = Set([WindowId(10), WindowId(11), WindowId(30)])
        let filtered = StatePersistence.liveFiltered(decoded, liveIds: live)
        let filteredOne = filtered.monitors.first?.workspaces.first { $0.id == 1 }
        check(filteredOne?.state.columns == [[10, 11]], "live filter drops dead columns")
        check(filteredOne?.state.focused == 10, "live filter keeps live workspace focus")
        check(filteredOne?.floating.map(\.id) == [30], "live filter drops dead floating membership")
        check(StatePersistence.isValid(filtered), "live filtering preserves snapshot invariants")

        let focusedLost = StatePersistence.liveFiltered(filtered, liveIds: Set([11, 30]))
        check(focusedLost.focusedWindowID == nil, "live filter clears dead global focus")
        check(focusedLost.lastApplied.allSatisfy { $0.id != 10 }, "live filter drops dead frames")

        let temporary = NSTemporaryDirectory() + "wm-test-state-\(getpid()).json"
        defer { try? FileManager.default.removeItem(atPath: temporary) }
        check(StatePersistence.save(filtered, to: temporary), "snapshot save succeeds")
        check(StatePersistence.load(from: temporary) != nil, "snapshot load succeeds")

        for fixture in LegacySnapshotFixtures.all {
            guard let migrated = StatePersistenceMigration.decode(Data(fixture.json.utf8)) else {
                check(false, "\(fixture.name) fixture migrates")
                continue
            }
            let floating = migrated.monitors[0].workspaces[0].floating.first { $0.id == 30 }
            check(floating?.disposition == fixture.expected, "\(fixture.name) disposition migrates")
            check(StatePersistence.isValid(migrated), "\(fixture.name) migration produces a valid current snapshot")
            check(migrated.monitors.allSatisfy { $0.displayUUID == nil && $0.nativeSpaceID == nil && $0.windowServerSession == nil },
                  "\(fixture.name) migration cannot invent a display/native-Space owner")
            check(
                migrated.version == StatePersistence.currentVersion,
                "\(fixture.name) migration lands on the current version"
            )
            if let expected = fixture.panelWidth {
                check(
                    migrated.monitors[0].panelWidth == expected,
                    "\(fixture.name) carries the panel width through migration"
                )
            } else {
                check(
                    migrated.monitors[0].panelWidth == nil,
                    "\(fixture.name) migration without a panel width decodes nil"
                )
            }
        }

        var duplicate = filtered
        duplicate.monitors[0].workspaces[0].state.columns[0].append(30)
        check(!StatePersistence.isValid(duplicate), "duplicate cross-kind membership is rejected")
        check(!StatePersistence.save(duplicate, to: temporary), "invalid snapshots are not saved")
        if let invalidData = try? JSONEncoder().encode(duplicate) {
            try? invalidData.write(to: URL(fileURLWithPath: temporary))
        }
        check(StatePersistence.load(from: temporary) == nil, "invalid current snapshots are not loaded")

        var future = filtered
        future.version = StatePersistence.currentVersion + 1
        if let futureData = try? JSONEncoder().encode(future) {
            try? futureData.write(to: URL(fileURLWithPath: temporary))
        }
        check(StatePersistence.load(from: temporary) == nil, "future snapshot versions are rejected")
    }

    /// A state.json the build before plugins owned the pins wrote (version 10,
    /// with `maximized`, `zen` and `zenMaximized` in a workspace). The decoder
    /// keeps reading it and the engine restores its workspaces.
    mutating func preMigrationPinKeysStillRestore() {
        let fixture = #"{"focusedWindowID":10,"lastApplied":[{"box":{"height":750,"width":497,"x":0,"y":0},"id":10}],"monitors":[{"activeWorkspaceID":2,"displayUUID":"1A2B3C4D-5E6F-7000-8000-000000000001","monitorFrame":{"height":800,"width":1000,"x":0,"y":0},"monitorID":1,"nativeSpaceID":5,"panelWidth":380,"pinned":[],"visibleColumns":3,"windowServerSession":"fixture-session","workspaces":[{"floating":[{"disposition":"userFloating","frame":{"height":100,"width":100,"x":10,"y":10},"id":30}],"id":2,"maximized":12,"state":{"columns":[[10,11],[12]],"focused":10,"nextGroupId":1,"pageGroups":[],"viewport":0}},{"floating":[],"id":3,"state":{"columns":[[20],[21]],"focused":20,"nextGroupId":1,"pageGroups":[],"viewport":0},"zen":20,"zenMaximized":true}]}],"savedAt":1,"version":10}"#
        guard let data = fixture.data(using: .utf8),
            let decoded = StatePersistenceMigration.decode(data)
        else {
            check(false, "the pre-migration v10 fixture decodes")
            return
        }
        check(StatePersistence.isValid(decoded), "the pre-migration v10 fixture is a valid snapshot")
        check(decoded.monitors[0].workspaces.map(\.id) == [2, 3], "the fixture keeps both workspaces")

        let monitor = MonitorInfo(id: 1, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
                                  frame: Box(x: 0, y: 0, width: 1000, height: 800),
                                  uuid: "1A2B3C4D-5E6F-7000-8000-000000000001")
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.spaceOfDisplay = [monitor.id: 5]
        engine.activeSpaceID = 5
        Self.scriptedPlatform(of: engine).session = "fixture-session"
        for id in [10, 11, 12, 20, 21] {
            engine.catalog.register(Self.isolatedRecord(WindowId(id), on: monitor, space: 5))
        }
        engine.catalog.register(Self.isolatedRecord(WindowId(30), on: monitor, space: 5, classification: .floatingTracked))
        check(engine.restore(from: decoded), "the pre-migration fixture restores into a daemon on the same display and Space")
        let workspaces = engine.store.workspaces(for: monitor.id)
        check(workspaces.map(\.id) == [2, 3] && engine.store.activeWorkspaceIndex(for: monitor.id) == 0,
              "both workspaces restore in order with the saved active one")
        check(workspaces[0].state.columns == [[10, 11], [12]] && workspaces[1].state.columns == [[20], [21]],
              "the columns restore")
        check(workspaces[0].floating[30] == Box(x: 10, y: 10, width: 100, height: 100), "the floating placement restores")
        check(engine.visibleColumns(on: monitor.id) == 3, "the display's column density restores")
        check(engine.layoutPin(monitor: monitor.id, workspaceIndex: 0) == nil,
              "the maximized key is a plugin's to read; the engine ignores it")
        check(engine.layoutPin(monitor: monitor.id, workspaceIndex: 1) == nil,
              "the zen key is a plugin's to read; the engine ignores it")
        let path = NSTemporaryDirectory() + "mac-overflow-premigration-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        check(StatePersistence.save(engine.snapshotForPersistence(), to: path), "the restored state saves again")
        check(StatePersistence.load(from: path)?.monitors[0].workspaces.map(\.id) == [2, 3], "and loads back")
    }

    mutating func pluginStateRoundTrip() {
        struct Record: Codable, Equatable { var window: WindowId; var fills: Bool }
        let directory = URL(fileURLWithPath: NSTemporaryDirectory() + "mac-overflow-plugin-state-\(UUID().uuidString)/maximize", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()) }
        let state = PluginState(directory: directory)
        check(state.read(Record.self) == nil, "a plugin without a saved state reads nothing")
        check(state.write(Record(window: 7, fills: true)), "the first write creates the directory and the file")
        check(state.read(Record.self) == Record(window: 7, fills: true), "the state reads back")
        check(state.write(Record(window: 8, fills: false)) && state.read(Record.self)?.window == 8, "a second write replaces the state")
        struct Other: Decodable { var other: Int }
        check(state.read(Other.self) == nil, "a record of another shape does not decode")
        state.remove()
        check(state.read(Record.self) == nil, "remove drops the file")
    }

    mutating func persistedLayoutMetadataMustIndexRealColumns() {
        let monitor = Self.isolatedDisplay(902, x: 102_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state.columns = [[10], [11]]
        workspace.state.focused = 10
        workspace.state.pageGroups = [
            PageGroup(id: 1, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
        ]
        workspace.state.nextGroupId = 2
        let good = engine.snapshotForPersistence()

        let path = NSTemporaryDirectory() + "mac-overflow-layout-metadata-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        check(StatePersistence.isValid(good), "a page group fitted to its two columns stays valid")
        for invalidID in [0, -1] {
            var invalid = good
            invalid.monitors[0].activeWorkspaceID = invalidID
            invalid.monitors[0].workspaces[0].id = invalidID
            check(!StatePersistence.isValid(invalid), "persisted workspace IDs must be positive")
            invalid = good
            invalid.monitors[0].workspaces[0].graftedFrom = "runtime:902"
            invalid.monitors[0].workspaces[0].graftedOriginID = invalidID
            check(!StatePersistence.isValid(invalid), "a graft must return to a positive workspace ID")
        }
        check(StatePersistence.save(good, to: path), "the two-column layout lands in state.json")

        var emptyColumn = good
        emptyColumn.monitors[0].workspaces[0].state.columns = [[10], [], [11]]
        var overhangingGroup = good
        overhangingGroup.monitors[0].workspaces[0].state.pageGroups = [
            PageGroup(
                id: 1, firstColumn: 0, columnShares: [0.25, 0.25, 0.25, 0.25],
                rowShares: [[1], [1], [1], [1]])
        ]
        var zeroWindow = good
        zeroWindow.monitors[0].workspaces[0].state.columns = [[0], [11]]
        zeroWindow.monitors[0].workspaces[0].state.focused = 11
        let workspaceIDZero = good.monitors[0].workspaces[0].id
        check(!StatePersistence.isValid(emptyColumn), "a workspace with an empty column is rejected")
        check(
            StatePersistence.rejection(of: zeroWindow)
                == "workspace \(workspaceIDZero) has an empty column or a zero id",
            "a workspace with a zero window id is rejected for that (got \(String(describing: StatePersistence.rejection(of: zeroWindow))))"
        )
        check(!StatePersistence.isValid(overhangingGroup), "a page group reaching past the last column is rejected")
        let traceDirectory = NSTemporaryDirectory() + "mac-overflow-persist-rejected-\(UUID().uuidString)"
        let previousDestination = Trace.destinationOverride
        Trace.destinationOverride = Trace.Destination(directory: traceDirectory, isFixture: true)
        defer {
            Trace.destinationOverride = previousDestination
            try? FileManager.default.removeItem(atPath: traceDirectory)
        }
        let workspaceID = good.monitors[0].workspaces[0].id
        check(
            StatePersistence.rejection(of: emptyColumn)
                == "workspace \(workspaceID) has an empty column or a zero id",
            "a rejected snapshot names the rule it broke"
        )
        _ = StatePersistence.save(emptyColumn, to: path)
        let trace = (try? String(contentsOfFile: traceDirectory + "/trace.log", encoding: .utf8)) ?? ""
        check(
            trace.contains("persist rejected: workspace \(workspaceID) has an empty column"),
            "a rejected save leaves the reason in the trace"
        )
        check(
            !StatePersistence.save(emptyColumn, to: path)
                && !StatePersistence.save(overhangingGroup, to: path),
            "a contradictory layout is never written over the last good state.json"
        )
        check(
            StatePersistence.load(from: path)?.monitors == good.monitors,
            "state.json keeps the last good page layout after a rejected write"
        )

        for (layout, bad) in [("empty column", emptyColumn), ("overhanging page group", overhangingGroup)] {
            if let data = try? JSONEncoder().encode(bad) {
                try? data.write(to: URL(fileURLWithPath: path))
                check(
                    StatePersistence.load(from: path) == nil,
                    "a state.json with an \(layout) is not restored"
                )
            } else {
                check(false, "the \(layout) fixture encodes")
            }
        }

        var shiftable = good
        shiftable.monitors[0].workspaces[0].state.columns = [[10], [11], [12]]
        shiftable.monitors[0].workspaces[0].state.pageGroups = [
            PageGroup(id: 1, firstColumn: 1, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
        ]
        let shifted = StatePersistence.liveFiltered(shiftable, liveIds: [11, 12])
        check(
            shifted.monitors[0].workspaces[0].state.pageGroups.first?.firstColumn == 0
                && StatePersistence.isValid(shifted),
            "live filtering moves a page group left when a column before it dies"
        )
        let emptied = StatePersistence.liveFiltered(good, liveIds: [10])
        check(
            emptied.monitors[0].workspaces[0].state.pageGroups.isEmpty
                && StatePersistence.isValid(emptied),
            "live filtering drops a page group whose column died"
        )
    }

    mutating func persistedPageGroupBoundMustNotOverflow() {
        let monitor = StatePersistence.MonitorSnapshot(
            monitorID: 1,
            activeWorkspaceID: 1,
            workspaces: [
                StatePersistence.WorkspaceSnapshot(
                    id: 1,
                    state: WorkspaceState(columns: [[10], [11]], focused: 10, nextGroupId: 2)
                )
            ]
        )
        let good = StatePersistence.Snapshot(monitors: [monitor])
        let path = NSTemporaryDirectory() + "mac-overflow-group-bound-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        check(StatePersistence.save(good, to: path), "the two-column layout lands in state.json")

        var overflowing = good
        overflowing.monitors[0].workspaces[0].state.pageGroups = [
            PageGroup(id: 1, firstColumn: Int.max, columnShares: [1], rowShares: [[1]])
        ]
        check(
            !StatePersistence.save(overflowing, to: path),
            "a page group whose end column overflows Int is never written"
        )
        check(
            StatePersistence.load(from: path)?.monitors == good.monitors,
            "state.json keeps the last good layout after a rejected overflowing write"
        )
        guard let data = try? JSONEncoder().encode(overflowing) else {
            check(false, "the overflowing group fixture encodes")
            return
        }
        try? data.write(to: URL(fileURLWithPath: path))
        check(
            StatePersistence.load(from: path) == nil,
            "a state.json whose page group end column overflows Int is not restored"
        )

        check(StatePersistence.save(good, to: path), "fixture: the two-column layout lands in state.json again")
        var exhausted = good
        exhausted.monitors[0].workspaces[0].state.pageGroups = [
            PageGroup(id: GroupId.max, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
        ]
        check(!StatePersistence.save(exhausted, to: path),
              "a page group whose id leaves no next id is never written")
        check(StatePersistence.load(from: path)?.monitors == good.monitors,
              "state.json keeps the last good layout after a rejected write")
        guard let exhaustedData = try? JSONEncoder().encode(exhausted) else {
            check(false, "the page group fixture with no next id encodes")
            return
        }
        try? exhaustedData.write(to: URL(fileURLWithPath: path))
        check(StatePersistence.load(from: path) == nil,
              "a state.json whose page group id leaves no next id is not restored")

        let floated: [WindowId] = [10, 11]
        var offGrid = good
        offGrid.monitors[0].workspaces[0] = StatePersistence.WorkspaceSnapshot(
            id: 1,
            state: WorkspaceState(),
            floating: floated.map {
                StatePersistence.FloatingPlacement(id: $0, disposition: .gridOffFloating, frame: Box())
            },
            keptGrid: WorkspaceState(columns: [[10], [11]], pageGroups: [
                PageGroup(id: GroupId.max, firstColumn: 0, columnShares: [0.5, 0.5], rowShares: [[1], [1]])
            ])
        )
        check(StatePersistence.rejection(of: offGrid) != nil,
              "a kept layout whose page group id leaves no next id is refused")
    }

    mutating func floatingWorkspaceFocusSnapshotRoundTrip() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let floating = Self.isolatedRecord(993_130, on: monitor, space: 7, classification: .floatingTracked)
        engine.catalog.register(floating)
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.floating[floating.windowID] = floating.frame
        check(engine.requestFocus(floating.windowID).didApply, "fixture focuses a real workspace-owned floating placement")
        defer { engine.focusController.cancelPendingFocus() }

        let snapshot = engine.snapshotForPersistence()
        check(snapshot.monitors[0].workspaces[0].state.focused == floating.windowID,
              "floating focus is remembered by its workspace")
        check(StatePersistence.isValid(snapshot), "floating workspace focus must not invalidate the entire snapshot")
        let path = NSTemporaryDirectory() + "mac-overflow-floating-focus-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        check(StatePersistence.save(snapshot, to: path), "floating-focused workspace can be saved")
        let restored = StatePersistence.load(from: path)
        check(restored?.monitors == snapshot.monitors && restored?.focusedWindowID == floating.windowID,
              "floating membership, geometry and focus survive the actual save/load boundary")
        let live = StatePersistence.liveFiltered(snapshot, liveIds: [floating.windowID])
        check(StatePersistence.isValid(live) && live.monitors[0].workspaces[0].state.focused == floating.windowID,
              "live filtering preserves a surviving floating focus")
        let dead = StatePersistence.liveFiltered(snapshot, liveIds: [])
        check(StatePersistence.isValid(dead) && dead.monitors[0].workspaces[0].state.focused == nil
              && dead.focusedWindowID == nil,
              "live filtering clears a destroyed floating focus")

        var foreign = snapshot
        foreign.monitors[0].workspaces.append(.init(id: 2, state: WorkspaceState(focused: floating.windowID)))
        check(!StatePersistence.isValid(foreign), "workspace focus cannot name another workspace's floating window")
        var pinned = snapshot
        pinned.monitors[0].pinned = pinned.monitors[0].workspaces[0].floating
        pinned.monitors[0].workspaces[0].floating = []
        check(!StatePersistence.isValid(pinned), "pinned membership cannot authorize workspace-owned focus")
        var page = snapshot
        page.monitors[0].workspaces[0].state.displayedPage = DisplayedPage(anchorWindow: floating.windowID, columnCount: 1)
        check(!StatePersistence.isValid(page), "floating focus cannot serve as a tiled page anchor")
    }

    mutating func inactiveContextSnapshotRules() {
        let visible = StatePersistence.MonitorSnapshot(monitorID: 901, activeWorkspaceID: 1,
            workspaces: [.init(id: 1, state: WorkspaceState(columns: [[1]], focused: 1))],
            displayUUID: "00000000-0000-0000-0000-000000000001", nativeSpaceID: 7,
            windowServerSession: "snapshot-fixture", monitorFrame: Box(width: 1000, height: 800))
        var inactive = visible
        inactive.nativeSpaceID = 9
        inactive.activeWorkspaceID = 4
        inactive.workspaces = [.init(id: 4, state: WorkspaceState(columns: [[2, 3]], focused: 2),
                                    floating: [.init(id: 4, disposition: .userFloating, frame: Box(x: 20, y: 30, width: 400, height: 300))])]
        let snapshot = StatePersistence.Snapshot(monitors: [visible], focusedWindowID: 1, inactiveMonitors: [inactive])
        let path = NSTemporaryDirectory() + "mac-overflow-inactive-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        check(StatePersistence.save(snapshot, to: path), "same display can persist distinct visible and inactive native Spaces")
        check(StatePersistence.load(from: path)?.inactiveMonitors == [inactive], "inactive membership, focus, dispositions and geometry survive save/load")
        var invalid = snapshot
        invalid.inactiveMonitors = [visible]
        check(!StatePersistence.isValid(invalid), "one context cannot be both installed and archived")
        invalid = snapshot
        invalid.inactiveMonitors![0].workspaces[0].state.columns = [[1, 2, 3]]
        check(!StatePersistence.isValid(invalid), "a window cannot have both a visible and an archived owner")
        invalid = snapshot
        invalid.inactiveMonitors![0].windowServerSession = nil
        check(!StatePersistence.isValid(invalid), "dormant ownership requires WindowServer lifetime evidence")
        let filtered = StatePersistence.liveFiltered(snapshot, liveIds: [1, 3, 4])
        check(filtered.inactiveMonitors?[0].workspaces[0].state.columns == [[3]] && StatePersistence.isValid(filtered),
              "positive liveness filtering cleans dormant contexts without invalid focus")

        var legacy = snapshot
        legacy.version = 9
        legacy.inactiveMonitors = nil
        legacy.monitors[0].monitorFrame = nil
        if let data = try? JSONEncoder().encode(legacy), let migrated = StatePersistenceMigration.decode(data) {
            check(migrated.version == StatePersistence.currentVersion && migrated.monitors == legacy.monitors
                  && migrated.inactiveMonitors == nil, "v9 migration preserves existing owner evidence without inventing inactive layouts")
        } else { check(false, "the currently deployed v9 state remains readable") }
    }

    mutating func archivedSnapshotOwnership() {
        let display = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [display])
        engine.spaceOfDisplay = [display.id: 7]
        engine.store.activeWorkspace(for: display.id)?.state = WorkspaceState(columns: [[1]], focused: 1)
        engine.focusedWindowID = 1
        let moved = Self.isolatedRecord(4, on: display, space: 10)
        engine.catalog.register(moved)
        func archive(_ space: Int, _ columns: [[WindowId]], active: Int = 0) {
            let store = WorkspaceStore(monitors: [display])
            store.activeWorkspace(for: display.id)?.state = WorkspaceState(columns: columns, focused: 4)
            let context = WorkspaceStore.MonitorContext(workspaces: store.workspaces(for: display.id),
                                                        activeIndex: active, nextID: 1)
            engine.spaceContexts[.init(monitor: display.id, space: space, uuid: display.uuid)] = .init(
                workspaces: context, monitorFrame: display.frame, focusedWindowID: nil,
                pinnedPlacements: [:], floatingDispositions: [:], region: nil, regionWidth: nil, ownedWindows: [])
        }
        archive(8, [[2]], active: 1)
        archive(9, [[2, 1], [3, 4, 5]])
        archive(10, [[4]])
        let saved = engine.snapshotForPersistence()
        let inactive = saved.inactiveMonitors ?? []
        check(inactive.map(\.nativeSpaceID) == [9, 10], "an archive without an active workspace is skipped")
        let state = inactive.first?.workspaces.first?.state
        check(state?.columns == [[2], [3, 5]] && state?.focused == 2,
              "a skipped archive cannot claim a window, and visible or relocated windows leave the saved layout")
        check(inactive.last?.workspaces.first?.state.columns == [[4]] && saved.focusedWindowID == 1,
              "the current Space tag determines archived ownership without changing visible focus")
        check(StatePersistence.isValid(saved), "filtered archive ownership is safe to restore")
    }

    mutating func workspaceStoreInstall() {
        let store = WorkspaceStore(
            monitors: [MonitorInfo(id: 7, workArea: Box(), frame: Box())]
        )
        check(
            store.install(
                workspaces: [(1, WorkspaceState(), [:], nil)],
                activeID: 1,
                for: 999
            ) == false && store.workspaceIDs(for: 999).isEmpty,
            "install rejects a monitor the store does not own and leaves no ghost context"
        )
        var second = WorkspaceState()
        second.columns = [[20]]
        var third = WorkspaceState()
        third.columns = [[30]]

        check(
            store.install(workspaces: [], activeID: 1, for: 7) == false,
            "install rejects an empty workspace list"
        )
        check(
            store.install(
                workspaces: [
                    (1, WorkspaceState(), [:], nil),
                    (1, WorkspaceState(), [:], nil)
                ],
                activeID: 1,
                for: 7
            ) == false,
            "install rejects duplicate ids"
        )
        check(
            store.install(
                workspaces: [
                    (1, WorkspaceState(), [:], nil),
                    (4, WorkspaceState(), [:], nil)
                ],
                activeID: 4,
                for: 7
            ) == true,
            "install accepts a valid list"
        )
        check(store.workspaceIDs(for: 7) == [1, 4], "installed workspaces are sorted by id")
        check(store.activeWorkspace(for: 7)?.id == 4, "installed active workspace is honored")
        store.selectWorkspace(id: 5, for: 7)
        check(store.workspaceIDs(for: 7) == [1, 4, 5], "new ids continue after installed maximum")

        check(
            store.install(
                workspaces: [
                    (2, second, [30: Box(x: 1, y: 2, width: 3, height: 4)], nil),
                    (3, third, [:], nil)
                ],
                activeID: 2,
                for: 7
            ) == true,
            "reinstall succeeds"
        )
        check(store.workspaceIDs(for: 7) == [2, 3], "reinstall replaces workspace list")
        check(store.workspaces(for: 7)[0].state.columns == [[20]], "reinstall restores columns")
        check(
            store.workspaces(for: 7)[0].floating[30] == Box(x: 1, y: 2, width: 3, height: 4),
            "reinstall restores floating frames"
        )
        check(store.activeWorkspace(for: 7)?.id == 2, "reinstall restores active workspace")

        let kept = WorkspaceState(columns: [[40]], focused: 40)
        check(
            store.install(
                workspaces: [
                    (6, WorkspaceState(focused: 40), [40: Box(x: 5, y: 6, width: 7, height: 8)], kept)
                ],
                activeID: 6,
                for: 7
            ) == true,
            "install accepts a workspace whose grid is off"
        )
        check(
            !store.workspaces(for: 7)[0].grid.isOn
                && store.workspaces(for: 7)[0].grid.kept == kept,
            "install carries the grid and the layout it returns with"
        )
    }

    mutating func restorePlanRules() {
        func placement(
            _ id: WindowId,
            _ disposition: StatePersistence.FloatingDisposition
        ) -> StatePersistence.FloatingPlacement {
            StatePersistence.FloatingPlacement(id: id, disposition: disposition, frame: Box())
        }
        func info(
            _ classification: WindowClass,
            isTiled: Bool = true
        ) -> (classification: WindowClass, isTiled: Bool) {
            (classification, isTiled)
        }

        var state = WorkspaceState()
        state.columns = [[10, 11], [12]]
        var deadColumn = WorkspaceState()
        deadColumn.columns = [[40]]
        let snapshot = StatePersistence.MonitorSnapshot(
            monitorID: 7,
            activeWorkspaceID: 2,
            workspaces: [
                StatePersistence.WorkspaceSnapshot(
                    id: 2,
                    state: state,
                    floating: [
                        placement(20, .userFloating),
                        placement(21, .naturallyFloating),
                        placement(22, .userFloating)
                    ]
                ),
                StatePersistence.WorkspaceSnapshot(id: 3, state: deadColumn, floating: [])
            ],
            pinned: [placement(30, .userFloating), placement(31, .naturallyFloating)]
        )

        let blind = Engine.restorePlan(monitor: snapshot, sighted: false, recordInfo: { _ in nil })
        check(
            blind.workspaces[0].state.columns == [[10, 11], [12]],
            "blind restore keeps columns verbatim"
        )
        check(
            blind.workspaces[1].state.columns == [[40]],
            "blind restore keeps dead-column workspaces too"
        )
        check(blind.workspaces[0].floating.count == 3, "blind restore keeps all floating placements")
        check(blind.pinned.count == 2, "blind restore keeps all pinned placements")
        check(
            blind.deferredModes == [20: .userFloating, 22: .userFloating, 30: .userFloating],
            "blind restore defers every non-nil disposition (nil clears)"
        )

        let catalog: [WindowId: (classification: WindowClass, isTiled: Bool)] = [
            10: info(.tiled),
            11: info(.tiled, isTiled: false),
            12: info(.tiled),
            20: info(.tiled),
            21: info(.floatingTracked, isTiled: false),
            22: info(.unmanaged, isTiled: false),
            30: info(.tiled)
        ]
        let sighted = Engine.restorePlan(monitor: snapshot, sighted: true) { id in catalog[id] }
        check(
            sighted.workspaces[0].state.columns == [[10], [12]],
            "sighted restore drops non-tileable ids from columns"
        )
        check(
            sighted.workspaces[1].state.columns == [],
            "sighted restore drops a fully dead column"
        )
        check(
            sighted.workspaces[0].floating.map(\.id) == [20, 21],
            "sighted restore keeps floatingTracked and tiled-with-disposition, drops unmanaged"
        )
        check(sighted.pinned.map(\.id) == [30], "sighted restore drops pinned without a record")
        check(
            sighted.deferredModes == [20: .userFloating, 30: .userFloating],
            "sighted restore defers kept dispositions (naturallyFloating stays nil)"
        )
    }

    mutating func sightedRestorePruningKeepsStateSaveable() {
        func group(_ firstColumn: Int, _ count: Int) -> PageGroup {
            PageGroup(
                id: 1, firstColumn: firstColumn,
                columnShares: Array(repeating: 1 / Double(count), count: count),
                rowShares: Array(repeating: [1], count: count))
        }

        func restoreThenSave(
            columns: [[WindowId]],
            groups: [PageGroup],
            page: DisplayedPage? = nil,
            focused: WindowId? = nil,
            sighted: Bool = true,
            demoted: WindowId,
            policy: LayoutPolicy = LayoutPolicy()
        ) -> (states: [WorkspaceState], saved: Bool) {
            let monitor = Self.isolatedDisplay(908, x: 102_000)
            var saved = WorkspaceState(columns: columns, focused: focused ?? columns[0][0])
            saved.pageGroups = groups
            saved.displayedPage = page
            saved.nextGroupId = 2
            let monitorSnapshot = StatePersistence.MonitorSnapshot(
                monitorID: monitor.id, activeWorkspaceID: 1,
                workspaces: [.init(id: 1, state: saved)])
            let plan = Engine.restorePlan(
                monitor: monitorSnapshot, sighted: sighted, policy: policy
            ) { id in
                (.tiled, id != demoted)
            }
            let store = WorkspaceStore(monitors: [monitor])
            guard
                store.install(
                    workspaces: plan.workspaces.map {
                        ($0.id, $0.state, $0.floatingFrames, $0.keptGrid)
                    },
                    activeID: monitorSnapshot.activeWorkspaceID,
                    for: monitor.id)
            else { return ([], false) }
            let persisted = StatePersistence.Snapshot(monitors: [
                StatePersistence.MonitorSnapshot(
                    monitorID: monitor.id,
                    activeWorkspaceID: monitorSnapshot.activeWorkspaceID,
                    workspaces: store.workspaces(for: monitor.id).map {
                        .init(id: $0.id, state: $0.state)
                    })
            ])
            let path = NSTemporaryDirectory() + "mac-overflow-restore-groups-\(UUID().uuidString).json"
            defer { try? FileManager.default.removeItem(atPath: path) }
            return (store.workspaces(for: monitor.id).map(\.state), StatePersistence.save(persisted, to: path))
        }

        let overhang = restoreThenSave(
            columns: [[10], [11], [12]], groups: [group(1, 2)], focused: 11, demoted: 11)
        check(
            overhang.saved,
            "the first save after a sighted restore that drops a page group's column is accepted"
        )
        check(
            overhang.states.first?.pageGroups.isEmpty == true,
            "the restore drops the page group its surviving columns cannot hold"
        )
        check(
            overhang.states.first?.columns == [[10], [12]],
            "the restore keeps the columns that survived"
        )
        check(
            overhang.states.first?.focused == 10,
            "the restore moves workspace focus off the window it dropped"
        )

        let survivor = restoreThenSave(
            columns: [[10], [11], [12]], groups: [group(0, 2)],
            page: DisplayedPage(anchorWindow: 10, columnCount: 2), demoted: 12)
        check(
            survivor.saved,
            "a restore that drops a column outside the page group stays saveable"
        )
        check(
            survivor.states.first?.pageGroups.map(\.firstColumn) == [0]
                && survivor.states.first?.displayedPage == DisplayedPage(anchorWindow: 10, columnCount: 2),
            "the restore keeps the page group and displayed page the surviving columns still fit"
        )

        let threeColumns = restoreThenSave(
            columns: [[10], [11], [12], [13]], groups: [group(0, 3)], demoted: 13,
            policy: LayoutPolicy(visibleColumns: 3))
        check(
            threeColumns.states.first?.pageGroups.map(\.columnShares.count) == [3],
            "the restore prunes page groups with the display's own column density"
        )

        let blind = restoreThenSave(
            columns: [[10], [11], [12]], groups: [group(1, 2)], sighted: false, demoted: 11)
        check(
            blind.states.first?.pageGroups.map(\.firstColumn) == [1],
            "a blind restore keeps the page group whose columns it cannot see"
        )
    }

    /// A state.json the build before the grid wrote: version 10, no `keptGrid`, and no
    /// `gridOffFloating` value anywhere.
    mutating func aStateFileFromBeforeTheGridModeRestoresWithTheGridOn() {
        let fixture = #"{"focusedWindowID":11,"lastApplied":[{"box":{"height":750,"width":497,"x":0,"y":0},"id":10}],"monitors":[{"activeWorkspaceID":1,"monitorID":7,"pinned":[],"workspaces":[{"floating":[],"id":1,"state":{"columns":[[10],[11]],"focused":11,"nextGroupId":1,"pageGroups":[],"viewport":0}}]}],"savedAt":1,"version":10}"#
        guard let data = fixture.data(using: .utf8),
            let decoded = StatePersistenceMigration.decode(data)
        else {
            check(false, "a version 10 file from before the grid decodes")
            return
        }
        check(StatePersistence.isValid(decoded), "the pre-grid file is a valid snapshot")
        check(
            decoded.monitors[0].workspaces.allSatisfy { $0.keptGrid == nil },
            "a file that carries no kept layout decodes with every workspace on the grid"
        )

        let monitor = Self.isolatedDisplay(7, x: 0)
        let engine = Self.engineFixture(monitors: [monitor])
        Self.scriptedPlatform(of: engine).session = nil
        engine.activeSpaceID = nil
        engine.spaceOfDisplay = [:]
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let first = Self.isolatedRecord(10, on: monitor, space: 0)
        let second = Self.isolatedRecord(11, on: monitor, space: 0)
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            CatalogScan(
                knownAtScanStart: known, seen: [10, 11], frameUpdates: [:],
                discovered: [first, second], observedAt: CFAbsoluteTimeGetCurrent(),
                offScreen: [], listed: [10, 11])
        }
        check(engine.restore(from: decoded), "the pre-grid file restores into the daemon")
        guard let workspace = engine.store.activeWorkspace(for: monitor.id) else { return }
        check(
            workspace.grid.isOn && workspace.state.columns == [[10], [11]],
            "the workspace comes back on the grid with its columns and its focus"
        )
        check(workspace.state.focused == 11, "the focus the file saved comes back")
        check(
            workspace.floating.isEmpty && first.tilingMode == .tiled && second.tilingMode == .tiled,
            "no window comes back floating because of a grid the file never had"
        )
    }

    mutating func aKeptLayoutThatDisagreesWithItsFloatsIsRejected() {
        func good() -> StatePersistence.Snapshot {
            let workspace = StatePersistence.WorkspaceSnapshot(
                id: 1,
                state: WorkspaceState(focused: 10),
                floating: [
                    .init(
                        id: 10, disposition: .gridOffFloating,
                        frame: Box(x: 0, y: 0, width: 100, height: 100)),
                    .init(
                        id: 11, disposition: .gridOffFloating,
                        frame: Box(x: 100, y: 0, width: 100, height: 100)),
                    .init(
                        id: 12, disposition: .gridOffFloating,
                        frame: Box(x: 200, y: 0, width: 100, height: 100)),
                ],
                keptGrid: WorkspaceState(columns: [[10], [11]], focused: 11)
            )
            return StatePersistence.Snapshot(
                monitors: [.init(monitorID: 7, activeWorkspaceID: 1, workspaces: [workspace])],
                focusedWindowID: 11)
        }
        let valid = good()
        check(
            StatePersistence.rejection(of: valid) == nil,
            "a kept layout that agrees with its floats is accepted")

        var offGridColumn = valid
        offGridColumn.monitors[0].workspaces[0].state.columns = [[99]]
        check(
            StatePersistence.rejection(of: offGridColumn) != nil,
            "a workspace whose grid is off cannot lay out a live column")

        var noFloat = valid
        noFloat.monitors[0].workspaces[0].floating.removeAll { $0.id == 11 }
        check(
            StatePersistence.rejection(of: noFloat)?.contains("11") == true,
            "a kept column whose window does not float is rejected")

        var keptFocus = valid
        keptFocus.monitors[0].workspaces[0].keptGrid?.focused = 12
        check(
            StatePersistence.rejection(of: keptFocus) != nil,
            "a kept focus on a window outside the kept columns is rejected")

        var keptPage = valid
        keptPage.monitors[0].workspaces[0].keptGrid?.displayedPage =
            DisplayedPage(anchorWindow: 12, columnCount: 1)
        check(
            StatePersistence.rejection(of: keptPage) != nil,
            "a kept page anchored outside the kept columns is rejected")

        var emptyColumn = valid
        emptyColumn.monitors[0].workspaces[0].keptGrid?.columns.append([])
        check(
            StatePersistence.rejection(of: emptyColumn) != nil,
            "a kept layout with an empty column is rejected")

        var zeroWindow = valid
        zeroWindow.monitors[0].workspaces[0].keptGrid?.columns.append([0])
        check(
            StatePersistence.rejection(of: zeroWindow)
                == "workspace \(valid.monitors[0].workspaces[0].id) keeps an empty column or a zero id",
            "a kept layout with a zero window id is rejected for that (got \(String(describing: StatePersistence.rejection(of: zeroWindow))))"
        )

        let path = NSTemporaryDirectory() + "wm-grid-kept-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        check(StatePersistence.save(valid, to: path), "the agreeing kept layout lands in state.json")
        let cases: [(String, StatePersistence.Snapshot)] = [
            ("live column", offGridColumn), ("unfloated column", noFloat),
            ("focus", keptFocus), ("page", keptPage), ("empty column", emptyColumn),
        ]
        for (name, snapshot) in cases {
            check(!StatePersistence.save(snapshot, to: path), "a kept \(name) disagreement is never written")
            guard let data = try? JSONEncoder().encode(snapshot) else {
                check(false, "the kept \(name) fixture encodes")
                continue
            }
            try? data.write(to: URL(fileURLWithPath: path))
            check(
                StatePersistence.load(from: path) == nil,
                "a state.json whose kept \(name) disagrees is not restored")
        }
    }

    /// A window floats because a grid is off, so a file that says a window floats for that
    /// reason on a workspace whose grid is on asks the restore for a state the engine forbids.
    mutating func aFileThatFloatsAWindowBecauseOfAGridThatIsOnIsRefused() {
        let onTheGrid = StatePersistence.WorkspaceSnapshot(
            id: 1,
            state: WorkspaceState(columns: [[10]], focused: 10),
            floating: [
                .init(
                    id: 11, disposition: .gridOffFloating,
                    frame: Box(x: 100, y: 0, width: 100, height: 100))
            ]
        )
        let snapshot = StatePersistence.Snapshot(
            monitors: [.init(monitorID: 7, activeWorkspaceID: 1, workspaces: [onTheGrid])],
            focusedWindowID: 10)
        let rejection = StatePersistence.rejection(of: snapshot)
        check(
            rejection?.contains("workspace 1") == true && rejection?.contains("window 11") == true,
            "a file that floats a window because of a grid that is on is refused, naming the window"
        )

        var offTheGrid = onTheGrid
        offTheGrid.state = WorkspaceState(focused: 11)
        offTheGrid.keptGrid = WorkspaceState(columns: [[11]])
        check(
            StatePersistence.rejection(
                of: StatePersistence.Snapshot(
                    monitors: [
                        .init(monitorID: 7, activeWorkspaceID: 1, workspaces: [offTheGrid])
                    ],
                    focusedWindowID: 11)) == nil,
            "the same window on a workspace whose grid is off, with its kept layout and no live column, is accepted"
        )
    }

    /// A click on a free window is the workspace's focus, and the grid can turn off while it is
    /// there. The kept layout has no column for it, so the file keeps the focus on a window its
    /// columns do hold rather than refuse the whole snapshot.
    mutating func aFreeWindowInFocusStillLetsAnOffWorkspaceSaveItsFile() {
        let monitor = Self.isolatedDisplay(994, x: 994_000)
        let engine = Self.engineFixture(monitors: [monitor])
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        let tiled = Self.isolatedRecord(994_001, on: monitor, space: 0)
        let free = Self.isolatedRecord(994_002, on: monitor, space: 0)
        free.tilingMode = .userFloating
        free.frame = Box(x: monitor.frame.x + 300, y: 120, width: 320, height: 240)
        for record in [tiled, free] { engine.catalog.register(record) }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        Model.insert(&workspace.state, tiled.windowID, nil, policy: engine.modelPolicy(on: monitor.id))
        workspace.floating[free.windowID] = free.frame
        check(engine.requestFocus(free.windowID).didApply, "fixture: a free window takes the focus")
        defer { engine.focusController.cancelPendingFocus() }
        check(
            workspace.state.focused == free.windowID,
            "fixture: the workspace remembers the free window it focuses"
        )
        check(
            engine.setGrid(.off, monitorID: monitor.id) == .applied,
            "fixture: the grid of the workspace turns off with a free window in focus"
        )
        check(
            workspace.state.focused == free.windowID,
            "turning the grid off keeps the focus on the free window"
        )
        let snapshot = engine.snapshotForPersistence()
        check(
            StatePersistence.rejection(of: snapshot) == nil,
            "an off workspace focused on a free window is still a valid snapshot"
        )
        check(
            snapshot.monitors.first?.workspaces.first?.keptGrid?.focused == tiled.windowID,
            "the file keeps the kept focus on a window the kept columns hold"
        )
        let path = NSTemporaryDirectory() + "wm-grid-free-focus-\(UUID().uuidString).json"
        defer { try? FileManager.default.removeItem(atPath: path) }
        check(
            StatePersistence.save(snapshot, to: path),
            "and the file lands, so the mode is not lost to a refused save"
        )
    }

    /// A daemon whose state.json cannot be read rebuilds from the windows, and a rebuild knows
    /// no grid: every window is a column of a workspace that is on it.
    mutating func afterARestartAnOffWorkspaceComesBackWithItsGridOnWhenTheFileCouldNotBeRead() {
        let monitor = Self.isolatedDisplay(909, x: 103_000)
        let ids: [WindowId] = [909_001, 909_002]
        let records = ids.map { Self.isolatedRecord($0, on: monitor, space: 0) }
        let previous = StatePersistence.testPathOverride
        let path = NSTemporaryDirectory() + "wm-grid-corrupt-\(UUID().uuidString).json"
        StatePersistence.testPathOverride = path
        defer {
            StatePersistence.testPathOverride = previous
            try? FileManager.default.removeItem(atPath: path)
        }
        try? Data("{ not a snapshot".utf8).write(to: URL(fileURLWithPath: path))
        check(StatePersistence.load() == nil, "a state file that does not decode is not restored")

        let engine = Self.engineFixture(monitors: [monitor])
        Self.scriptedPlatform(of: engine).session = nil
        engine.activeSpaceID = nil
        engine.spaceOfDisplay = [:]
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        SelfTest.scriptedPlatform(of: engine).readScan = { known, _ in
            CatalogScan(
                knownAtScanStart: known, seen: Set(ids), frameUpdates: [:],
                discovered: records, observedAt: CFAbsoluteTimeGetCurrent(),
                offScreen: [], listed: Set(ids))
        }
        check(
            engine.restoreOrRebuild() == false,
            "a daemon with an unreadable state file rebuilds from the windows")
        guard let workspace = engine.store.activeWorkspace(for: monitor.id) else { return }
        check(
            workspace.grid.isOn,
            "the rebuilt workspace is on the grid, since the file that said off is gone")
        check(
            workspace.state.columns.count == 1 && Set(workspace.state.columns[0]) == Set(ids),
            "the windows come back as columns of the layout"
        )
        check(
            workspace.floating.isEmpty && records.allSatisfy { $0.tilingMode == .tiled },
            "no rebuilt window says it floated or waits free"
        )
        check(
            engine.snapshotForPersistence().monitors.first?.workspaces.first?.keptGrid == nil,
            "the rebuilt state saves on the grid, with no kept layout"
        )
    }
}

private enum LegacySnapshotFixtures {
    struct Fixture {
        var name: String
        var json: String
        var expected: StatePersistence.FloatingDisposition
        var panelWidth: Double?

        init(
            name: String,
            json: String,
            expected: StatePersistence.FloatingDisposition,
            panelWidth: Double? = nil
        ) {
            self.name = name
            self.json = json
            self.expected = expected
            self.panelWidth = panelWidth
        }
    }

    private static let baseMonitor = #""monitors":[{"monitorID":7,"activeWorkspaceID":1,"workspaces":[{"id":1,"state":{"columns":[[10]],"viewport":0,"focused":10,"displayedPage":null,"pageGroups":[],"nextGroupId":1},"floating":[{"id":30,"box":{"x":10,"y":10,"width":100,"height":100}}]}]}]"#
    private static let v5Monitor = #""monitors":[{"monitorID":7,"activeWorkspaceID":1,"pinned":[],"workspaces":[{"id":1,"state":{"columns":[[10]],"viewport":0,"focused":10,"displayedPage":null,"pageGroups":[],"nextGroupId":1},"floating":[{"id":30,"disposition":"userFloating","frame":{"x":10,"y":10,"width":100,"height":100}}]}]}]"#
    private static let v5MonitorWithPanelWidth = #""monitors":[{"monitorID":7,"activeWorkspaceID":1,"pinned":[],"panelWidth":380,"workspaces":[{"id":1,"state":{"columns":[[10]],"viewport":0,"focused":10,"displayedPage":null,"pageGroups":[],"nextGroupId":1},"floating":[{"id":30,"disposition":"naturallyFloating","frame":{"x":10,"y":10,"width":100,"height":100}}]}]}]"#
    private static let common = #""savedAt":1,"lastApplied":[],"focusedWindowID":10"#

    static let all: [Fixture] = [
        Fixture(
            name: "v1",
            json: "{\(baseMonitor),\(common),\"version\":1,\"assignments\":[{\"id\":10,\"monitorID\":7,\"workspaceID\":1}],\"floatingAssignments\":[{\"id\":30,\"monitorID\":7,\"workspaceID\":1}]}",
            expected: .writeFailureFloating
        ),
        Fixture(
            name: "v2",
            json: "{\(baseMonitor),\(common),\"version\":2,\"assignments\":[{\"id\":10,\"monitorID\":7,\"workspaceID\":1}],\"floatingAssignments\":[{\"id\":30,\"monitorID\":7,\"workspaceID\":1}],\"tilingModes\":[{\"id\":30,\"mode\":\"userFloating\"}]}",
            expected: .userFloating
        ),
        Fixture(
            name: "v3",
            json: "{\(baseMonitor),\(common),\"version\":3,\"assignments\":[{\"id\":10,\"monitorID\":7,\"workspaceID\":1}],\"floatingAssignments\":[{\"id\":30,\"monitorID\":7,\"workspaceID\":1,\"disposition\":\"userFloating\"}]}",
            expected: .userFloating
        ),
        Fixture(
            name: "v4",
            json: "{\(baseMonitor),\(common),\"version\":4,\"placements\":[{\"id\":10,\"monitorID\":7,\"workspaceID\":1,\"disposition\":\"tiled\"},{\"id\":30,\"monitorID\":7,\"workspaceID\":1,\"disposition\":\"userFloating\"}]}",
            expected: .userFloating
        ),
        Fixture(
            name: "v5",
            json: "{\(v5Monitor),\(common),\"version\":5}",
            expected: .userFloating
        ),
        Fixture(name: "v6", json: "{\(v5Monitor),\(common),\"version\":6}", expected: .userFloating),
        Fixture(name: "v7", json: "{\(v5Monitor),\(common),\"version\":7}", expected: .userFloating),
        Fixture(name: "v8", json: "{\(v5Monitor),\(common),\"version\":8}", expected: .userFloating),
        Fixture(
            name: "v5-with-panel-width",
            json: "{\(v5MonitorWithPanelWidth),\(common),\"version\":5}",
            expected: .naturallyFloating,
            panelWidth: 380
        ),
    ]
}

extension SelfTest {
    mutating func aShutdownRestoreArchivesTheWindowsOfTheOwnersDisplayAlone() {
        // The Space contexts of every display keep what the owner archived on that display. The
        // shutdown restore of one display must not write the windows archived on another.
        let a = MonitorInfo(
            id: 921, workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let b = MonitorInfo(
            id: 922, workArea: Box(x: 1000, y: 0, width: 1000, height: 800),
            frame: Box(x: 1000, y: 0, width: 1000, height: 800)
        )
        let fixture = RegionKernelFixture(monitors: [a, b])
        let engine = fixture.engine
        let regionFrame = Box(x: 700, y: 0, width: 300, height: 800)
        guard Self.claimScriptedRegion(engine, monitor: a.id, width: 300, windows: [700], frame: regionFrame) != nil else {
            check(false, "fixture: the region is claimed")
            return
        }
        func archived(_ id: Int, pid: pid_t) {
            let record = WindowRecord(
                windowID: WindowId(id), pid: pid, ownerName: "archived", title: "", classification: .tiled,
                frame: Box(x: 10, y: 10, width: 200, height: 200), createdAt: CFAbsoluteTimeGetCurrent() - 10
            )
            engine.catalog.register(record)
        }
        archived(701, pid: 995_001)
        archived(702, pid: 995_002)
        func box(_ windows: [WindowId], on monitor: MonitorInfo) -> Engine.SpaceContextBox {
            Engine.SpaceContextBox(
                workspaces: engine.store.snapshotContext(for: monitor.id), monitorFrame: monitor.frame,
                focusedWindowID: nil, pinnedPlacements: [:], floatingDispositions: [:],
                region: ScriptedRegion.contextState(windows: windows), regionWidth: nil, ownedWindows: []
            )
        }
        engine.spaceContexts[Engine.SpaceContextKey(monitor: a.id, space: 40)] = box([701], on: a)
        engine.spaceContexts[Engine.SpaceContextKey(monitor: b.id, space: 40)] = box([702], on: b)
        engine.captureRegionRestoration()
        engine.shutdownRestore()
        check(engine.lastApplied[701] == regionFrame,
              "a window archived on the owner's display takes the region's frame (got \(String(describing: engine.lastApplied[701])))")
        check(engine.lastApplied[702] == nil,
              "a window archived on another display is left alone (got \(String(describing: engine.lastApplied[702])))")
    }
}

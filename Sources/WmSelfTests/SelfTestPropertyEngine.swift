import AppKit
import Foundation
import WmCore
import WmKernel

enum ListingShape: Equatable, CustomStringConvertible {
    case full
    case partial(Set<WindowId>)
    case blind

    var description: String {
        switch self {
        case .full: return "full"
        case let .partial(ids): return "partial(\(ids.sorted()))"
        case .blind: return "blind"
        }
    }
}

enum EngineOp: Equatable, CustomStringConvertible {
    case created(WindowId)
    case destroyed(WindowId)
    case focus(WindowId)
    case moveWindow(Int)
    case switchWorkspace(monitor: MonitorId, index: Int)
    case moveToWorkspace(WindowId, workspaceID: Int)
    case overviewDrop(WindowId, workspaceID: Int, point: Point)
    case setColumns(monitor: MonitorId, count: Int)
    case scanTick(ListingShape)
    case displayDetach(MonitorId)
    case displayAttach(Int)
    case minimize(WindowId, Bool)

    var description: String {
        switch self {
        case let .created(id): return "created(\(id))"
        case let .destroyed(id): return "destroyed(\(id))"
        case let .focus(id): return "focus(\(id))"
        case let .moveWindow(direction): return "moveWindow(\(direction))"
        case let .switchWorkspace(monitor, index):
            return "switchWorkspace(\(monitor), \(index))"
        case let .moveToWorkspace(id, workspace):
            return "moveToWorkspace(\(id), \(workspace))"
        case let .overviewDrop(id, workspace, point):
            return "overviewDrop(\(id), \(workspace), \(Int(point.x)),\(Int(point.y)))"
        case let .setColumns(monitor, count):
            return "setColumns(\(monitor), \(count))"
        case let .scanTick(shape): return "scanTick(\(shape))"
        case let .displayAttach(index): return "displayAttach(\(index))"
        case let .displayDetach(monitor): return "displayDetach(\(monitor))"
        case let .minimize(id, on): return "minimize(\(id), \(on))"
        }
    }
}

struct FixtureState {
    var monitors: [MonitorInfo]
    var live: Set<WindowId> = []
    var offScreen: Set<WindowId> = []
    var dead: Set<WindowId> = []
    var listing: ListingShape = .full
    var nextID: WindowId
    var pids: Set<pid_t> = []
}

final class FixtureWorld {
    let seed: UInt64
    let basePID: Int
    let spaceID = 7
    private let lock = NSLock()
    private var current: FixtureState

    static func pidBase(_ seed: UInt64) -> Int {
        1_500_000 + Int(UInt16(truncatingIfNeeded: seed)) * 4096
    }

    init(seed: UInt64) {
        self.seed = seed
        basePID = Self.pidBase(seed)
        current = FixtureState(
            monitors: [Self.display(seed, 0), Self.display(seed, 1)],
            nextID: WindowId(basePID + 100))
    }

    func state() -> FixtureState {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    @discardableResult func update<R>(_ body: (inout FixtureState) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&current)
    }

    static func display(_ seed: UInt64, _ index: Int) -> MonitorInfo {
        let id = MonitorId(940_000 + UInt32(UInt16(truncatingIfNeeded: seed)) * 10 + UInt32(index))
        let frame = Box(
            x: Double(index) * 1200, y: 0, width: 1200, height: 800)
        return MonitorInfo(id: id, workArea: frame, frame: frame)
    }

    static func point(_ id: MonitorId) -> Point {
        Point(x: Double(id % 2) * 1200 + 20, y: 20)
    }

    func allocate() -> WindowId {
        update { state in
            defer { state.nextID += 1 }
            return state.nextID
        }
    }

    func pid(for id: WindowId) -> pid_t {
        pid_t(basePID + Int(id % 256))
    }

    func draft(_ id: WindowId) -> NewWindowDraft {
        let pid = pid(for: id)
        let monitor = update { state -> MonitorInfo in
            state.pids.insert(pid)
            return state.monitors.first ?? Self.display(seed, 0)
        }
        return NewWindowDraft(
            windowID: id,
            pid: pid,
            ownerName: "Property fixture",
            title: "window \(id)",
            classification: .tiled,
            frame: Box(
                x: monitor.workArea.x + 40 + Double(id % 5) * 10, y: 80,
                width: 300, height: 300)
        )
    }

    func snapshot(for id: WindowId) -> CGWindowSnapshot? {
        Self.snapshot(state(), id: id, pid: pid(for: id))
    }

    private static func snapshot(
        _ state: FixtureState, id: WindowId, pid: pid_t
    ) -> CGWindowSnapshot? {
        guard state.live.contains(id), !state.dead.contains(id), !state.monitors.isEmpty
        else { return nil }
        let monitor = state.monitors[Int(id % UInt64(state.monitors.count))]
        let hidden: Int
        if case let .partial(ids) = state.listing, ids.contains(id) {
            hidden = 1
        } else {
            hidden = 0
        }
        return CGWindowSnapshot(
            id: id,
            pid: pid,
            layer: hidden,
            ownerName: "Property fixture",
            bounds: Box(
                x: monitor.workArea.x + 40 + Double(id % 5) * 10, y: 80,
                width: 300, height: 300),
            onScreen: !state.offScreen.contains(id)
        )
    }

    func windowList(known: Set<WindowId>) -> [CGWindowSnapshot]? {
        let state = self.state()
        if case .blind = state.listing { return nil }
        return known.union(state.live).sorted().compactMap {
            Self.snapshot(state, id: $0, pid: pid(for: $0))
        }
    }

    func frames(_ ids: Set<WindowId>) -> [WindowId: Box] {
        let state = self.state()
        var result: [WindowId: Box] = [:]
        for id in ids {
            let pid = pid(for: id)
            if let frame = Self.snapshot(state, id: id, pid: pid)?.bounds { result[id] = frame }
        }
        return result
    }

    func spaceSnapshot() -> SpaceSight.Snapshot {
        let state = self.state()
        return SpaceSight.Snapshot(
            displays: Dictionary(
                uniqueKeysWithValues: state.monitors.map {
                    ($0.id, SpaceSight.DisplaySpace(id: spaceID, isUserSpace: true))
                }),
            focusedSpace: spaceID,
            separateSpaces: false)
    }

    func detach(_ monitor: MonitorId) {
        update { $0.monitors.removeAll { $0.id == monitor } }
    }
}

enum EngineRun {
    static let seeds: [UInt64] = [1, 2, 3, 4, 5, 6, .max]

    static func ops(seed: UInt64, count: Int) -> [EngineOp] {
        var rng = SplitMix64(seed: seed)
        let base = WindowId(FixtureWorld.pidBase(seed) + 100)
        var live: [WindowId] = [base, base + 1, base + 2]
        var all: [WindowId] = live
        let displays = [FixtureWorld.display(seed, 0).id, FixtureWorld.display(seed, 1).id]
        var monitors = displays
        var next = base + 100
        var workspaces: [MonitorId: Int] = [monitors[0]: 2, monitors[1]: 1]
        var result: [EngineOp] = []
        for _ in 0..<count {
            var choices: [EngineOp] = [
                .created(next),
                .scanTick(.full),
                .setColumns(monitor: monitors[0], count: rng.int(4) + 1),
            ]
            if !live.isEmpty {
                let id = rng.pick(live)
                choices.append(.focus(id))
                choices.append(.moveWindow(rng.chance(1, of: 2) ? 1 : -1))
                choices.append(.minimize(id, rng.chance(1, of: 3)))
            }
            if let monitor = monitors.first(where: { (workspaces[$0] ?? 1) > 1 }) {
                choices.append(.switchWorkspace(monitor: monitor, index: rng.int(2)))
            }
            if live.count >= 2, let monitor = monitors.first {
                let id = rng.pick(live)
                choices.append(
                    .moveToWorkspace(id, workspaceID: rng.chance(1, of: 2) ? 1 : 2))
                choices.append(
                    .overviewDrop(
                        id, workspaceID: rng.chance(1, of: 2) ? 0 : 1,
                        point: FixtureWorld.point(monitor)))
            }
            if monitors.count > 1 {
                choices.append(.displayDetach(rng.pick(monitors)))
            } else if let missing = displays.firstIndex(where: { !monitors.contains($0) }) {
                choices.append(.displayAttach(missing))
            }
            let pool = live.isEmpty ? all : live
            switch rng.int(100) {
            case 0..<20 where !pool.isEmpty:
                choices.append(.scanTick(.partial([rng.pick(pool)])))
            case 20..<30:
                choices.append(.scanTick(.blind))
            default:
                break
            }
            if let id = live.first, rng.chance(1, of: 6) {
                choices.append(.destroyed(id))
            }
            let op = rng.pick(choices)
            result.append(op)
            switch op {
            case let .created(id):
                live.append(id)
                all.append(id)
                next = id + 1
            case let .destroyed(id):
                live.removeAll { $0 == id }
            case let .moveToWorkspace(_, workspaceID):
                if let monitor = monitors.first {
                    workspaces[monitor] = max(workspaces[monitor] ?? 1, workspaceID)
                }
            case let .displayAttach(index):
                monitors.append(displays[index])
                workspaces[displays[index]] = 1
            case let .displayDetach(monitor):
                monitors.removeAll { $0 == monitor }
                workspaces[monitor] = nil
            default:
                break
            }
        }
        return result
    }

    static func replay(seed: UInt64, _ ops: [EngineOp]) -> (reason: String?, step: Int) {
        let world = FixtureWorld(seed: seed)
        var config = Config()
        config.animationDurationMs = 0
        let platform = ScriptedPlatform()
        platform.monitorList = world.state().monitors
        let engine = Engine(
            ports: KernelPorts(
                platform: platform, writer: ScriptedWriter(), pictures: ScriptedPictures(),
                watch: ScriptedWatch()),
            config: config, clock: { 1_000 })
        platform.listKnownWindows { world.windowList(known: $0) }
        engine.stateWriter = StateWriter { _ in true }
        SelfTest.scriptedPlatform(of: engine).title = { _ in nil }
        SelfTest.scriptedPlatform(of: engine).nativeFullscreen = { _ in false }
        platform.spaces = { _ in world.spaceSnapshot() }
        platform.info = { world.snapshot(for: $0) }
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        SelfTest.scriptedWriter(of: engine).frames = { world.frames($0) }
        platform.runningApplication = { _ in true }

        func finish(_ reason: String?, _ step: Int) -> (String?, Int) {
            let pids = world.state().pids
            EngineRun.releaseLanes(pids, of: engine)
            #if DEBUG
            if pids.contains(where: ApplicationLane.isLive) {
                return ("invariant=liveLane", step)
            }
            #endif
            return (reason, step)
        }

        for _ in 0..<3 {
            let id = world.allocate()
            world.update { $0.live.insert(id) }
            engine.windowCreated(id, draft: world.draft(id))
        }
        if let monitor = world.state().monitors.first,
            let second = engine.store.ensureWorkspace(id: 2, for: monitor.id),
            let active = engine.store.activeWorkspace(for: monitor.id),
            let id = active.state.columns.last?.last
        {
            Model.remove(&active.state, id, policy: engine.modelPolicy(on: monitor.id))
            active.state.focused = active.state.columns.first?.first
            if second !== active {
                second.state.columns = [[id]]
                second.state.focused = id
            }
        }
        if let first = engine.audit().first {
            return finish("invariant=\(first.description)", -1)
        }

        for (index, op) in ops.enumerated() {
            apply(op, world, engine)
            if let first = engine.audit().first {
                return finish("invariant=\(first.description)", index)
            }
        }
        return finish(nil, -1)
    }

    static func releaseLanes(_ pids: Set<pid_t>, of engine: Engine) {
        engine.focusController.hopQueue.sync {}
        for pid in pids { ApplicationLane.retire(pid: pid) }
    }

    static func apply(_ op: EngineOp, _ world: FixtureWorld, _ engine: Engine) {
        switch op {
        case let .created(id):
            world.update { $0.live.insert(id) }
            engine.windowCreated(id, draft: world.draft(id))
        case let .destroyed(id):
            world.update { state in
                state.live.remove(id)
                state.dead.insert(id)
            }
            engine.windowDestroyedNow(id)
        case let .focus(id):
            _ = engine.focusWindow(id)
        case let .moveWindow(direction):
            engine.moveWindow(direction: direction > 0 ? .right : .left)
        case let .switchWorkspace(monitor, index):
            _ = engine.switchWorkspace(monitorID: monitor, toIndex: index)
        case let .moveToWorkspace(id, workspaceID):
            _ = engine.focusWindow(id)
            _ = engine.moveNodeToWorkspace(target: .id(workspaceID), follow: false)
        case let .overviewDrop(id, index, point):
            guard let monitor = world.state().monitors.first,
                let workspace = engine.store.workspaces(for: monitor.id).dropFirst(index).first
            else { return }
            _ = engine.overviewDrop(
                id: id,
                into: WorkspaceAddress(monitor: monitor.id, workspaceID: workspace.id),
                contentPoint: point)
        case let .setColumns(monitor, count):
            _ = engine.setColumns(.count(count), monitorID: monitor)
        case let .scanTick(shape):
            world.update { $0.listing = shape }
            engine.fullReconcile()
            world.update { $0.listing = .full }
        case let .displayAttach(index):
            let display = FixtureWorld.display(world.seed, index)
            guard !world.state().monitors.contains(where: { $0.id == display.id }) else { return }
            world.update { $0.monitors.append(display) }
            _ = engine.updateDisplayContexts(to: world.state().monitors)
        case let .displayDetach(monitor):
            guard world.state().monitors.count > 1 else { return }
            world.detach(monitor)
            _ = engine.updateDisplayContexts(to: world.state().monitors)
        case let .minimize(id, on):
            world.update { state in
                if on { state.offScreen.insert(id) } else { state.offScreen.remove(id) }
            }
            engine.tell(on ? .minimized(id) : .deminiaturized(id))
        }
    }
}

extension SelfTest {
    mutating func engineProperty() {
        let source = FixtureWorld.display(1, 0).id
        let graft = EngineRun.replay(seed: 1, [
            .created(WindowId(FixtureWorld.pidBase(1) + 200)),
            .setColumns(monitor: source, count: 3),
            .displayDetach(source),
        ])
        check(graft.reason == nil, "detaching a three-column display adapts each page to the survivor: \(graft.reason ?? "")")
        let failures = PropertyDriver.run(
            "engine",
            count: 60,
            seeds: EngineRun.seeds,
            generate: { seed, count in EngineRun.ops(seed: seed, count: count) },
            describe: \.description,
            replay: { seed, ops in EngineRun.replay(seed: seed, ops) }
        )
        for failure in failures {
            check(false, "\n" + failure)
        }
        if failures.isEmpty {
            check(true, "the engine property suite found no invariant violation")
        }
    }

    mutating func fixtureScanHandsTheKnownSetToItsList() {
        let monitor = SelfTest.isolatedDisplay(401, x: 0)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let record = SelfTest.record(
            windowID: 701, pid: 7_001, ownerName: "fixture", title: "", classification: .tiled,
            frame: Box(x: 0, y: 0, width: 400, height: 300))
        engine.catalog.register(record)
        let platform = ScriptedPlatform()
        var handed: [Set<WindowId>] = []
        platform.listKnownWindows { known in
            handed.append(known)
            return nil
        }
        let other = WindowId(702)
        _ = platform.scanWindows(known: [record.windowID, other], frames: [:], floating: [])
        check(
            handed.last == [record.windowID, other],
            "the fixture's list is handed the known set of the scan, so nothing of the engine is read on the scan queue (\(handed.last.map { "\($0.count)" } ?? "nil") of 2)"
        )
    }

    mutating func fixtureScansReadASnapshot() {
        let world = FixtureWorld(seed: 1)
        for _ in 0..<3 {
            let id = world.allocate()
            world.update { $0.live.insert(id) }
        }
        let known = world.state().live
        let ready = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)
        let stop = SelfTestCounter()
        let reads = SelfTestCounter()
        let seen = SelfTestCounter()
        let broken = SelfTestCounter()
        let readers = (0..<4).map { _ in
            Thread {
                var announced = false
                while stop.value == 0 {
                    guard let windows = world.windowList(known: known) else { continue }
                    _ = world.frames(known)
                    _ = world.spaceSnapshot()
                    if let probe = known.first { _ = world.snapshot(for: probe) }
                    if zip(windows, windows.dropFirst()).allSatisfy({ $0.id < $1.id }) {
                        reads.next()
                    } else {
                        broken.next()
                    }
                    if windows.contains(where: { !known.contains($0.id) }) { seen.next() }
                    if !announced {
                        announced = true
                        ready.signal()
                    }
                }
                done.signal()
            }
        }
        for thread in readers { thread.start() }
        for _ in readers { _ = ready.wait(timeout: .now() + 5) }
        let deadline = Date().addingTimeInterval(2)
        var rounds = 0
        repeat {
            let id = world.allocate()
            _ = world.draft(id)
            world.update { $0.live.insert(id) }
            world.update { $0.offScreen.insert(id) }
            world.update { $0.listing = .partial([id]) }
            world.update { $0.listing = .blind }
            world.update { $0.listing = .full }
            world.update { state in
                state.live.remove(id)
                state.dead.insert(id)
            }
            world.update { state in
                state.dead.remove(id)
                state.offScreen.remove(id)
            }
            rounds += 1
        } while rounds < 24 || (seen.value == 0 && Date() < deadline)
        stop.next()
        for _ in readers { _ = done.wait(timeout: .now() + 5) }
        check(reads.value > 0 && broken.value == 0,
              "fixture: every scan and probe reads one snapshot while the world changes")
        check(seen.value > 0, "fixture: readers were scanning while the writer changed the world")
    }

    #if DEBUG
    mutating func teardownRetiresTheLaneAFocusInFlightCreates() {
        let engine = Self.isolatedEngine(config: Config())
        let controller = engine.focusController
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        Self.scriptedPlatform(of: engine).runningApplication = { _ in entered.signal(); resume.wait(); return true }
        defer {
            controller.cancelPendingFocus()
            controller.hopQueue.sync {}
        }
        let pid: pid_t = 1_700_011
        let record = Self.isolatedRecord(WindowId(1_700_111), on: Self.isolatedDisplay(1_700_012, x: 100_000),
                                         space: 7, pid: pid)
        let reached = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        controller.focusAsync(record, raise: false)
        Thread.detachNewThread {
            reached.signal()
            EngineRun.releaseLanes([pid], of: engine)
            finished.signal()
        }
        check(reached.wait(timeout: .now() + 2) == .success && entered.wait(timeout: .now() + 2) == .success,
              "fixture: the queued focus is inside its liveness probe while the teardown starts")
        resume.signal()
        check(finished.wait(timeout: .now() + 2) == .success, "fixture: the teardown returned")
        controller.hopQueue.sync {}
        check(!ApplicationLane.isLive(pid: pid), "the lane a focus in flight creates is retired after the queue drains")
    }
    #endif
}

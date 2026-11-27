@testable import OverflowKit
import AppKit
import Foundation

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
        case let .displayDetach(monitor): return "displayDetach(\(monitor))"
        case let .minimize(id, on): return "minimize(\(id), \(on))"
        }
    }
}

final class FixtureWorld {
    let seed: UInt64
    var monitors: [MonitorInfo]
    var live: Set<WindowId> = []
    var offScreen: Set<WindowId> = []
    var dead: Set<WindowId> = []
    var listing: ListingShape = .full
    var nextID: WindowId
    var pids: Set<pid_t> = []
    let basePID: Int
    let spaceID = 7

    init(seed: UInt64) {
        self.seed = seed
        basePID = 1_500_000 + Int(seed) * 4096
        nextID = WindowId(basePID + 100)
        monitors = [Self.display(seed, 0), Self.display(seed, 1)]
    }

    static func display(_ seed: UInt64, _ index: Int) -> MonitorInfo {
        let id = MonitorId(940_000 + UInt32(seed) * 10 + UInt32(index))
        let frame = Box(
            x: Double(index) * 1200, y: 0, width: 1200, height: 800)
        return MonitorInfo(id: id, workArea: frame, frame: frame)
    }

    static func point(_ id: MonitorId) -> Point {
        Point(x: Double(id % 2) * 1200 + 20, y: 20)
    }

    func allocate() -> WindowId {
        let id = nextID
        nextID += 1
        return id
    }

    func pid(for id: WindowId) -> pid_t {
        pid_t(basePID + Int(id % 256))
    }

    func draft(_ id: WindowId) -> NewWindowDraft {
        let monitor = monitors.first ?? Self.display(seed, 0)
        let pid = pid(for: id)
        let element = AXUIElementCreateApplication(pid)
        pids.insert(pid)
        return NewWindowDraft(
            windowID: id,
            pid: pid,
            element: element,
            appElement: element,
            ownerName: "Property fixture",
            title: "window \(id)",
            classification: .tiled,
            frame: Box(
                x: monitor.workArea.x + 40 + Double(id % 5) * 10, y: 80,
                width: 300, height: 300)
        )
    }

    func snapshot(for id: WindowId) -> AXKernel.CGWindowSnapshot? {
        guard live.contains(id), !dead.contains(id), !monitors.isEmpty else { return nil }
        let monitor = monitors[Int(id % UInt64(monitors.count))]
        let hidden: Int
        if case let .partial(ids) = listing, ids.contains(id) {
            hidden = 1
        } else {
            hidden = 0
        }
        return AXKernel.CGWindowSnapshot(
            id: id,
            pid: pid(for: id),
            layer: hidden,
            ownerName: "Property fixture",
            bounds: Box(
                x: monitor.workArea.x + 40 + Double(id % 5) * 10, y: 80,
                width: 300, height: 300),
            onScreen: !offScreen.contains(id)
        )
    }

    func windowList(known: Set<WindowId>) -> [AXKernel.CGWindowSnapshot]? {
        if case .blind = listing { return nil }
        return known.union(live).sorted().compactMap { snapshot(for: $0) }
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
            focusedSpace: spaceID,
            separateSpaces: false)
    }

    func detach(_ monitor: MonitorId) {
        monitors.removeAll { $0.id == monitor }
    }
}

enum EngineRun {
    static let seeds: [UInt64] = [1, 2, 3, 4, 5, 6]

    static func ops(seed: UInt64, count: Int) -> [EngineOp] {
        var rng = SplitMix64(seed: seed)
        let base = WindowId(1_500_000 + Int(seed) * 4096 + 100)
        var live: [WindowId] = [base, base + 1, base + 2]
        var all: [WindowId] = live
        var monitors = [FixtureWorld.display(seed, 0).id, FixtureWorld.display(seed, 1).id]
        var next = WindowId(1_500_000 + Int(seed) * 4096 + 200)
        var workspaces: [MonitorId: Int] = [monitors[0]: 2, monitors[1]: 1]
        var result: [EngineOp] = []
        for _ in 0..<count {
            var choices: [EngineOp] = [
                .created(next),
                .scanTick(.full),
                .setColumns(monitor: monitors.first ?? monitors[0], count: rng.int(4) + 1),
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
        let previousApply = FocusController.apply
        let previousLiveness = FocusController.livenessCheck
        let previousBlind = SessionSight.blindOverride
        let world = FixtureWorld(seed: seed)
        var config = Config()
        config.animationDurationMs = 0
        let engine = Engine(
            config: config, monitors: world.monitors, clock: { 1_000 },
            windowList: { world.windowList(known: $0) },
            appIsRunning: { _ in false })
        engine.stateWriter = StateWriter { _ in true }
        engine.readPointerLocation = { nil }
        engine.readTitle = { _, _ in nil }
        engine.readNativeFullscreen = { _ in false }
        engine.readSpaceSnapshot = { _ in world.spaceSnapshot() }
        engine.livenessProbe = { world.dead.contains($0) ? nil : world.snapshot(for: $0) }
        engine.applier.onWrite = { _, _, _ in true }
        engine.applier.probeFrames = { world.frames($0) }
        FocusController.apply = { _, _ in }
        FocusController.livenessCheck = { _ in true }
        SessionSight.blindOverride = false

        func finish(_ reason: String?, _ step: Int) -> (String?, Int) {
            EngineRun.releaseLanes(world.pids)
            FocusController.apply = previousApply
            FocusController.livenessCheck = previousLiveness
            SessionSight.blindOverride = previousBlind
            #if DEBUG
            if world.pids.contains(where: AXKernel.hasLiveLane) {
                return ("invariant=liveLane", step)
            }
            #endif
            return (reason, step)
        }

        for _ in 0..<3 {
            let id = world.allocate()
            world.live.insert(id)
            engine.windowCreated(id, draft: world.draft(id))
        }
        if let monitor = world.monitors.first,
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

    static func releaseLanes(_ pids: Set<pid_t>) {
        AXKernel.queue.sync {}
        for pid in pids { AXKernel.retireLane(for: pid) }
    }

    static func apply(_ op: EngineOp, _ world: FixtureWorld, _ engine: Engine) {
        switch op {
        case let .created(id):
            world.live.insert(id)
            engine.windowCreated(id, draft: world.draft(id))
        case let .destroyed(id):
            world.live.remove(id)
            world.dead.insert(id)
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
            guard let monitor = world.monitors.first,
                let workspace = engine.store.workspaces(for: monitor.id).dropFirst(index).first
            else { return }
            _ = engine.overviewDrop(
                id: id,
                into: WorkspaceAddress(monitor: monitor.id, workspaceID: workspace.id),
                contentPoint: point)
        case let .setColumns(monitor, count):
            _ = engine.setColumns(.count(count), monitorID: monitor)
        case let .scanTick(shape):
            world.listing = shape
            engine.fullReconcile()
            world.listing = .full
        case let .displayDetach(monitor):
            guard world.monitors.count > 1 else { return }
            world.detach(monitor)
            _ = engine.updateDisplayContexts(to: world.monitors)
        case let .minimize(id, on):
            if on { world.offScreen.insert(id) } else { world.offScreen.remove(id) }
            engine.handle(on ? .minimized(id) : .deminiaturized(id))
        }
    }
}

extension SelfTest {
    mutating func engineProperty() {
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

    #if DEBUG
    mutating func teardownRetiresTheLaneAFocusInFlightCreates() {
        let previousApply = FocusController.apply
        let previousLiveness = FocusController.livenessCheck
        FocusController.cancelPendingFocus()
        AXKernel.queue.sync {}
        let entered = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        FocusController.apply = { _, _ in }
        FocusController.livenessCheck = { _ in entered.signal(); resume.wait(); return true }
        defer {
            FocusController.apply = previousApply
            FocusController.livenessCheck = previousLiveness
            FocusController.cancelPendingFocus()
            AXKernel.queue.sync {}
        }
        let pid: pid_t = 1_700_011
        let record = Self.isolatedRecord(WindowId(1_700_111), on: Self.isolatedDisplay(1_700_012, x: 100_000),
                                         space: 7, pid: pid)
        let reached = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        FocusController.focusAsync(record, raise: false)
        Thread.detachNewThread {
            reached.signal()
            EngineRun.releaseLanes([pid])
            finished.signal()
        }
        check(reached.wait(timeout: .now() + 2) == .success && entered.wait(timeout: .now() + 2) == .success,
              "fixture: the queued focus is inside its liveness probe while the teardown starts")
        resume.signal()
        check(finished.wait(timeout: .now() + 2) == .success, "fixture: the teardown returned")
        AXKernel.queue.sync {}
        check(!AXKernel.hasLiveLane(for: pid), "the lane a focus in flight creates is retired after the queue drains")
    }
    #endif
}

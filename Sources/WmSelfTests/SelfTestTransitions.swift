import ApplicationServices
import Foundation
import WmCore
import WmKernel

extension SelfTest {
    mutating func transitionPortRules() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let bare = Self.isolatedEngine(config: Config(), monitors: [monitor])
        bare.stateWriter = StateWriter { _ in true }
        let first = Self.isolatedRecord(998_001, on: monitor, space: 7)
        let second = Self.isolatedRecord(998_002, on: monitor, space: 7)
        for record in [first, second] {
            record.offScreen = false
            bare.catalog.register(record)
        }
        let workspace = bare.store.activeWorkspace(for: monitor.id)!
        Model.insert(&workspace.state, first.windowID, nil, policy: bare.modelPolicy())
        Model.insert(&workspace.state, second.windowID, nil, policy: bare.modelPolicy())
        _ = bare.store.ensureWorkspace(id: 2, for: monitor.id)

        bare.relayout(monitor: monitor, animated: true, snap: [first.windowID])
        let boxes = bare.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(bare.transitionExtension == nil && !bare.transitionsAnimate, "without a transition extension nothing animates")
        check(!bare.slideInFlight && !bare.slideInFlight(on: monitor.id) && !bare.slideInFlight(forWindow: first.windowID),
              "without a transition extension nothing is in flight")
        check(engineFrames(bare, [first.windowID, second.windowID]) == [first.windowID: boxes[first.windowID]!, second.windowID: boxes[second.windowID]!],
              "an animated relayout without transitions writes every final frame at once")
        check(bare.inFlightAppliedFrame(first.windowID) == nil
                && bare.lastAppliedFrame(first.windowID) == boxes[first.windowID],
              "no in-flight frame without transitions")
        let snapshot = bare.decorationSnapshot()
        check(!snapshot.slideInFlight && !snapshot.slideProxyActive, "the decoration snapshot reports no motion and no cover")
        check(bare.pictureSeeds(for: [first.windowID]).isEmpty,
              "the overview's seed has no transition extension to ask")
        check(bare.pan(monitorID: monitor.id, direction: 1) == .applied && !bare.slideInFlight(on: monitor.id),
              "a pan without transitions leaves nothing in flight")
        let target = bare.store.activeWorkspaceIndex(for: monitor.id) == 0 ? 1 : 0
        check(bare.switchWorkspace(monitorID: monitor.id, toIndex: target) == .applied
                && bare.store.activeWorkspaceIndex(for: monitor.id) == target && !bare.slideInFlight(on: monitor.id)
                && bare.activeTransitions().isEmpty,
              "a switch without transitions lands at once and arms no cover")
        bare.stopTransitions()

        let scripted = Self.isolatedEngine(config: Config(), monitors: [monitor])
        scripted.stateWriter = StateWriter { _ in true }
        let transitions = ScriptedTransitions()
        scripted.transitionExtension = transitions
        check(scripted.transitionsAnimate && !transitions.glidesInstant, "a claimed extension animates when its glides do not land at once")
        transitions.glidesInstant = true
        check(!scripted.transitionsAnimate, "glides landing at once make every relayout direct")
        transitions.glidesInstant = false

        let a = Self.isolatedDisplay(901, x: 100_000)
        let b = Self.isolatedDisplay(902, x: 101_000)
        var animated = Config()
        animated.animationDurationMs = 10_000
        for destination in [a, b] {
            let engine = Self.isolatedEngine(config: animated, monitors: [a, b])
            engine.stateWriter = StateWriter { _ in true }
            engine.activeSpaceID = 7
            engine.spaceOfDisplay = [a.id: 7, b.id: 7]
            let residentA = Self.isolatedRecord(998_201, on: a, space: 7)
            let residentB = Self.isolatedRecord(998_202, on: b, space: 7)
            for record in [residentA, residentB] {
                record.offScreen = false
                engine.catalog.register(record)
            }
            engine.store.activeWorkspace(for: a.id)!.state = WorkspaceState(columns: [[residentA.windowID]])
            engine.store.activeWorkspace(for: b.id)!.state = WorkspaceState(columns: [[residentB.windowID]])
            for monitor in [a, b] { engine.relayout(monitor: monitor, animated: false) }

            let newcomer = Self.isolatedRecord(998_203, on: a, space: 7)
            newcomer.offScreen = false
            engine.catalog.register(newcomer)
            Self.scriptedPlatform(of: engine).pointer = { Point(x: destination.frame.x + 500, y: 400) }
            let published = Self.transitions(of: engine).published.count
            engine.adoptCreatedWindow(newcomer)

            let scenario = "spawned on \(a.id) with the pointer on \(destination.id)"
            let publication = Self.transitions(of: engine).published.last
            let neighbour = destination.id == a.id ? residentA.windowID : residentB.windowID
            check(Self.transitions(of: engine).published.count == published + 1
                    && publication.map { Set($0.targets.keys) == [neighbour, newcomer.windowID] } == true,
                  "a newcomer opening beside a window shares its publication (\(scenario))")
            check(publication.map {
                $0.snap.contains(newcomer.windowID) == (destination.id != a.id)
                    && $0.opening.contains(newcomer.windowID) == (destination.id == a.id)
            } == true,
                  "the newcomer glides on its own display and lands at once from another (\(scenario))")
        }
    }

    mutating func deferredRevealRules() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        let transitions = ScriptedTransitions()
        engine.transitionExtension = transitions
        let columns = (0..<3).map { Self.isolatedRecord(998_101 + UInt64($0), on: monitor, space: 7) }
        for record in columns {
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        for record in columns {
            Model.insert(&workspace.state, record.windowID, nil, policy: engine.modelPolicy())
        }
        engine.focusedWindowID = columns[0].windowID
        workspace.state.focused = columns[0].windowID
        engine.relayout(monitor: monitor, animated: false)
        let start = workspace.state.viewport

        engine.relayout(monitor: monitor, animated: true)
        check(engine.slideInFlight(on: monitor.id), "an animated relayout is in flight")
        _ = engine.focusWindow(columns[2].windowID)
        check(engine.focusedWindowID == columns[2].windowID && workspace.state.viewport == start,
              "a reveal asked for during a glide moves the focus and waits")
        transitions.commitGlides(on: monitor.id)
        check(workspace.state.viewport > start && engine.slideInFlight(on: monitor.id),
              "the glide that settles runs the waiting reveal as a glide of its own")
        let box = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[columns[2].windowID]!
        let tiling = engine.tilingArea(for: monitor)
        check(box.x - tiling.x >= workspace.state.viewport - 0.5
              && box.x - tiling.x + box.width <= workspace.state.viewport + tiling.width + 0.5,
              "the revealed column lies inside the viewport")
        transitions.commitGlides(on: monitor.id)
        check(!engine.slideInFlight(on: monitor.id), "the reveal's glide settles without publishing again")
    }

    mutating func drainSwitchRules() {
        let monitor = Self.isolatedDisplay(902, x: 100_000)
        var config = Config()
        config.workspaceSwitch = .drain
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        let transitions = ScriptedTransitions()
        _ = engine.serving("transitions") { PluginHostHandle(engine: engine, owner: "transitions").claim(transitionExtension: transitions) }
        let leaving = Self.isolatedRecord(998_021, on: monitor, space: 7)
        let arriving = Self.isolatedRecord(998_022, on: monitor, space: 7)
        for record in [leaving, arriving] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        Model.insert(&workspace.state, leaving.windowID, nil, policy: engine.modelPolicy())
        engine.focusedWindowID = leaving.windowID
        workspace.state.focused = leaving.windowID
        let leavingFloating = Self.isolatedRecord(998_023, on: monitor, space: 7)
        let arrivingFloating = Self.isolatedRecord(998_024, on: monitor, space: 7)
        for record in [leavingFloating, arrivingFloating] {
            record.offScreen = false
            record.tilingMode = .userFloating
            engine.catalog.register(record)
        }
        workspace.floating[leavingFloating.windowID] = leavingFloating.frame
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        Model.insert(&engine.store.workspace(id: 2, for: monitor.id)!.state, arriving.windowID, nil, policy: engine.modelPolicy())
        engine.store.workspace(id: 2, for: monitor.id)!.floating[arrivingFloating.windowID] = Box(
            x: 300, y: 300, width: 300, height: 300
        )
        engine.relayout(monitor: monitor, animated: false)

        check(engine.switchWorkspace(monitorID: monitor.id, toIndex: 1) == .applied, "a draining switch applies")
        let arrivingBox = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 1)[arriving.windowID]
        let publication = transitions.published.last
        check(transitions.published.count == 1 && transitions.slides.isEmpty && !transitions.coverActive(on: nil),
              "the draining switch publishes one glide and takes no cover")
        check(publication?.snap == [arriving.windowID, arrivingFloating.windowID]
                && publication?.targets[arriving.windowID] == arrivingBox
                && publication?.targets[arrivingFloating.windowID]
                    == Box(x: 300, y: 300, width: 300, height: 300).clamped(into: engine.tilingArea(for: monitor)),
              "the arriving windows land at once, a floating one at its saved frame")
        check(publication?.targets[leaving.windowID] == engine.parkFrame(for: leaving, monitor: monitor)
                && publication?.targets[leavingFloating.windowID] == engine.parkFrame(for: leavingFloating, monitor: monitor),
              "the leaving windows glide to the parking corner")
        check(engine.focusedWindowID == leaving.windowID, "the focus waits for the glide")
        transitions.commitGlides(on: monitor.id)
        Self.drainMainQueue()
        check(engine.focusedWindowID == arriving.windowID && !engine.slideInFlight(on: monitor.id),
              "the settled glide lands the focus on the new workspace")

        _ = engine.switchWorkspace(monitorID: monitor.id, toIndex: 0)
        transitions.commitGlides(on: monitor.id)
        Self.drainMainQueue()
        let home = engine.store.activeWorkspace(for: monitor.id)!
        Model.remove(&home.state, leaving.windowID, policy: engine.modelPolicy())
        home.floating[leavingFloating.windowID] = nil
        home.state.focused = nil
        let before = transitions.published.count
        check(engine.switchWorkspace(monitorID: monitor.id, toIndex: 1) == .applied,
              "a draining switch off an empty workspace applies")
        let only = transitions.published.last
        check(transitions.published.count == before + 1 && only?.targets.isEmpty == false
                && only.map { Set($0.targets.keys) == $0.snap } == true,
              "with nothing leaving, every target lands at once")
        transitions.commitGlides(on: monitor.id)
        Self.drainMainQueue()
        check(engine.focusedWindowID == arriving.windowID, "the switch off an empty workspace lands the focus")
    }

    /// The cover stacks its pictures in the order the kernel lists the entries, and the last one
    /// listed is the front one: the leaving tiles, the arriving tiles over them, the leaving
    /// floats and the arriving floats, each group by window.
    mutating func coverEntryOrder() {
        let monitor = Self.isolatedDisplay(902, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        engine.transitionExtension = ScriptedTransitions()
        engine.activeSpaceID = 7
        engine.spaceOfDisplay = [monitor.id: 7]
        let ids = (1...6).map { WindowId(998_100 + $0) }
        for id in ids {
            let record = Self.isolatedRecord(id, on: monitor, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let leaving = engine.store.activeWorkspace(for: monitor.id)!
        let arriving = engine.store.ensureWorkspace(id: 2, for: monitor.id)!
        leaving.state = WorkspaceState(columns: [[ids[2]], [ids[0]]], nextGroupId: 1)
        arriving.state = WorkspaceState(columns: [[ids[1]], [ids[3]]], nextGroupId: 1)
        leaving.floating[ids[5]] = Box(x: 10, y: 10, width: 300, height: 200)
        arriving.floating[ids[4]] = Box(x: 20, y: 20, width: 300, height: 200)
        engine.focusedWindowID = ids[0]
        leaving.state.focused = ids[0]
        engine.relayout(monitor: monitor, animated: false)
        engine.park(monitorID: monitor.id, workspaceIndex: 1)
        _ = engine.switchWorkspace(monitorID: monitor.id, toIndex: 1)
        let listed = Self.transitions(of: engine).coverEntries.last?.map(\.id) ?? []
        check(listed == [ids[0], ids[2], ids[1], ids[3], ids[5], ids[4]],
              "the cover lists leaving tiles, arriving tiles, leaving floats, arriving floats, each by window (got \(listed))")
        engine.landCover(on: monitor.id)
        Self.drainMainQueue()
        engine.focusController.cancelPendingFocus()
    }

    mutating func transitionClaimRules() {
        let monitor = Self.isolatedDisplay(901, x: 100_000)
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        engine.stateWriter = StateWriter { _ in true }
        let first = PluginHostHandle(engine: engine, owner: "transitions")
        let second = PluginHostHandle(engine: engine, owner: "other")
        let transitions = ScriptedTransitions()
        let took = engine.serving("transitions") { first.claim(transitionExtension: transitions) }
        check(took && engine.transitionExtension === transitions,
              "the first plugin to claim the transition extension owns it")
        let secondTook = engine.serving("other") { second.claim(transitionExtension: ScriptedTransitions()) }
        check(!secondTook && engine.transitionExtension === transitions,
              "a second claim is refused and leaves the owner in place")

        let resident = Self.isolatedRecord(998_011, on: monitor, space: 7)
        let newcomer = Self.isolatedRecord(998_012, on: monitor, space: 7)
        for record in [resident, newcomer] {
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        Model.insert(&workspace.state, resident.windowID, nil, policy: engine.modelPolicy())
        engine.focusedWindowID = resident.windowID
        workspace.state.focused = resident.windowID
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        Model.insert(&engine.store.workspace(id: 2, for: monitor.id)!.state, newcomer.windowID, nil, policy: engine.modelPolicy())

        engine.relayout(monitor: monitor, animated: true)
        check(transitions.published.count == 1 && transitions.published[0].targets[resident.windowID] != nil
                && transitions.published[0].monitor.id == monitor.id && transitions.published[0].snap.isEmpty,
              "an animated relayout hands the extension one publication with the resolved targets")
        check(engine.slideInFlight(on: monitor.id) && !engine.decorationSnapshot().slideProxyActive,
              "the publication is in flight and no cover stands")
        engine.relayout(monitor: monitor, animated: false)
        check(transitions.published.count == 1 && transitions.cancellations(on: monitor.id) == [[]],
              "a direct relayout supersedes the in-flight publication through one cancel")
        check(engineFrames(engine, [resident.windowID])[resident.windowID]
                == engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)[resident.windowID],
              "the direct relayout writes the final frame itself")
        Self.drainMainQueue()
        check(!engine.slideInFlight(on: monitor.id), "the superseded glide settles cancelled without a second publication")

        transitions.glidesInstant = true
        let direct = transitions.published.count
        engine.relayout(monitor: monitor, animated: true)
        check(!engine.slideInFlight(on: monitor.id) && transitions.published.count == direct,
              "glides landing at once keep a relayout direct while a switch still moves")

        check(engine.switchWorkspace(monitorID: monitor.id, toIndex: 1) == .applied,
              "a switch with transitions applies")
        check(transitions.coverActive(on: monitor.id) && engine.activeTransitions(kind: .cover, on: monitor.id).count == 1
                && engine.slideInFlight(on: monitor.id) && engine.decorationSnapshot().slideProxyActive,
              "the switch covers the monitor and holds the cover's publication generation")
        transitions.glidesInstant = false
        check(engine.lastApplied[newcomer.windowID] == nil, "the real frames wait under the cover")
        engine.landCover(on: monitor.id)
        check(!transitions.coverActive(on: monitor.id) && engine.activeTransitions().isEmpty && !engine.slideInFlight(on: monitor.id),
              "landing the cover completes its generation")
        let incoming = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 1)
        check(engine.lastApplied[newcomer.windowID] == incoming[newcomer.windowID],
              "the landed cover writes the real frames it hid")
        check(Set(transitions.prewarmed) == [resident.windowID], "a settled cover prewarms the neighbouring workspace")

        transitions.refusesCovers = true
        check(engine.switchWorkspace(monitorID: monitor.id, toIndex: 0) == .applied && transitions.slides.count == 1
                && Set(transitions.slides[0].map(\.id)) == [resident.windowID, newcomer.windowID],
              "a refused cover slides the real windows instead (\(transitions.slides[0].map(\.id)))")
        check(engine.slideInFlight(on: monitor.id) && !engine.slideInFlight(on: 1_000_000), "the slide is in flight on its monitor alone")
        engine.stopTransitions()
        check(!engine.slideInFlight(on: monitor.id), "stopTransitions ends the slide at once")
        Self.pumpRunLoop { transitions.slideSettlements.count == 1 }
        check(transitions.slideSettlements == [true], "the stopped slide settles as cancelled")

        let frame = engine.lastApplied[resident.windowID] ?? resident.frame
        let image = CGContext(
            data: nil, width: Int(frame.width), height: Int(frame.height), bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )?.makeImage()
        transitions.snapshots[resident.windowID] = image
        check(engine.pictureSeeds(for: [resident.windowID])[resident.windowID] === image,
              "the overview's seed asks the transition extension for the window at its size")
        transitions.snapshots[resident.windowID] = Self.plainImage(width: 1, height: 1)
        check(engine.pictureSeeds(for: [resident.windowID]).isEmpty,
              "a snapshot of the window at another size is no seed")
    }

    /// The kernel ends a transition itself: by the provider's settle, by a newer operation,
    /// by its own stop or at the deadline, each once. What the provider asks of the
    /// operation afterwards is refused, at the call and when a queued frame is about to be
    /// written, and nothing the provider reports keeps the kernel from its next step.
    mutating func transitionOperationRules() {
        let monitor = Self.isolatedDisplay(903, x: 102_000)
        var config = Config()
        config.animationDurationMs = 300
        let time = Uptime()
        let deadlines = RecordingDeadlines()
        let engine = Self.isolatedEngine(
            config: config, monitors: [monitor], uptime: { time.now }, deadlines: deadlines.scheduler)
        engine.stateWriter = StateWriter { _ in true }
        let transitions = Self.transitions(of: engine)
        struct End: Equatable {
            let kind: TransitionKind
            let termination: TransitionTermination
        }
        var ends: [End] = []
        engine.transitionEndObserver = { kind, termination in ends.append(End(kind: kind, termination: termination)) }
        func lastEnd(_ kind: TransitionKind, _ termination: TransitionTermination) -> Bool {
            ends.last == End(kind: kind, termination: termination)
        }
        let ids: [WindowId] = [998_301, 998_302, 998_303]
        for id in ids {
            let record = Self.isolatedRecord(id, on: monitor, space: 7)
            record.offScreen = false
            engine.catalog.register(record)
        }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        for id in ids { Model.insert(&workspace.state, id, nil, policy: engine.modelPolicy()) }
        let other = Self.isolatedRecord(998_304, on: monitor, space: 7)
        other.offScreen = false
        engine.catalog.register(other)
        _ = engine.store.ensureWorkspace(id: 2, for: monitor.id)
        Model.insert(
            &engine.store.workspace(id: 2, for: monitor.id)!.state, other.windowID, nil, policy: engine.modelPolicy())
        engine.relayout(monitor: monitor, animated: false)
        let deadline = LayoutPublicationCoordinator.transitionDeadline
        let home = Array(ids.prefix(2))
        // A window of no workspace, on a pid of its own: the kernel never writes it and no
        // other engine shares its lane, so a frame of it reaches the lane only through the
        // operation.
        let probeRecord = Self.isolatedRecord(998_390, on: monitor, space: 7, classification: .unmanaged, pid: 993_905)
        probeRecord.offScreen = false
        engine.catalog.register(probeRecord)
        func frames(_ windows: [WindowId]) -> [WindowId: Box] {
            windows.reduce(into: [:]) { $0[$1] = engine.lastApplied[$1] }
        }
        func stir() -> TransitionPublication {
            let before = transitions.published.count
            engine.setColumns(.next, monitorID: monitor.id)
            check(transitions.published.count == before + 1, "a relayout that moves windows hands the provider one publication")
            return transitions.published.last!
        }
        func held(_ publication: TransitionPublication, _ name: String) -> any TransitionOperation {
            let operation = publication.operation
            let live = engine.activeTransitions(kind: .glide, on: monitor.id)
            check(operation.isLive && operation.monitor == monitor.id && live.count == 1 && live[0] === operation,
                  "\(name): the kernel holds the publication's operation on its monitor")
            return operation
        }

        // The settle ends the operation once, and its handling lands the layout.
        let first = stir()
        let firstOperation = held(first, "a glide")
        check(first.targets == engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0),
              "the publication carries the resolved targets")
        check(engine.nextTransitionDeadline() == time.now + deadline && deadlines.armed.count == 1
                && deadlines.armed[0].delay == deadline,
              "the deadline is fixed when the operation begins, and one timer is armed for it")
        let midway = Box(x: monitor.frame.x + 250, y: 100, width: 400, height: 400)
        check(firstOperation.dispatchFrame(home[0], midway) && engine.lastApplied[home[0]] == midway,
              "a live operation's motion frame is queued")
        transitions.commitGlides(on: monitor.id)
        check(!firstOperation.isLive && engine.activeTransitions().isEmpty && ends == [End(kind: .glide, termination: .completed)],
              "the provider's settle ends the operation as completed, once")
        check(frames(home) == first.targets.filter { home.contains($0.key) }, "the settle's handling lands the layout")

        // A second settle has nothing left to end.
        first.settled(false)
        check(ends == [End(kind: .glide, termination: .completed)] && engine.activeTransitions().isEmpty, "a second settle is ignored")

        // A provider that never settles: the deadline ends the operation, and the kernel
        // lands the layout.
        transitions.neverSettles = true
        let second = stir()
        let secondOperation = held(second, "an unresponsive glide")
        time.now += deadline - 0.001
        engine.expireTransitions()
        check(secondOperation.isLive && ends.count == 1, "before the deadline nothing expires")
        time.now += 0.001
        engine.expireTransitions()
        check(!secondOperation.isLive && lastEnd(.glide, .expired),
              "at the deadline the kernel ends the operation as expired")
        check(frames(home) == second.targets.filter { home.contains($0.key) },
              "the expired operation's handling lands the layout itself")
        check(transitions.cancelled.last == monitor.id, "the provider is told to stop once the kernel released the operation")
        second.settled(false)
        check(ends.count == 2 && engine.activeTransitions().isEmpty, "a settle after the deadline is ignored")
        transitions.neverSettles = false
        let afterDeadline = frames(home)
        secondOperation.applyFrame(home[1], midway)
        check(!secondOperation.dispatchFrame(home[0], midway) && frames(home) == afterDeadline,
              "a landing and a motion frame asked after the deadline are refused")
        secondOperation.raise([home[0]])
        check(frames(home) == afterDeadline, "a raise asked after the deadline changes nothing")

        // Frames and raises asked of an ended operation are refused.
        let third = stir()
        let thirdOperation = held(third, "a stopped glide")
        let control = Box(x: monitor.frame.x + 10, y: 10, width: 300, height: 300)
        thirdOperation.applyFrame(home[1], control)
        check(engine.lastApplied[home[1]] == control, "while live, the operation writes")
        engine.stopTransitions()
        check(!thirdOperation.isLive && lastEnd(.glide, .cancelled), "the kernel's stop ends the operation as cancelled")
        let landed = frames(home)
        thirdOperation.applyFrame(home[1], control)
        let dispatched = thirdOperation.dispatchFrame(home[0], midway)
        thirdOperation.raise([home[0]])
        check(!dispatched && frames(home) == landed, "a frame or raise asked of an ended operation is refused")

        // A frame queued while live is refused when the lane is about to write it, a motion
        // frame and a landing alike: the kernel's terminal step alone stops it, with no
        // handling and no later landing to displace it. The same frame of a live operation
        // is written.
        func queuedFrameScenario(endedFirst: Bool, landing: Bool, frame: Box, byDeadline: Bool = false) {
            let publication = stir()
            let operation = held(
                publication,
                landing ? "a landing queued before its operation ends" : "a motion frame queued before its operation ends")
            let probe = probeRecord.windowID
            let lane = ApplicationLane.of(pid: probeRecord.pid)
            let entered = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            lane.async { entered.signal(); release.wait() }
            check(entered.wait(timeout: .now() + 2) == .success, "the fixture holds the app lane")
            if landing {
                operation.applyFrame(probe, frame)
                check(engine.lastApplied[probe] == frame, "the landing is queued for the lane")
            } else {
                check(operation.dispatchFrame(probe, frame), "the motion frame is queued for the lane")
            }
            if endedFirst && byDeadline {
                time.now += deadline
                engine.expireTransitions()
                check(!operation.isLive, "the deadline ends the operation before the lane writes")
            } else if endedFirst {
                check(engine.transitionRevoked(operation, .cancelled), "the kernel ends the operation without handling")
            }
            let written = LaneWrites()
            SelfTest.scriptedWriter(of: engine).write = { _, record, frame in
                written.append(record.windowID, frame); return true
            }
            defer { SelfTest.scriptedWriter(of: engine).write = { _, _, _ in false } }
            var drained = false
            lane.async { DispatchQueue.main.async { drained = true } }
            release.signal()
            Self.pumpRunLoop { drained }
            check(written.contains(probe, frame) == !endedFirst,
                  endedFirst ? "a frame queued before the kernel ended the operation is not written"
                             : "a frame of a live operation is written")
            if !endedFirst { engine.stopTransitions() }
        }
        for landing in [false, true] {
            for (index, endedFirst) in [false, true].enumerated() {
                queuedFrameScenario(
                    endedFirst: endedFirst, landing: landing,
                    frame: Box(x: monitor.frame.x + 700 + Double(index) * 10 + (landing ? 100 : 0), y: 100, width: 400, height: 400))
            }
        }
        // The same frame, queued while live, when the deadline ends the operation before the
        // lane writes it.
        transitions.neverSettles = true
        for (index, landing) in [false, true].enumerated() {
            queuedFrameScenario(
                endedFirst: true, landing: landing,
                frame: Box(x: monitor.frame.x + 800 + Double(index) * 10, y: 100, width: 400, height: 400), byDeadline: true)
        }
        transitions.neverSettles = false

        // A superseded operation applies no layout of its own.
        let fourth = stir()
        let fourthOperation = held(fourth, "a superseded glide")
        let endsBefore = ends.count
        check(engine.switchWorkspace(monitorID: monitor.id, toIndex: 1, forceInstant: true) == .applied,
              "an instant switch supersedes the glide")
        check(!fourthOperation.isLive && ends.count == endsBefore + 1 && lastEnd(.glide, .superseded),
              "the newer publication supersedes the operation without its handling")
        let afterSwitch = frames(home + [other.windowID])
        check(engine.lastApplied[other.windowID] == engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 1)[other.windowID],
              "the instant switch wrote the new workspace")
        fourthOperation.applyFrame(home[0], fourth.targets[home[0]]!)
        fourth.settled(false)
        check(frames(home + [other.windowID]) == afterSwitch && ends.count == endsBefore + 1,
              "the superseded operation's frames and settle change nothing")

        // A provider that ignores the cancel and keeps reporting motion: the kernel is done
        // regardless, and its next operation succeeds.
        transitions.ignoresCancel = true
        let endsBeforeStop = ends.count
        let stubborn = stir()
        let stubbornOperation = held(stubborn, "a glide the provider will not drop")
        engine.stopTransitions()
        check(!stubbornOperation.isLive && ends.count == endsBeforeStop + 1 && lastEnd(.glide, .cancelled)
                && transitions.inFlight(on: monitor.id) && engine.slideInFlight(on: monitor.id),
              "the kernel's stop ends the operation while the provider still reports motion")
        check(frames(Array(stubborn.targets.keys)) == stubborn.targets, "the kernel lands the layout itself")
        check(engine.switchWorkspace(monitorID: monitor.id, toIndex: 0, forceInstant: true) == .applied
                && engine.store.activeWorkspaceIndex(for: monitor.id) == 0 && !engine.hasActiveTransition(),
              "a basic operation succeeds while the provider still reports motion")
        transitions.ignoresCancel = false
        transitions.commitGlides(on: monitor.id)

        // A settle reported from inside the cancel finds nothing live.
        transitions.settlesOnCancelSynchronously = true
        let endsBeforeReentrant = ends.count
        _ = stir()
        engine.stopTransitions()
        check(ends.count == endsBeforeReentrant + 1 && lastEnd(.glide, .cancelled) && !engine.hasActiveTransition(),
              "a settle the provider reports inside cancel is ignored")
        transitions.settlesOnCancelSynchronously = false

        // A provider that settles inside its own publish call: the kernel ends the operation
        // once and lands the layout, and the publication path that follows finds nothing live.
        transitions.settlesInsidePublish = true
        let endsBeforeInline = ends.count
        let inline = stir()
        check(!inline.operation.isLive && ends.count == endsBeforeInline + 1 && lastEnd(.glide, .completed)
              && engine.activeTransitions().isEmpty,
              "a settle reported inside publish ends the operation once")
        check(frames(home) == inline.targets.filter { home.contains($0.key) }, "and its handling lands the layout")
        check(deadlines.armed.count == deadlines.cancelled.count, "the timer of an operation ended inside publish is cancelled")
        transitions.settlesInsidePublish = false

        // A relayout that begins while the kernel handles an end: the settle's own landing
        // comes after it and supersedes it, so the layout is the newest one, landed at once;
        // each operation ends once and every end is one timer.
        var begunDuringEnd: [TransitionPublication] = []
        let endsBeforeNested = ends.count
        let plainObserver = engine.transitionEndObserver
        engine.transitionEndObserver = { kind, termination in
            plainObserver?(kind, termination)
            guard ends.count == endsBeforeNested + 1 else { return }
            let before = transitions.published.count
            engine.setColumns(.next, monitorID: monitor.id)
            if transitions.published.count == before + 1 { begunDuringEnd.append(transitions.published.last!) }
        }
        let outer = stir()
        transitions.commitGlides(on: monitor.id)
        engine.transitionEndObserver = plainObserver
        check(begunDuringEnd.count == 1 && ends.count == endsBeforeNested + 2 && !outer.operation.isLive
              && !begunDuringEnd[0].operation.isLive && engine.activeTransitions().isEmpty
              && ends[ends.count - 2] == End(kind: .glide, termination: .completed)
              && ends.last == End(kind: .glide, termination: .superseded),
              "a glide begun while a settle is handled is superseded by the settle's landing, and the first ends once "
              + "(begun \(begunDuringEnd.count), ends \(ends.count - endsBeforeNested), last \(String(describing: ends.last)))")
        let newest = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(frames(home) == newest.filter { home.contains($0.key) }, "and the layout landed is the newest one")
        transitions.commitGlides(on: monitor.id)
        check(ends.count == endsBeforeNested + 2, "nothing is left to end")
        check(deadlines.armed.count == ends.count && deadlines.cancelled.count == ends.count
                && engine.transitionDeadlineTimer == nil,
              "each operation armed one timer and each end cancelled it: none is left (armed \(deadlines.armed.count), cancelled \(deadlines.cancelled.count), ends \(ends.count))")

        // Without a provider the kernel holds no operation and arms nothing; with the
        // daemon's scheduler it arms a timer and invalidates it at the end.
        let bareDeadlines = RecordingDeadlines()
        let bare = Self.isolatedEngine(config: Config(), monitors: [monitor], deadlines: bareDeadlines.scheduler)
        bare.stateWriter = StateWriter { _ in true }
        bare.relayout(monitor: monitor, animated: true)
        check(!bare.hasActiveTransition() && !bare.slideInFlight && bareDeadlines.armed.isEmpty,
              "without a transition provider the kernel holds no operation and arms no timer")
        let live = Self.isolatedEngine(config: config, monitors: [monitor], deadlines: .mainLoop)
        live.stateWriter = StateWriter { _ in true }
        for id in home {
            let record = Self.isolatedRecord(id, on: monitor, space: 7)
            record.offScreen = false
            live.catalog.register(record)
        }
        for id in home {
            Model.insert(&live.store.activeWorkspace(for: monitor.id)!.state, id, nil, policy: live.modelPolicy())
        }
        live.relayout(monitor: monitor, animated: false)
        live.setColumns(.next, monitorID: monitor.id)
        let timer = live.transitionDeadlineTimer as? Timer
        check(timer?.isValid == true && live.hasActiveTransition(), "the daemon's scheduler arms one timer for the deadline")
        live.stopTransitions()
        check(live.transitionDeadlineTimer == nil && timer?.isValid == false, "ending the operation invalidates its timer")
    }

    private func engineFrames(_ engine: Engine, _ ids: [WindowId]) -> [WindowId: Box] {
        var frames: [WindowId: Box] = [:]
        for id in ids {
            frames[id] = engine.lastApplied[id]
        }
        return frames
    }
}

/// What the write lanes asked of the window server: one test must not miss a frame.
private final class LaneWrites {
    private let lock = NSLock()
    private var frames: [WindowId: [Box]] = [:]

    func append(_ id: WindowId, _ frame: Box) {
        lock.lock()
        frames[id, default: []].append(frame)
        lock.unlock()
    }

    func contains(_ id: WindowId, _ frame: Box) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return frames[id]?.contains(frame) ?? false
    }
}

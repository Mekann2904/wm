import ApplicationServices
import Foundation
import WmCore
import WmDarwin
import WmKernel

extension SelfTest {
    /// One pass serves every window raised in its window: the floaters of the display and the
    /// system prompts go back once, back to front, and a prompt's owner is asked for once.
    mutating func floatersOfOnePassAreRaisedOnce() {
        let monitor = Self.isolatedDisplay(916, x: 0)
        var now: CFAbsoluteTime = 1000
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor], clock: { now })
        let pid: pid_t = 1_916_001
        let promptPID: pid_t = 1_916_777
        let tiles = (1...3).map { Self.isolatedRecord(WindowId(916_100 + WindowId($0)), on: monitor, space: 0, pid: pid) }
        let floats = (1...2).map {
            Self.isolatedRecord(WindowId(916_200 + WindowId($0)), on: monitor, space: 0, classification: .floatingTracked, pid: pid)
        }
        for record in tiles + floats { engine.catalog.register(record) }
        for record in floats { engine.catalog.claimFloating(record.windowID, owner: "test") }
        let workspace = engine.store.activeWorkspace(for: monitor.id)!
        workspace.state = WorkspaceState(columns: [tiles.map(\.windowID)], focused: tiles[0].windowID)
        workspace.floating = Dictionary(uniqueKeysWithValues: floats.map { ($0.windowID, $0.frame) })
        let platform = Self.scriptedPlatform(of: engine)
        var promptAsked: [pid_t] = []
        platform.systemPrompt = { asked in
            promptAsked.append(asked)
            return true
        }
        let prompts = (1...2).map { CGWindowSnapshot(id: WindowId(916_300 + WindowId($0)), pid: promptPID, layer: 0, ownerName: "Prompt", bounds: monitor.frame, onScreen: true) }
        platform.onScreen = {
            prompts + floats.reversed().map { CGWindowSnapshot(id: $0.windowID, pid: pid, layer: 0, ownerName: "App", bounds: monitor.frame, onScreen: true) }
                + tiles.map { CGWindowSnapshot(id: $0.windowID, pid: pid, layer: 0, ownerName: "App", bounds: monitor.frame, onScreen: true) }
        }
        platform.runningApplication = { _ in true }
        platform.nativeFullscreen = { _ in false }
        func raise(_ record: WindowRecord) {
            engine.focusController.focusAsync(record, raise: false)
            engine.focusController.hopQueue.sync {}
            Self.scriptedWriter(of: engine).lane(for: pid).sync {}
            Self.drainMainQueue()
            StackingPass.queryQueue.sync {}
            Self.drainMainQueue()
        }
        raise(tiles[0])
        raise(tiles[1])
        now += 0.07
        raise(tiles[2])
        let raised = Self.scriptedWriter(of: engine).raises.map(\.window)
        check(promptAsked.count == 2,
              "a pass asks for a prompt's owner once, and two passes ask twice (asks \(promptAsked.count))")
        check(raised.filter { $0 == prompts[0].id }.count == 2 && raised.filter { $0 == floats[0].windowID }.count == 2,
              "the second pass raised the two windows in its window in one go: each prompt and floater went back once (prompts \(raised.filter { $0 == prompts[0].id }.count), floaters \(raised.filter { $0 == floats[0].windowID }.count))")
        check(!raised.contains { id in tiles.contains { $0.windowID == id } }, "a tile is not raised by the pass")
        ApplicationLane.retire(pid: promptPID)
    }

    mutating func stackingPreservesPromptsOnOtherDisplays() {
        let a = Self.isolatedDisplay(916, x: 0)
        let b = Self.isolatedDisplay(917, x: 1000)
        var now: CFAbsoluteTime = 1000
        let engine = Self.isolatedEngine(config: Config(), monitors: [a, b], clock: { now })
        let platform = Self.scriptedPlatform(of: engine)
        let prompt = CGWindowSnapshot(id: 916_300, pid: 1_916_777, layer: 0, ownerName: "Prompt",
                                      bounds: b.frame, onScreen: true)
        let tiles = [a, b].map { monitor in
            Self.isolatedRecord(WindowId(monitor.id), on: monitor, space: 0)
        }
        for (monitor, tile) in zip([a, b], tiles) {
            engine.catalog.register(tile)
            engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[tile.windowID]])
        }
        let seen = Set(tiles.map(\.windowID))
        platform.readScan = { known, _ in
            CatalogScan(knownAtScanStart: known, seen: seen, frameUpdates: [:], discovered: [],
                        observedAt: now, offScreen: [], listed: seen)
        }
        engine.catalog.refresh()
        platform.systemPrompt = { $0 == prompt.pid }
        platform.onScreen = { [prompt] }
        for tile in tiles {
            engine.acknowledgeFocusReport(tile.windowID, acknowledgeWorkspace: true, reveal: false)
            StackingPass.queryQueue.sync {}
            Self.drainMainQueue()
            Self.scriptedWriter(of: engine).lane(for: prompt.pid).sync {}
            if tile === tiles[0] {
                check(Self.scriptedWriter(of: engine).raises.isEmpty, "A leaves B’s prompt alone")
            }
            now += 1
        }
        check(Self.scriptedWriter(of: engine).raises.map(\.window) == [prompt.id],
              "a stacking pass on A does not hide the prompt on B from the next pass")
    }

    mutating func stackingPassRules() {
        func surface(_ id: Int, tiled: Bool?, prompt: Bool = false) -> StackingPass.Surface {
            StackingPass.Surface(id: WindowId(id), pid: 1, tiled: tiled, systemPrompt: prompt)
        }
        let frontToBack = [
            surface(1, tiled: nil, prompt: true),
            surface(2, tiled: false),
            surface(3, tiled: true),
            surface(4, tiled: false),
            surface(5, tiled: nil),
            surface(6, tiled: true),
        ]
        check(
            StackingPass.raises(frontToBack, raised: 6).map(\.id) == [4, 2, 1],
            "a tiled raise lifts the floating windows and the system prompt back, back to front, and nothing else"
        )
        check(
            StackingPass.raises(frontToBack, raised: 4).map(\.id) == [2, 1],
            "raising a floating window itself keeps it on top of the other floaters"
        )
        check(
            StackingPass.raises([surface(1, tiled: true), surface(2, tiled: nil)], raised: 1).isEmpty,
            "tiled windows and strangers are left alone"
        )
        let displays = [
            Box(x: 0, y: 0, width: 2560, height: 1440), Box(x: 2560, y: 0, width: 2560, height: 1440),
        ]
        let onLeft = Box(x: 200, y: 100, width: 600, height: 400)
        let onRight = Box(x: 3000, y: 100, width: 600, height: 400)
        check(
            !StackingPass.sharesDisplay(onLeft, with: onRight, monitors: displays),
            "a window on another display is not put back above a raise it never met"
        )
        check(
            StackingPass.sharesDisplay(
                onRight, with: Box(x: 2700, y: 300, width: 600, height: 400), monitors: displays),
            "a window on the same display is put back above the raise"
        )
        check(
            StackingPass.sharesDisplay(
                Box(x: 2400, y: 100, width: 300, height: 400), with: onRight, monitors: displays),
            "a window hanging past the shared edge reaches the display of the raise"
        )
        check(
            !StackingPass.sharesDisplay(
                Box(x: 2000, y: 100, width: 560, height: 400), with: onRight, monitors: displays),
            "a window that stops at the shared edge is left where it is"
        )
        check(
            StackingPass.sharesDisplay(Box(x: 0, y: 0, width: 0, height: 0), with: onRight, monitors: displays),
            "a frame with no size puts the window back"
        )
        check(
            StackingPass.sharesDisplay(nil, with: onRight, monitors: displays)
                && StackingPass.sharesDisplay(onLeft, with: onRight, monitors: []),
            "a missing frame, or no display at all, puts the window back"
        )
        check(
            WindowClassification.systemPromptBundleIdentifiers.contains("com.apple.accessibility.universalAccessAuthWarn"),
            "the Accessibility prompt's agent is a system prompt owner"
        )
        check(
            !WindowClassification.systemPromptBundleIdentifiers.contains("com.apple.finder"),
            "an app is never a system prompt owner"
        )
        coalescerRules()
    }

    private mutating func coalescerRules() {
        var coalescer = StackingPass.Coalescer()
        let frame = Box(x: 0, y: 0, width: 600, height: 400)
        let wider = Box(x: 0, y: 0, width: 900, height: 400)
        check(
            coalescer.admit(1, fallback: frame, now: 1.000) == .run,
            "the first request runs at once")
        check(Set(coalescer.take().keys) == [1], "the pass raises the request that started it")
        check(
            coalescer.admit(2, fallback: frame, now: 1.030) == .wait(until: 1.060),
            "a request inside the window asks for a pass at its end")
        check(
            coalescer.settled(now: 1.040) == .none,
            "a landing with the wait already armed asks for nothing more")
        check(coalescer.waited(now: 1.060) == .run, "one more pass runs when the window closes")
        check(Set(coalescer.take().keys) == [2], "that pass raises the request that waited")
        check(
            coalescer.admit(3, fallback: frame, now: 1.070) == .wait(until: 1.120),
            "the window opens again with that pass")
        check(coalescer.waited(now: 1.120) == .run, "and a request inside it runs once at its close")
        check(Set(coalescer.take().keys) == [3], "with nothing left behind")
        check(coalescer.settled(now: 1.200) == .none, "no request, no pass")
        check(coalescer.take().isEmpty, "a settle with nothing queued takes nothing")
        check(
            coalescer.admit(4, fallback: frame, now: 1.200) == .run,
            "a request after the window runs at once")
        check(Set(coalescer.take().keys) == [4], "and its own pass raises it")
        check(coalescer.settled(now: 1.210) == .none, "a lone request is served by its own pass")

        var live = StackingPass.Coalescer()
        var now: CFAbsoluteTime = 0
        var armed: CFAbsoluteTime?
        var passes: [CFAbsoluteTime] = []
        var raised: [[WindowId: Box]] = []

        func serve(_ decision: StackingPass.Coalescer.Decision) {
            switch decision {
            case .run:
                raised.append(live.take())
                passes.append(now)
            case .wait(let until):
                armed = armed ?? until
            case .none:
                break
            }
        }
        func request(_ id: WindowId, fallback: Box = frame, at time: CFAbsoluteTime) {
            now = time
            serve(live.admit(id, fallback: fallback, now: time))
        }
        func land(at time: CFAbsoluteTime) {
            now = time
            serve(live.settled(now: time))
        }
        func waitOut(at time: CFAbsoluteTime) {
            now = time
            guard let until = armed, until <= time else { return }
            armed = nil
            serve(live.waited(now: time))
        }

        request(5, at: 10.000)
        land(at: 10.020)
        request(5, at: 10.030)
        check(armed == 10.060, "a request after the pass landed asks for a pass at the window's end")
        waitOut(at: 10.060)
        check(
            passes == [10.000, 10.060],
            "that request is raised once more, at the window's end and not before")
        land(at: 10.080)
        check(passes.count == 2, "the trailing pass leaves no request for a third")

        passes = []
        raised = []
        request(6, at: 20.000)
        request(7, at: 20.010)
        request(8, at: 20.020)
        land(at: 20.030)
        check(
            passes == [20.000] && armed == 20.060,
            "three windows inside one window cost one pass and one wait")
        waitOut(at: 20.060)
        check(
            passes == [20.000, 20.060] && raised == [[6: frame], [7: frame, 8: frame]],
            "the trailing pass raises every window that queued, with no window lost")
        land(at: 20.080)
        check(passes.count == 2, "and nothing stays queued behind it")

        request(9, at: 20.200)
        check(passes.last == 20.200, "a request after the window runs at once")

        passes = []
        raised = []
        request(11, at: 40.000)
        request(11, at: 40.005)
        land(at: 40.020)
        request(11, at: 40.030)
        waitOut(at: 40.060)
        land(at: 40.080)
        check(
            passes == [40.000, 40.060] && raised == [[11: frame], [11: frame]],
            "a burst of four requests across one landing costs two passes, not four")

        raised = []
        request(10, at: 50.000)
        request(10, fallback: wider, at: 50.010)
        waitOut(at: 50.060)
        check(
            raised == [[10: frame], [10: wider]],
            "a repeat request on one window costs one raise, with the frame of its latest request")

        passes = []
        request(12, at: 60.000)
        request(12, at: 60.010)
        request(12, at: 60.070)
        land(at: 60.090)
        waitOut(at: 60.200)
        check(
            passes == [60.000, 60.070],
            "a request that runs after the window does not keep the queued flag for a third pass")
    }

    /// A grid cascade lands its windows in one stack, so the engine raises the windows in the
    /// order it stacked them rather than in the order the window server happens to show them.
    mutating func theCascadeRaisesItsStackInSlotOrder() {
        let onScreen: [WindowId: pid_t] = [1: 10, 2: 11, 3: 12, 4: 13]
        let order: [WindowId] = [4, 1, 3]
        let pass = StackingPass.inOrder(order, onScreen: onScreen)
        check(
            pass.map(\.id) == order,
            "the cascade raise keeps the slot order it is given, not the window server's"
        )
        check(
            pass.map(\.pid) == [13, 10, 12],
            "every window of the pass names the process that owns it"
        )
        check(
            pass.allSatisfy { $0.tiled == nil && !$0.systemPrompt },
            "a cascade raise claims nothing about a window being tiled or a system prompt"
        )
        check(
            StackingPass.inOrder([4, 9, 1], onScreen: onScreen).map(\.id) == [4, 1],
            "a window the window server does not show is skipped"
        )
        check(
            StackingPass.inOrder([], onScreen: onScreen).isEmpty,
            "an empty stack raises nothing"
        )
    }
}

extension SelfTest {
    mutating func viewportDirectionRules() {
        check(
            Engine.viewportDirection(from: 1701, to: 4267) == 1 && Engine.viewportDirection(from: 4267, to: 1701) == -1,
            "a viewport that grows moves the content left, one that shrinks moves it right"
        )
        check(
            Engine.viewportDirection(from: nil, to: 1701) == 0 && Engine.viewportDirection(from: 1701, to: 1701.4) == 0,
            "a viewport without a predecessor, or one that barely moved, gives no direction"
        )
    }
}

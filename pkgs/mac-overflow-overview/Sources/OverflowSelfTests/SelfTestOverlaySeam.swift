@testable import OverflowKit
import ApplicationServices
import Foundation

private final class OverlayFrameFixture: LayoutExtension {
    let frame: Box?

    init(frame: Box?) {
        self.frame = frame
    }

    func expectsNewcomer(_ record: WindowRecord) -> Bool { false }
    func interactionFrame() -> Box? { frame }
    func overlayDismissed() {}
}

private final class DismissCounterFixture: LayoutExtension {
    private(set) var count = 0

    func expectsNewcomer(_ record: WindowRecord) -> Bool { false }
    func interactionFrame() -> Box? { nil }
    func overlayDismissed() { count += 1 }
}

private final class NewcomerGateFixture: LayoutExtension {
    let windowID: WindowId?

    init(windowID: WindowId?) {
        self.windowID = windowID
    }

    func expectsNewcomer(_ record: WindowRecord) -> Bool { record.windowID == windowID }
    func interactionFrame() -> Box? { nil }
    func overlayDismissed() {}
}

private final class OverlayClaimant: LayoutExtension, InputExtension {
    func expectsNewcomer(_ record: WindowRecord) -> Bool { false }
    func interactionFrame() -> Box? { nil }
    func overlayDismissed() {}
    func holdsFocus() -> Bool { false }
    func releaseFocusHold() {}
}

final class FocusHoldFixture: InputExtension {
    var holds = false

    func holdsFocus() -> Bool { holds }
    func releaseFocusHold() {}
}

extension SelfTest {

    mutating func capsOverlayReleaseUnpinsTheReleasedWindow() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        let releasedID = WindowId(41)
        engine.catalog.claimFloating(releasedID, owner: "overlay")
        let recycled = WindowRecord(
            windowID: releasedID, pid: 222, element: element, appElement: element,
            ownerName: "kitty", title: "", classification: .tiled,
            frame: Box(x: 0, y: 0, width: 100, height: 100)
        )
        engine.catalog.register(recycled)
        engine.adoptCreatedWindow(recycled)
        check(
            engine.assignments[releasedID] == nil,
            "a window that takes a still-pinned id stays out of the tiling"
        )
        engine.releaseOwnedWindow(releasedID)

        check(
            !engine.catalog.floatingWindowIDs.contains(releasedID),
            "the release drops the released id's floating pin"
        )
        engine.adoptCreatedWindow(recycled)
        check(
            engine.assignments[releasedID] != nil,
            "a window that takes the released id tiles again"
        )
    }

    mutating func capsOverlayEngineGates() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        engine.catalog.register(
            WindowRecord(
                windowID: WindowId(7), pid: 111, element: element, appElement: element,
                ownerName: "kitty", title: "", classification: .tiled,
                frame: Box(x: 0, y: 0, width: 400, height: 800)
            )
        )
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&workspace.state, WindowId(7), nil, policy: engine.modelPolicy())
        engine.lastLayoutBoxes[WindowId(7)] = Box(x: 0, y: 0, width: 400, height: 800)

        engine.layoutExtension = OverlayFrameFixture(
            frame: Box(x: 400, y: 0, width: 600, height: 800)
        )
        check(
            engine.focusWindow(at: Point(x: 950, y: 400), surfaces: { [] }) == nil,
            "pointer inside the overlay frame focuses nothing"
        )
        check(
            engine.focusWindow(at: Point(x: 50, y: 400), surfaces: { [] }) == WindowId(7),
            "pointer outside the overlay frame follows the mouse"
        )
        let overlayFrame = Box(x: 400, y: 0, width: 600, height: 800)
        check(
            overlayFrame.overlaps(Box(x: 0, y: 0, width: 500, height: 800)),
            "a tile straddling the overlay edge overlaps it"
        )
        check(
            !overlayFrame.overlaps(Box(x: 0, y: 0, width: 400, height: 800)),
            "a tile beside the overlay does not overlap it"
        )
        engine.layoutExtension = nil

        let newcomer = WindowRecord(
            windowID: WindowId(8), pid: 222, element: element, appElement: element,
            ownerName: "Vivaldi", title: "", classification: .tiled,
            frame: Box(x: 0, y: 0, width: 100, height: 100)
        )
        engine.catalog.register(newcomer)
        engine.layoutExtension = NewcomerGateFixture(windowID: WindowId(8))
        engine.adoptCreatedWindow(newcomer)
        check(engine.assignments[WindowId(8)] == nil, "a summon-flight newcomer stays unassigned")
        engine.layoutExtension = nil
        engine.adoptCreatedWindow(newcomer)
        check(engine.assignments[WindowId(8)] != nil, "after the flight the newcomer tiles")
    }

    mutating func capsOverlayRetreatRules() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let policy = LayoutPolicy(visibleColumns: 2)

        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        for index in 0..<2 {
            engine.catalog.register(
                WindowRecord(
                    windowID: WindowId(index + 1),
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: "Test",
                    title: "window \(index + 1)",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        for index in 0..<2 {
            Model.insert(&workspace.state, WindowId(index + 1), nil, policy: policy)
        }

        let ordinary = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(ordinary.count == 2, "retreat setup: ordinary publication covers every window")
        check(
            ordinary.values.allSatisfy { $0.overlaps(engine.tilingArea(for: monitor)) },
            "retreat setup: ordinary boxes sit in the tiling area"
        )

        workspace.overlayRetreat = true
        let retreated = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        let bottom = monitor.workArea.y + monitor.workArea.height
        check(
            retreated.values.allSatisfy { near($0.y, bottom - 1) },
            "the retreat sinks every window below the bottom edge (1pt sliver)"
        )
        check(
            zip(retreated.values.sorted { $0.x < $1.x }, ordinary.values.sorted { $0.x < $1.x })
                .allSatisfy { pair in near(pair.0.x, pair.1.x) },
            "each window keeps its x — it sinks straight down, not sideways"
        )
        check(
            retreated.values.allSatisfy { box in
                ordinary.values.contains { near($0.width, box.width) && near($0.height, box.height) }
            },
            "the retreat preserves every window's size"
        )

        workspace.overlayRetreat = false
        let restored = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(
            restored == ordinary,
            "clearing the flag restores the ordinary boxes verbatim"
        )

        let dismissal = DismissCounterFixture()
        engine.layoutExtension = dismissal
        workspace.overlayRetreat = true
        engine.pan(monitorID: monitor.id, direction: 1)
        check(
            dismissal.count == 1 && !workspace.overlayRetreat,
            "a pan dismisses the overlay and clears the retreat"
        )
        workspace.overlayRetreat = true
        engine.store.selectWorkspace(id: 2, for: monitor.id)
        engine.focusedWindowID = WindowId(2)
        engine.moveNodeToWorkspace(target: .id(2), follow: false)
        engine.switchWorkspace(monitorID: monitor.id, toIndex: 0)
        workspace.overlayRetreat = true
        engine.switchWorkspace(monitorID: monitor.id, toIndex: 1)
        check(
            dismissal.count == 2 && !workspace.overlayRetreat,
            "a workspace switch dismisses the overlay"
        )
        engine.layoutExtension = nil
    }

    mutating func capsOverlayRetreatTeardownRules() {
        let summon = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let other = MonitorInfo(
            id: 2,
            workArea: Box(x: 1000, y: 0, width: 1000, height: 800),
            frame: Box(x: 1000, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let policy = LayoutPolicy(visibleColumns: 2)
        let engine = Self.isolatedEngine(config: config, monitors: [summon, other])
        let element = AXUIElementCreateSystemWide()
        for (monitorIndex, monitor) in [summon, other].enumerated() {
            let workspace = engine.store.workspaces(for: monitor.id)[0]
            for offset in 0..<2 {
                let id = WindowId(monitorIndex * 2 + offset + 1)
                engine.catalog.register(
                    WindowRecord(
                        windowID: id,
                        pid: pid_t(880_001 + monitorIndex * 2 + offset),
                        element: element,
                        appElement: element,
                        ownerName: "Test",
                        title: "window \(id)",
                        classification: .tiled,
                        frame: Box(x: monitor.frame.x, y: 0, width: 100, height: 100)
                    )
                )
                Model.insert(&workspace.state, id, nil, policy: policy)
            }
        }
        let ordinary = engine.resolveTargetBoxes(monitor: summon, workspaceIndex: 0)

        engine.setOverlayRetreat(on: true, monitorID: summon.id)
        let bottom = summon.workArea.y + summon.workArea.height
        check(
            engine.resolveTargetBoxes(monitor: summon, workspaceIndex: 0)
                .values.allSatisfy { near($0.y, bottom - 1) },
            "teardown setup: arming the summon monitor sinks its windows"
        )

        engine.setOverlayRetreat(on: false, monitorID: other.id)

        check(
            !engine.store.workspaces(for: summon.id)[0].overlayRetreat,
            "ending the retreat unsinks the summon monitor it was armed on"
        )
        check(
            engine.resolveTargetBoxes(monitor: summon, workspaceIndex: 0) == ordinary,
            "the summon monitor's windows return to their ordinary frames"
        )
        check(
            engine.lastLayoutBoxes.filter { ordinary.keys.contains($0.key) } == ordinary,
            "the stored layout boxes hold the restored frames"
        )
    }

    mutating func capsOverlayZenPrecedenceRules() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        config.innerGap = 5
        config.outerGap = 10
        let policy = LayoutPolicy(visibleColumns: 2)
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        for id: WindowId in [1, 2] {
            engine.catalog.register(
                WindowRecord(
                    windowID: id,
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: "Vivaldi",
                    title: "window \(id)",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let first = engine.store.workspaces(for: monitor.id)[0]
        Model.insert(&first.state, WindowId(1), nil, policy: policy)
        Model.insert(&first.state, WindowId(2), nil, policy: policy)

        _ = engine.store.selectWorkspace(id: 2, for: monitor.id)
        engine.focusedWindowID = WindowId(2)
        engine.moveNodeToWorkspace(target: .id(2), follow: false)
        engine.switchWorkspace(monitorID: monitor.id, toIndex: 0)

        func zenSummary() -> String {
            let records = engine.store.workspaces(for: monitor.id)
            let active = engine.store.activeWorkspace(for: monitor.id)?.id
            let fields = records.map { "workspace \($0.id) zen=\(String(describing: $0.zen))" }
            return "active=\(String(describing: active)) " + fields.joined(separator: ", ")
        }

        func zenOwnsTheMonitor() -> Bool {
            engine.store.activeWorkspace(for: monitor.id)?.zen != nil
        }

        engine.focusedWindowID = WindowId(1)
        check(engine.setZen(on: true), "zen setup: the focused window becomes the target")
        check(
            engine.store.activeWorkspace(for: monitor.id)?.id == first.id,
            "zen setup: the target's workspace is active"
        )
        check(zenOwnsTheMonitor(), "zen on the active workspace owns the summon monitor")

        check(engine.setZen(on: false), "the user ends zen")
        check(first.zen == nil, "ending zen on the active workspace clears the record's target")
        check(!zenOwnsTheMonitor(), "zen ended on the active workspace owns nothing")

        engine.focusedWindowID = WindowId(1)
        check(engine.setZen(on: true), "zen setup: zen holds the first workspace again")
        engine.switchWorkspace(monitorID: monitor.id, toIndex: 1)
        check(
            engine.store.activeWorkspace(for: monitor.id)?.id == 2,
            "leaving zen: the user is on the second workspace"
        )
        check(
            engine.store.workspaces(for: monitor.id).first(where: { $0.zen != nil })?.id == 1,
            "leaving zen keeps the target on the inactive record"
        )
        check(
            engine.lastApplied[WindowId(1)].map {
                engine.parker.isParked($0, monitors: engine.store.monitors)
            } == true,
            "leaving zen sinks the target to a corner sliver"
        )
        check(
            !zenOwnsTheMonitor(),
            "after the user leaves zen, the summon keeps the overlay up (\(zenSummary()))"
        )

        engine.focusedWindowID = WindowId(2)
        check(engine.setZen(on: true), "zen setup: the second workspace takes its own target")
        check(
            engine.store.workspaces(for: monitor.id).allSatisfy { $0.zen != nil },
            "two targets at once: each workspace carries its own target (\(zenSummary()))"
        )
        check(
            zenOwnsTheMonitor(),
            "the active workspace's target owns the monitor while the inactive workspace keeps its target (\(zenSummary()))"
        )

        check(engine.setZen(on: false), "the user ends zen on the second workspace")
        check(
            first.zen == WindowId(1),
            "ending zen on the active workspace keeps the inactive record's target"
        )
        check(
            !zenOwnsTheMonitor(),
            "a target on the inactive workspace only owns nothing (\(zenSummary()))"
        )
    }

    mutating func inputExtensionClaimsAreSingleOwner() {
        let input = InputController()
        let first = FocusHoldFixture()
        let second = FocusHoldFixture()
        check(input.claim(inputExtension: first), "the first input claimant owns the extension")
        check(!input.claim(inputExtension: second), "a second input claimant is refused")
    }

    mutating func capsOverlayClaimsRefuseASecondOwner() {
        let engine = Engine(
            config: Config(), monitors: [], windowList: { _ in [] }, appIsRunning: { _ in false }
        )
        let first = OverlayClaimant()
        let second = OverlayClaimant()
        check(engine.claim(layoutExtension: first), "the first layout claimant owns the extension")
        check(!engine.claim(layoutExtension: second), "a second layout claimant is refused")
    }

    mutating func parkFrameAgreesForARecordAndASize() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        let record = WindowRecord(
            windowID: WindowId(7), pid: 111, element: element, appElement: element,
            ownerName: "kitty", title: "", classification: .tiled,
            frame: Box(x: 10, y: 20, width: 400, height: 300)
        )
        let host: any PluginHost = PluginHostHandle(engine: engine, owner: "overlay")
        let size = (width: record.frame.width, height: record.frame.height)
        check(
            host.parkFrame(windowSize: size, monitor: monitor, corner: .bottomRight)
                == Box(x: 999, y: 799, width: 400, height: 300),
            "the host parks a window of the given size at the right corner with a 1pt sliver"
        )
        let corners: [ParkCorner?] = [.bottomLeft, .bottomRight, nil]
        for corner in corners {
            check(
                host.parkFrame(windowSize: size, monitor: monitor, corner: corner)
                    == host.parkFrame(for: record, monitor: monitor, corner: corner),
                "a record and a window size of the same dimensions park at the same frame (corner \(String(describing: corner)))"
            )
        }
    }
}

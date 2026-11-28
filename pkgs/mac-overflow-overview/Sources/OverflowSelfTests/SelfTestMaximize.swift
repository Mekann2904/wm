@testable import OverflowKit
import AppKit
import CoreGraphics
import Foundation

extension SelfTest {
    mutating func maximizeToggleAndGeometry() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        for index in 0..<3 {
            engine.catalog.register(
                WindowRecord(
                    windowID: WindowId(index + 1),
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: "Test",
                    title: "",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        let policy = LayoutPolicy(visibleColumns: 2)
        for index in 0..<3 {
            Model.insert(&workspace.state, WindowId(index + 1), nil, policy: policy)
        }

        let area = engine.tilingArea(for: monitor)
        let plain = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        guard let slot1 = plain[1], let slot2 = plain[2] else {
            check(false, "maximize fixture windows resolve target boxes")
            return
        }

        engine.focusedWindowID = 1
        engine.toggleMaximize()
        check(workspace.maximized == 1, "toggle maximizes the focused window")
        let maximized = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(maximized[1] == area, "maximized window's screen box is the tiling area")
        check(maximized[2] == slot2, "neighbour slots keep their layout under a maximized window")

        engine.focusedWindowID = 2
        engine.toggleMaximize()
        check(workspace.maximized == 2, "a second maximize replaces the first")
        let replaced = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(replaced[2] == area, "the new maximized window covers the tiling area")
        check(replaced[1] == slot1, "the replaced window's column box is restored")

        engine.toggleMaximize()
        check(workspace.maximized == nil, "toggle unmaximizes the focused window")
        let restored = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(restored[2] == slot2, "unmaximize restores the column box")

        engine.focusedWindowID = 3
        engine.toggleMaximize()
        let paged = engine.resolveTargetBoxes(monitor: monitor, workspaceIndex: 0)
        check(paged[3] == area, "maximizing an off-page window covers the visible area")

        Model.remove(&workspace.state, 3, policy: policy)
        check(
            engine.maximizedWindow(monitorID: monitor.id, workspaceIndex: 0) == nil,
            "a maximized window removed from the columns clears the flag"
        )
    }

    mutating func maximizeFocusLock() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        for index in 0..<3 {
            engine.catalog.register(
                WindowRecord(
                    windowID: WindowId(index + 1),
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: "Test",
                    title: "",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        let policy = LayoutPolicy(visibleColumns: 2)
        for index in 0..<3 {
            Model.insert(&workspace.state, WindowId(index + 1), nil, policy: policy)
        }

        engine.focusedWindowID = 1
        engine.toggleMaximize()

        engine.focus(direction: .right)
        check(engine.focusedWindowID == 1, "focus stays on the maximized window")

        engine.focusedWindowID = 2
        engine.focus(direction: .right)
        check(engine.focusedWindowID == 1, "drifted focus locks back onto the maximized window")

        engine.focusWindow(2)
        check(engine.focusedWindowID == 1, "focusWindow redirects behind-targets to the maximized window")

        let before = workspace.state.columns
        engine.moveWindow(direction: .right)
        check(workspace.state.columns == before, "moving the maximized window is a no-op")

        check(
            engine.focusWindow(at: Point(x: 500, y: 400)) == nil,
            "follow-mouse does not change focus while a window is maximized"
        )

        let fresh = Self.isolatedEngine(config: config, monitors: [monitor])
        for index2 in 0..<2 {
            fresh.catalog.register(
                WindowRecord(
                    windowID: WindowId(index2 + 1),
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: "Test",
                    title: "",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let freshWorkspace = fresh.store.workspaces(for: monitor.id)[0]
        Model.insert(&freshWorkspace.state, WindowId(1), nil, policy: policy)
        Model.insert(&freshWorkspace.state, WindowId(2), nil, policy: policy)
        fresh.focusedWindowID = 1
        fresh.setMaximize(on: true)
        check(
            fresh.focusArbiter.pendingFocusIntent == 1,
            "maximize hands the REAL key focus to the covering window (cmd+q delivery)"
        )
        FocusController.cancelPendingFocus()
    }

    mutating func maximizeOverviewBoxes() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        var config = Config()
        config.visibleColumns = 2
        let engine = Self.isolatedEngine(config: config, monitors: [monitor])
        let element = AXUIElementCreateSystemWide()
        for index in 0..<3 {
            engine.catalog.register(
                WindowRecord(
                    windowID: WindowId(index + 1),
                    pid: 111,
                    element: element,
                    appElement: element,
                    ownerName: "Test",
                    title: "",
                    classification: .tiled,
                    frame: Box(x: 0, y: 0, width: 100, height: 100)
                )
            )
        }
        let workspace = engine.store.workspaces(for: monitor.id)[0]
        let policy = LayoutPolicy(visibleColumns: 2)
        for index in 0..<3 {
            Model.insert(&workspace.state, WindowId(index + 1), nil, policy: policy)
        }
        engine.pan(monitorID: monitor.id, direction: 1)
        let viewport = workspace.state.viewport
        workspace.maximized = 3

        guard let snapshot = engine.overviewWorkspaces(monitorID: monitor.id),
            let card = snapshot.workspaces.first
        else {
            check(false, "maximize overview fixture produces a card")
            return
        }
        check(card.maximized == 3, "overview card carries the maximized window id")
        let expected = Box(
            x: viewport,
            y: 0,
            width: engine.tilingArea(for: monitor).width,
            height: engine.tilingArea(for: monitor).height
        )
        check(card.tiledBoxes[3] == expected, "maximized preview box is the visible page area")
    }

    mutating func maximizePersistence() {
        var state = WorkspaceState()
        state.columns = [[10, 11]]
        let valid = StatePersistence.WorkspaceSnapshot(
            id: 1,
            state: state,
            floating: [],
            maximized: 11
        )
        var snapshot = StatePersistence.Snapshot(
            monitors: [
                StatePersistence.MonitorSnapshot(
                    monitorID: 1,
                    activeWorkspaceID: 1,
                    workspaces: [valid]
                )
            ]
        )
        check(StatePersistence.isValid(snapshot), "snapshot with a column-member maximized id is valid")

        var dangling = valid
        dangling.maximized = 99
        snapshot.monitors[0].workspaces = [dangling]
        check(!StatePersistence.isValid(snapshot), "maximized id outside the columns is rejected")

        snapshot.monitors[0].workspaces = [valid]
        let filtered = StatePersistence.liveFiltered(snapshot, liveIds: [10])
        check(
            filtered.monitors[0].workspaces[0].maximized == nil,
            "live filtering drops a maximized id that is no longer live"
        )

        let encoded = try! JSONEncoder().encode(
            StatePersistence.WorkspaceSnapshot(id: 2, state: state, floating: [])
        )
        let legacy = String(data: encoded, encoding: .utf8)!.replacingOccurrences(
            of: "\"maximized\":null,", with: ""
        )
        if let decoded = try? JSONDecoder().decode(
            StatePersistence.WorkspaceSnapshot.self, from: legacy.data(using: .utf8)!
        ) {
            check(decoded.maximized == nil, "snapshot without the maximized key decodes to nil")
        } else {
            check(false, "snapshot without the maximized key decodes")
        }
    }

    mutating func maximizeInputSurfaces() {
        check(
            Ipc.parseArguments(["fullscreen"]) == Ipc.Request(command: "fullscreen", args: ["toggle"]),
            "fullscreen command parses without an argument"
        )
        check(
            Ipc.parseArguments(["fullscreen", "off"]) == Ipc.Request(command: "fullscreen", args: ["off"]),
            "fullscreen command parses an action argument"
        )
        check(
            KeyMap(plugins: PluginChords()).request(keyCode: 3, modifiers: .alternate)
                == Ipc.Request(command: "fullscreen", args: ["toggle"]),
            "Option+F maps to the maximize toggle"
        )
        check(
            KeyMap(plugins: PluginChords()).request(keyCode: 3, modifiers: [.command, .alternate]) == nil,
            "Command+Option+F stays with the application"
        )
    }
}

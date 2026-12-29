import Foundation
import WmCore
import WmKernel

extension SelfTest {
    mutating func suspendedCommandsAnswerFailure() {
        let a = Self.isolatedDisplay(931, x: 400_000)
        let b = Self.isolatedDisplay(932, x: 401_000)
        let delegate = Self.isolatedDaemon(load: ConfigLoad(), configPath: "", monitors: [a, b])
        let engine = delegate.engine
        engine.activeSpaceID = 5
        engine.spaceOfDisplay = [a.id: 5, b.id: 5]
        engine.stateWriter = StateWriter { _ in true }
        Self.scriptedPlatform(of: engine).pointer = { Point(x: a.frame.x + 500, y: 400) }
        let record = Self.isolatedRecord(972, on: a, space: 5)
        let neighbor = Self.isolatedRecord(973, on: a, space: 5)
        record.offScreen = false
        neighbor.offScreen = false
        engine.catalog.register(record)
        engine.catalog.register(neighbor)
        engine.store.activeWorkspace(for: a.id)!.state =
            WorkspaceState(columns: [[record.windowID], [neighbor.windowID]], focused: record.windowID)
        engine.focusedWindowID = record.windowID
        engine.suspendedDisplays = [a.id]

        let commands = [
            Ipc.Request(command: "workspace", args: ["2", "--monitor", "931"]),
            Ipc.Request(command: "pan", args: ["+1"]),
            Ipc.Request(command: "columns", args: ["3", "--monitor", "931"]),
            Ipc.Request(command: "focus", args: ["972"]),
            Ipc.Request(command: "move", args: ["right"]),
            Ipc.Request(command: "move-node-to-workspace", args: ["2"]),
        ]
        for request in commands {
            let label = "\(request.command) \(request.args.joined(separator: " "))"
            let response = delegate.perform(request)
            check(!response.ok, "\(label) addressed to a suspended display answers failure")
            check(response.error?.contains("931") == true, "\(label) names the suspended display")
        }
        check(
            engine.store.activeWorkspace(for: a.id)?.state.columns == [[record.windowID], [neighbor.windowID]],
            "move addressed to a suspended display leaves its column order unchanged"
        )

        let live = delegate.perform(Ipc.Request(command: "workspace", args: ["2", "--monitor", "932"]))
        check(live.ok && engine.store.activeWorkspace(for: b.id)?.id == 2,
              "a command addressed to a live display still succeeds while its neighbour is suspended")
        let satisfied = delegate.perform(Ipc.Request(command: "workspace", args: ["2", "--monitor", "932"]))
        check(satisfied.ok, "a workspace command that is already satisfied still answers success")
        engine.suspendedDisplays = []
        let resumed = delegate.perform(Ipc.Request(command: "pan", args: ["+1"]))
        check(resumed.ok, "the same command answers success once the display resumes")
    }

    mutating func staleDisplayAndWindowIDsAnswerFailure() {
        let a = Self.isolatedDisplay(931, x: 400_000)
        let delegate = Self.isolatedDaemon(load: ConfigLoad(), configPath: "", monitors: [a])
        let engine = delegate.engine
        engine.activeSpaceID = 5
        engine.spaceOfDisplay = [a.id: 5]
        engine.stateWriter = StateWriter { _ in true }
        let stale = [
            Ipc.Request(command: "workspace", args: ["2", "--monitor", "4242"]),
            Ipc.Request(command: "workspace", args: ["next", "--monitor", "4242"]),
            Ipc.Request(command: "columns", args: ["3", "--monitor", "4242"]),
        ]
        for request in stale {
            let response = delegate.perform(request)
            check(
                !response.ok && response.error?.contains("4242") == true,
                "\(request.command) addressed to a display that is not connected answers failure naming it"
            )
        }
        let missing = delegate.perform(Ipc.Request(command: "focus", args: ["12345"]))
        check(
            !missing.ok && missing.error?.contains("12345") == true,
            "focus with a window id no window has answers failure naming it"
        )
        let live = delegate.perform(Ipc.Request(command: "workspace", args: ["2", "--monitor", "931"]))
        check(live.ok, "a command addressed to a connected display still succeeds")

        let extraArgRequests = [
            Ipc.Request(command: "focus", args: ["left", "junk"]),
            Ipc.Request(command: "move", args: ["right", "junk"]),
            Ipc.Request(command: "move-node-to-workspace", args: ["2", "junk"]),
            Ipc.Request(command: "move-node-to-workspace", args: ["2", "--follow", "junk"]),
            Ipc.Request(command: "pan", args: ["+1", "junk"]),
            Ipc.Request(command: "columns", args: ["3", "junk"]),
        ]
        for request in extraArgRequests {
            let response = delegate.perform(request)
            check(!response.ok, "\(request.command) \(request.args.joined(separator: " ")) rejects unexpected extra arguments")
        }
    }
}

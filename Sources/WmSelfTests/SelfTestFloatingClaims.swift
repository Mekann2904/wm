import ApplicationServices
import Foundation
import WmCore
import WmKernel

extension SelfTest {
    mutating func floatingClaims() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        let window = WindowId(771_001)
        let other = WindowId(771_002)
        let first = engine.claimFloatingWindow(window, owner: "caps-overlay")
        let second = engine.claimFloatingWindow(window, owner: "wallpaper")
        check(
            first && second && engine.catalog.floatingOwners[window] == ["caps-overlay", "wallpaper"],
            "two owners claim one window: both claims are accepted and both owners are recorded"
        )
        check(
            engine.catalog.floatingWindowIDs == [window] && engine.isFloatingWindow(window),
            "the union holds the window and isFloatingWindow answers true"
        )

        engine.releaseFloatingWindow(window, owner: "wallpaper")
        check(
            engine.catalog.floatingOwners[window] == ["caps-overlay"]
                && engine.catalog.floatingWindowIDs == [window] && engine.isFloatingWindow(window),
            "releasing one owner keeps the other's claim and the window stays floating"
        )
        engine.releaseFloatingWindow(window, owner: "caps-overlay")
        check(
            engine.catalog.floatingOwners[window] == nil && engine.catalog.floatingWindowIDs.isEmpty
                && !engine.isFloatingWindow(window),
            "releasing the last owner makes the window not floating"
        )

        engine.claimFloatingWindow(other, owner: "caps-overlay")
        engine.releaseFloatingWindow(other, owner: "wallpaper")
        engine.releaseFloatingWindow(window, owner: "wallpaper")
        check(
            engine.catalog.floatingOwners == [other: ["caps-overlay"]],
            "a release by an owner that never claimed the window, or of a window nobody claimed, changes nothing"
        )
        engine.releaseFloatingWindow(other, owner: "caps-overlay")
        check(engine.catalog.floatingOwners.isEmpty, "the last owner's release leaves no claim")
        var accepted = true
        let lines = capturedStderr { accepted = engine.claimFloatingWindow(window, owner: "") }
        check(
            !accepted && engine.catalog.floatingOwners[window] == nil && lines == [
                "[wm] floating window 771001 refused: a claim is made under a plugin's name",
            ],
            "a claim without an owner returns false, records nothing and writes one line"
        )

        let caps = PluginHostHandle(engine: engine, owner: "caps-overlay")
        let wallpaper = PluginHostHandle(engine: engine, owner: "wallpaper")
        check(caps.claimFloatingWindow(window)?.id == window, "the caps overlay receives its claimed window \(window)")
        check(wallpaper.claimFloatingWindow(window)?.id == window, "the wallpaper receives its claimed window \(window)")
        check(wallpaper.claimFloatingWindow(other)?.id == other, "the wallpaper receives its claimed window \(other)")
        check(
            engine.catalog.floatingOwners == [window: ["caps-overlay", "wallpaper"], other: ["wallpaper"]],
            "a handle claims under its own name: two handles over one engine record two owners"
        )
        caps.releaseFloatingWindow(window)
        check(
            engine.catalog.floatingOwners == [window: ["wallpaper"], other: ["wallpaper"]]
                && engine.isFloatingWindow(window) && engine.isFloatingWindow(other),
            "a handle releases under its own name only; the union still holds both windows"
        )

        var ended: PluginHostHandle? = PluginHostHandle(engine: engine, owner: "controller-mode")
        check(ended?.claimFloatingWindow(window)?.id == window, "the controller receives its claimed window \(window)")
        ended = nil
        check(
            engine.catalog.floatingOwners[window] == ["wallpaper", "controller-mode"],
            "a claim outlives the handle that made it: only a release or the window leaving the model drops it"
        )

        var scanned: Set<WindowId>?
        SelfTest.scriptedPlatform(of: engine).readScan = { known, floating in
            scanned = floating
            return CatalogScan(
                knownAtScanStart: known, seen: [], frameUpdates: [:], discovered: [],
                observedAt: CFAbsoluteTimeGetCurrent(), offScreen: [], listed: []
            )
        }
        engine.catalog.refresh()
        check(scanned == [window, other], "the scan is given the union of every owner's claim")
        SelfTest.scriptedPlatform(of: engine).readScan = nil

        let pinned = WindowRecord(
            windowID: WindowId(771_003), pid: 222,
            ownerName: "kitty", title: "", classification: .tiled,
            frame: Box(x: 0, y: 0, width: 100, height: 100)
        )
        check(caps.claimFloatingWindow(pinned.windowID)?.id == pinned.windowID, "the caps overlay receives its claimed window \(pinned.windowID)")
        check(wallpaper.claimFloatingWindow(pinned.windowID)?.id == pinned.windowID, "the wallpaper receives its claimed window \(pinned.windowID)")
        engine.catalog.register(pinned)
        engine.adoptCreatedWindow(pinned)
        let claimedByTwo = engine.tiledAssignment(of: pinned.windowID) == nil
        caps.releaseFloatingWindow(pinned.windowID)
        engine.adoptCreatedWindow(pinned)
        let claimedByOne = engine.tiledAssignment(of: pinned.windowID) == nil
        check(
            claimedByTwo && claimedByOne,
            "a window claimed by two owners and then by one stays out of the tiling: adoption reads the union"
        )
        wallpaper.releaseFloatingWindow(pinned.windowID)
        engine.adoptCreatedWindow(pinned)
        check(
            engine.tiledAssignment(of: pinned.windowID) != nil,
            "the window tiles again once the last owner has released it"
        )
        ownedWindowRules()
    }

    /// A plugin writes a window through the `OwnedWindow` its claim answers and in no other
    /// way: the kernel answers false while it does not know the window, the claim of a
    /// transition provider is refused, a release ends the window, and the host writes no
    /// frame of its own.
    mutating func ownedWindowRules() {
        let monitor = MonitorInfo(
            id: 1,
            workArea: Box(x: 0, y: 0, width: 1000, height: 800),
            frame: Box(x: 0, y: 0, width: 1000, height: 800)
        )
        let engine = Self.isolatedEngine(config: Config(), monitors: [monitor])
        SelfTest.scriptedWriter(of: engine).write = { _, _, _ in true }
        engine.store.activeWorkspace(for: monitor.id)!.state = WorkspaceState(columns: [[WindowId(771_010)]])
        let host = PluginHostHandle(engine: engine, owner: "caps-overlay")
        let frame = Box(x: 10, y: 20, width: 300, height: 200)
        guard let window = host.claimFloatingWindow(WindowId(771_010)) else {
            return check(false, "the host answers a window for the claim")
        }
        check(window.id == WindowId(771_010) && engine.catalog.floatingOwners[771_010] == ["caps-overlay"]
              && !window.applyFrame(frame) && window.parkFrame(monitor: monitor) == nil && !window.detach()
              && engine.lastApplied[771_010] == nil,
              "a window the kernel does not know yet is claimed, and nothing is written, parked or detached")

        let record = SelfTest.isolatedRecord(WindowId(771_010), on: monitor, space: 8, pid: 777_010)
        record.offScreen = false
        engine.catalog.register(record)
        check(window.applyFrame(frame) && engine.lastApplied[771_010] == frame
              && window.parkFrame(monitor: monitor)
                  == engine.parkFrame(windowSize: (frame.width, frame.height), monitor: monitor, corner: nil),
              "once the kernel knows it, the frame is written and parked from the size last written")
        check(host.claimFloatingWindow(WindowId(771_010)) === window, "a second claim of the same window answers the same window")


        host.releaseFloatingWindow(WindowId(771_010))
        check(engine.catalog.floatingOwners[771_010] == nil && !window.applyFrame(frame),
              "a release ends the window the claim answered")
        guard let again = host.claimFloatingWindow(WindowId(771_010)) else {
            return check(false, "the host answers a window for the new claim")
        }
        check(again !== window && again.applyFrame(frame), "a new claim answers a new window")
        let lines = capturedStderr { check(again.detach(), "a claimed window known to the kernel detaches") }
        check(lines == ["[wm] a plugin claimed window 771010 (Display fixture); the window left the workspace model"],
              "and says so once, as the kernel does")

        let provider = PluginHostHandle(engine: engine, owner: "transitions")
        engine.serving("transitions") { _ = provider.claim(transitionExtension: ScriptedTransitions()) }
        var refused: OwnedWindow?
        let refusal = capturedStderr { refused = provider.claimFloatingWindow(WindowId(771_011)) }
        check(refused == nil && engine.catalog.floatingOwners[771_011] == nil && refusal == [
            "[wm] plugin transitions places no window of its own: it holds the transition extension, and a transition's frames go through its operations",
        ], "the transition provider cannot claim a window: its frames go through its operations")

        host.resign()
        check(again.applyFrame(frame) == false && host.claimFloatingWindow(WindowId(771_012)) == nil,
              "resign ends the windows the plugin still held and answers no new one")
    }
}
